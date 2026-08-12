import Foundation

/// 校验失败分类（对齐 json_validator.py）：
/// a=语法/截断 b=缺必填 c=值/一致性 d=无JSON e=额度耗尽(不重试)
struct ValidationFailure: Sendable {
    var category: String
    var message: String
    var missingFields: [String] = []
    var invalidFields: [String] = []
    var rawText: String = ""
}

enum ValidationResult: Sendable {
    case ok(JSONValue)
    case failure(ValidationFailure)
}

enum Validator {
    // MARK: - 必填字段表

    static let stage1RequiredKeys = [
        "cycle_position", "direction", "diagnosis_confidence", "market_phase",
        "detected_patterns", "key_signals", "htf_context", "entry_setup",
        "strategy_files_needed", "bar_by_bar_summary", "gate_trace", "gate_result",
    ]
    static let stage2RequiredKeys = [
        "decision", "diagnosis_summary", "decision_trace", "terminal",
        "next_bar_prediction", "next_cycle_prediction",
    ]
    static let stage2DecisionRequiredKeys = [
        "order_type", "reasoning", "diagnosis_confidence", "diagnosis_confidence_reasoning",
        "trade_confidence", "trade_confidence_reasoning",
        "key_factors", "watch_points", "risk_assessment",
    ]

    static let cycleEnum: Set<String> = [
        "spike", "micro_channel", "tight_channel", "normal_channel",
        "broad_channel", "trending_tr", "trading_range", "extreme_tr", "unknown",
    ]
    static let directionEnum: Set<String> = ["bullish", "bearish", "neutral"]
    static let gateResultEnum: Set<String> = ["proceed", "wait", "unknown"]
    /// Reference Trading Plan order types only (ADR-0020). Market orders are handled by ProgramSafetyGate.
    static let orderTypeEnum: Set<String> = ReferenceOrderType.allowedRaw.union(["市价单"])
    static let terminalOutcomeEnum: Set<String> = ["wait", "reject", "trade", "proceed"]

    // MARK: - 主管道

    static func validate(
        stage: AnalysisStage,
        rawText: String,
        frame: KlineFrame,
        stage1: JSONValue? = nil,
        enableNextBarPrediction: Bool = false
    ) -> ValidationResult {
        let stripped = stripFences(rawText)

        // 额度耗尽（e）
        if !stripped.hasPrefix("{"), isQuotaExhaustedText(stripped) {
            return .failure(ValidationFailure(
                category: "e", message: "API 额度耗尽，请充值或更换 API",
                invalidFields: ["provider:quota_exhausted"], rawText: rawText
            ))
        }
        // 无 JSON（d）
        guard stripped.hasPrefix("{") else {
            return .failure(ValidationFailure(
                category: "d",
                message: "正文中未找到 JSON 对象（以 { 开头）。",
                rawText: rawText
            ))
        }

        // 解析 → 失败时尝试修复（补右括号平衡）
        var parsed: JSONValue?
        if let p = try? JSONValue.parse(stripped) {
            parsed = p
        } else {
            let repaired = balanceJSONBrackets(escapeControlCharsInStrings(stripped))
            parsed = try? JSONValue.parse(repaired)
        }
        guard let rawJSON = parsed, rawJSON.objectValue != nil else {
            return .failure(ValidationFailure(
                category: "a",
                message: "JSON 语法错误或被截断，修复后仍无法解析。",
                rawText: rawText
            ))
        }

        // 归一化
        let normalized: JSONValue
        switch stage {
        case .stage1:
            normalized = Stage1Normalizer.normalizeStage1(rawJSON, frame: frame)
        case .stage2:
            normalized = Stage2Normalizer.normalizeStage2(
                rawJSON, frame: frame, stage1: stage1 ?? .object([:]),
                enableNextBarPrediction: enableNextBarPrediction
            )
        }
        guard let obj = normalized.objectValue else {
            return .failure(ValidationFailure(
                category: "a", message: "归一化后不是 JSON 对象。", rawText: rawText
            ))
        }

        // 必填字段检查（b）
        var missing: [String] = []
        switch stage {
        case .stage1:
            missing = stage1RequiredKeys.filter { obj[$0] == nil }
        case .stage2:
            missing = stage2RequiredKeys.filter { obj[$0] == nil }
            if let decision = obj["decision"]?.objectValue {
                missing += stage2DecisionRequiredKeys
                    .filter { decision[$0] == nil }
                    .map { "decision.\($0)" }
            }
        }
        if !missing.isEmpty {
            return .failure(ValidationFailure(
                category: "b",
                message: "缺少必填字段：\(missing.joined(separator: "、"))",
                missingFields: missing, rawText: rawText
            ))
        }

        // 枚举 / 一致性检查（c）
        var invalid: [String] = []
        switch stage {
        case .stage1:
            if let cp = obj["cycle_position"]?.stringValue, !cycleEnum.contains(cp) {
                invalid.append("cycle_position=\(cp) 不在合法枚举内")
            }
            if let dir = obj["direction"]?.stringValue, !directionEnum.contains(dir) {
                invalid.append("direction=\(dir) 不在合法枚举内")
            }
            if let gr = obj["gate_result"]?.stringValue, !gateResultEnum.contains(gr) {
                invalid.append("gate_result=\(gr) 不在合法枚举内")
            }
            if obj["cycle_position"]?.stringValue == "spike",
               obj["spike_stage"] == nil || obj["spike_stage"] == .null {
                invalid.append("cycle_position=spike 时 spike_stage 必填")
            }
            if obj["market_phase"]?.stringValue == "transitioning",
               obj["transition_risk"] == nil || obj["transition_risk"] == .null {
                invalid.append("market_phase=transitioning 时 transition_risk 必填")
            }
        case .stage2:
            let decision = obj["decision"] ?? .object([:])
            if let ot = decision["order_type"].stringValue, !orderTypeEnum.contains(ot) {
                invalid.append("decision.order_type=\(ot) 不在合法枚举内")
            }
            // Position Sizing concrete values are prohibited (ADR-0019).
            for key in ["quantity", "lots", "position_size"] {
                let v = decision[key]
                if v != .null, v.doubleValue != nil || v.stringValue != nil {
                    invalid.append("decision.\(key) 禁止出现在 Reference Trading Plan（Position Sizing 属于交易者）")
                }
            }
            if let outcome = obj["terminal"]?["outcome"].stringValue,
               !terminalOutcomeEnum.contains(outcome) {
                invalid.append("terminal.outcome=\(outcome) 不在合法枚举内")
            }
            // Limit/breakout: entry + stop + TP1 required; TP2 optional (product contract).
            // Market order is accepted through validation so ProgramSafetyGate can convert it.
            let ot = decision["order_type"].stringValue ?? ""
            if ReferenceOrderType.planTypes.contains(ot) {
                for key in ["entry_price", "take_profit_price", "stop_loss_price"] {
                    let v = decision[key]
                    if v == .null || v.doubleValue == nil {
                        invalid.append("order_type=\(ot) 时 decision.\(key) 必须为有效数值")
                    }
                }
                let od = decision["order_direction"].stringValue ?? ""
                if od != "做多" && od != "做空" {
                    invalid.append("order_type=\(ot) 时 order_direction 必须为 做多/做空")
                }
                if obj["terminal"]?["outcome"].stringValue != "trade" {
                    invalid.append("有 Reference Trading Plan 时 terminal.outcome 必须为 trade")
                }
            }
        }
        if !invalid.isEmpty {
            return .failure(ValidationFailure(
                category: "c",
                message: "字段值/一致性错误：\(invalid.joined(separator: "；"))",
                invalidFields: invalid, rawText: rawText
            ))
        }

        return .ok(normalized)
    }

    // MARK: - content 为空时从思考区兜底捞 JSON

    static func coalesceModelJSONText(content: String, reasoning: String?) -> String {
        let stripped = stripFences(content)
        if stripped.hasPrefix("{") || stripped.hasPrefix("[") { return content }
        if let reasoning {
            let fromReasoning = stripFences(reasoning)
            if fromReasoning.hasPrefix("{") || fromReasoning.hasPrefix("[") {
                return fromReasoning
            }
        }
        return content
    }

    // MARK: - 重试反馈消息

    static func buildRetryFeedback(
        _ failure: ValidationFailure,
        stage: AnalysisStage,
        attempt: Int,
        maxAttempts: Int,
        frame: KlineFrame
    ) -> String {
        let catZH: String
        switch failure.category {
        case "a": catZH = "JSON 语法错误"
        case "b": catZH = "缺少必填字段"
        case "c": catZH = "字段值/一致性不符合规则"
        case "d": catZH = "未输出 JSON（正文为空或纯文字）"
        default: catZH = failure.category
        }
        var lines = [
            "## 校验未通过（第 \(attempt)/\(maxAttempts) 次重试）",
            "",
            "阶段：**\(stage.rawValue)**",
            "失败类型：**\(catZH)** (category=\(failure.category))",
            "说明：\(failure.message)",
        ]
        if !failure.missingFields.isEmpty {
            lines.append("")
            lines.append("缺失字段（逐条补齐，不得省略）：")
            lines.append(contentsOf: failure.missingFields.prefix(10).map { "- \($0)" })
        }
        if !failure.invalidFields.isEmpty {
            lines.append("")
            lines.append("非法字段（逐条修正）：")
            lines.append(contentsOf: failure.invalidFields.prefix(10).map { "- \($0)" })
        }
        lines.append("")
        lines.append("**禁改清单（除非上方反馈明确要求）：**")
        if stage == .stage1 {
            lines.append("- direction / cycle_position / gate_result")
            lines.append("- bar_by_bar_summary[].bar_type（必须服从下方程序几何表）")
            lines.append("- 程序锁定节点 §1.1")
        } else {
            lines.append("- diagnosis_summary.cycle_position / direction")
            lines.append("- 为通过校验把 order_type 从「不下单」改成下单（或反之）")
            lines.append("- 交易者方程 10.3 的数值结论（须基于真实 entry/stop/target 重算）")
        }
        // 程序几何表回贴（bar_type 权威来源）
        let feats = KlineFeatures.computeKlineGeometryFeatures(frame, limit: 8)
        if !feats.isEmpty {
            lines.append("")
            lines.append("程序 K 线几何表（bar_type 权威来源，bar_by_bar_summary 必须一致）：")
            lines.append(contentsOf: feats.map { "  K\($0.seq): \($0.barType)" })
        }
        lines.append("")
        lines.append("请重新输出**完整**的\(stage == .stage1 ? "阶段一诊断" : "阶段二决策") JSON（裸 JSON，无围栏，无对话前缀）。")
        return lines.joined(separator: "\n")
    }

    // MARK: - 文本清洗管道

    /// 智能引号归一 + 去围栏 + 提取顶层 {}。
    static func stripFences(_ text: String) -> String {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return t }

        // 智能引号 / 破折号归一
        let smartMap: [(String, String)] = [
            ("\u{201C}", "\""), ("\u{201D}", "\""),
            ("\u{2018}", "'"), ("\u{2019}", "'"),
            ("\u{2013}", "-"), ("\u{2014}", "-"),
        ]
        for (bad, good) in smartMap { t = t.replacingOccurrences(of: bad, with: good) }
        // 去除除 \t \n \r 外的控制字符
        t = String(t.unicodeScalars.filter { $0.value >= 0x20 || $0 == "\t" || $0 == "\n" || $0 == "\r" })

        // 嵌入式 ```json ... ``` 围栏优先
        if let fenced = extractFencedBlock(t) {
            return extractOuterJSONObject(fenced)
        }
        // 顶部围栏（无闭合）
        if t.hasPrefix("```") {
            if let nl = t.firstIndex(of: "\n") {
                t = String(t[t.index(after: nl)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        // 尾部孤立 ```
        if t.hasSuffix("```") {
            t = String(t.dropLast(3)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return extractOuterJSONObject(t)
    }

    private static func extractFencedBlock(_ text: String) -> String? {
        guard let re = try? NSRegularExpression(
            pattern: "```(?:json)?\\s*(.*?)\\s*```", options: [.dotMatchesLineSeparators]
        ) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard let m = re.firstMatch(in: text, options: [], range: range),
              let r = Range(m.range(at: 1), in: text) else { return nil }
        return String(text[r]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 提取首个顶层平衡 {}（逐字符扫描，跳过字符串）。
    static func extractOuterJSONObject(_ text: String) -> String {
        guard let start = text.firstIndex(of: "{") else {
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var depth = 0
        var inString = false
        var escape = false
        var i = start
        while i < text.endIndex {
            let ch = text[i]
            if inString {
                if escape { escape = false }
                else if ch == "\\" { escape = true }
                else if ch == "\"" { inString = false }
            } else if ch == "\"" {
                inString = true
            } else if ch == "{" {
                depth += 1
            } else if ch == "}" {
                depth -= 1
                if depth == 0 {
                    return String(text[start...i])
                }
            }
            i = text.index(after: i)
        }
        return String(text[start...]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 闭合未闭合的 { / [（跳过字符串内容）。
    static func balanceJSONBrackets(_ text: String) -> String {
        var stack: [Character] = []
        var inString = false
        var escape = false
        for ch in text {
            if inString {
                if escape { escape = false }
                else if ch == "\\" { escape = true }
                else if ch == "\"" { inString = false }
                continue
            }
            if ch == "\"" { inString = true }
            else if ch == "{" || ch == "[" { stack.append(ch) }
            else if ch == "}" && stack.last == "{" { stack.removeLast() }
            else if ch == "]" && stack.last == "[" { stack.removeLast() }
        }
        var out = text
        // 截断在字符串中间时先闭合字符串
        if inString { out += "\"" }
        for opener in stack.reversed() {
            out += opener == "[" ? "]" : "}"
        }
        return out
    }

    /// JSON 字符串字面量内的裸换行/制表符转义。
    static func escapeControlCharsInStrings(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.count)
        var inString = false
        var escape = false
        for ch in text {
            if !inString {
                if ch == "\"" { inString = true }
                out.append(ch)
                continue
            }
            if escape {
                escape = false
                out.append(ch)
                continue
            }
            if ch == "\\" {
                escape = true
                out.append(ch)
                continue
            }
            if ch == "\"" {
                inString = false
                out.append(ch)
                continue
            }
            switch ch {
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                if let scalar = ch.unicodeScalars.first, scalar.value < 0x20 { continue }
                out.append(ch)
            }
        }
        return out
    }
}
