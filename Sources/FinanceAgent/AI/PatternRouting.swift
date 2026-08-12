import Foundation

/// 阶段一形态标签合并。
enum PatternRouting {
    /// entry_setup_type → detected_patterns 叠加映射
    static let entrySetupTypeOverlay: [String: [String]] = [
        "wedge": ["wedge"],
        "breakout_pullback": ["breakout_pullback"],
        "mtr": ["mtr", "reversal_attempt"],
        "h1": ["h1"],
        "h2": ["h2", "reversal_attempt"],
        "l1": ["l1"],
        "l2": ["l2", "reversal_attempt"],
        "tr_boundary": ["middle_range", "barbwire"],
    ]

    /// key_signals / risk_warning 关键词 → 标签（15 组，顺序稳定）
    static let patternKeywordTags: [(keywords: [String], tag: String)] = [
        (["楔形", "三推", "三推动", "wedge"], "wedge"),
        (["突破测试", "突破回踩", "失败的失败"], "breakout_test"),
        (["假突破", "突破失败", "failed breakout", "突破后快速收复"], "breakout_failure"),
        (["mtr", "主要趋势反转", "趋势反转尝试"], "mtr"),
        (["铁丝网", "barbwire", "凝滞区"], "barbwire"),
        (["重叠度高", "重叠多", "k线重叠", "重叠严重"], "overlap"),
        (["区间下沿", "区间上沿", "区间边界", "交易区间", "交易区间下沿", "交易区间上沿"], "middle_range"),
        (["h1", "h2", "l1", "l2", "计数入场", "high1", "high2", "low1", "low2"], "h1"),
        (["always in", "ail", "ais", "20gb", "缺口棒"], "always_in"),
        (["磁力", "套住", "trapped", "信号失败"], "failed_signal"),
        (["双顶", "双底", "双重顶", "双重底", "double top", "double bottom"], "double_top_bottom"),
        (["上升三角形"], "ascending_triangle"),
        (["下降三角形"], "descending_triangle"),
        (["对称三角形"], "symmetrical_triangle"),
        (["扩张三角形"], "expanding_triangle"),
        (["最终旗形", "final flag", "ffes"], "final_flag"),
    ]

    static let cyclePositionPatternTags: [String: [String]] = [
        "trading_range": ["middle_range", "barbwire", "overlap"],
        "trending_tr": ["middle_range", "overlap"],
    ]

    private static let hlCountSetupRegex = try? NSRegularExpression(
        pattern: "(?<![a-z])(?:h[12]|l[12])(?![a-z])|计数入场|high\\s*[12]|low\\s*[12]",
        options: [.caseInsensitive]
    )

    // MARK: - 公开 API

    /// 合并 4 来源：模型标签 + entry_setup_type + cycle 映射 + 关键词表；
    /// barbwire 需 program_features.barbwire_score≥0.6（barbwire_candidate）门控。
    static func mergeDetectedPatterns(_ stage1: JSONValue, frame: KlineFrame? = nil) -> [String] {
        var patterns: [String] = []
        var seen: Set<String> = []

        func add(_ key: String) {
            let k = key.trimmingCharacters(in: .whitespaces).lowercased()
            if !k.isEmpty && !seen.contains(k) {
                seen.insert(k)
                patterns.append(k)
            }
        }

        // 1) 模型输出
        for p in stage1["detected_patterns"].arrayValue ?? [] {
            if let s = p.stringValue { add(s) }
        }

        // 2) entry_setup_type 叠加
        let est = entrySetupType(stage1)
        for key in entrySetupTypeOverlay[est] ?? [] {
            if key == "barbwire" && !barbwireCandidate(stage1, frame: frame) { continue }
            add(key)
        }

        // 3) cycle_position 映射
        let cp = (stage1["cycle_position"].stringValue ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        for key in cyclePositionPatternTags[cp] ?? [] {
            if key == "barbwire" && !barbwireCandidate(stage1, frame: frame) { continue }
            add(key)
        }

        // 4) key_signals / risk_warning 关键词
        let blob = (stage1["key_signals"].arrayValue ?? [])
            .compactMap { $0.stringValue }
            .joined(separator: " ")
            .lowercased()
        let risk = (stage1["risk_warning"].stringValue ?? "").lowercased()
        let text = "\(blob) \(risk)"
        for (keywords, tag) in patternKeywordTags {
            if tag == "h1" {
                if mentionsHLCountSetup(text) {
                    for hl in ["h1", "h2", "l1", "l2"] where containsIsolated(text, hl) {
                        add(hl)
                    }
                }
                continue
            }
            if tag == "barbwire" {
                guard keywords.contains(where: { text.contains($0.lowercased()) }) else { continue }
                guard shouldSyncBarbwireTag(stage1, text: text, frame: frame) else { continue }
            }
            if keywords.contains(where: { text.contains($0.lowercased()) }) {
                add(tag)
            }
        }
        return patterns
    }

    // MARK: - 内部

    static func entrySetupType(_ stage1: JSONValue) -> String {
        (stage1["bar_analysis"]["entry_setup_type"].stringValue ?? "")
            .trimmingCharacters(in: .whitespaces).lowercased()
    }

    static func barbwireCandidate(_ stage1: JSONValue, frame: KlineFrame?) -> Bool {
        let pf = stage1["program_features"]
        if case .object(let o) = pf {
            if let cand = o["barbwire_candidate"]?.boolValue { return cand }
        }
        if let frame {
            return MarketFeatures.computeSimpleMarketFeatures(frame).barbwireCandidate
        }
        return false
    }

    private static func barbwireKeywordNegated(_ text: String) -> Bool {
        if text.contains("未达阈值") && text.contains("铁丝网") { return true }
        if text.range(of: "铁丝网分数\\s*0\\.\\d+", options: .regularExpression) != nil && text.contains("未达") {
            return true
        }
        return false
    }

    private static func shouldSyncBarbwireTag(_ stage1: JSONValue, text: String, frame: KlineFrame?) -> Bool {
        // program_features 明确否定时禁止自动打标
        if case .object(let o) = stage1["program_features"],
           o["barbwire_candidate"]?.boolValue == false {
            return false
        }
        if barbwireKeywordNegated(text) { return false }
        return barbwireCandidate(stage1, frame: frame)
    }

    static func mentionsHLCountSetup(_ text: String) -> Bool {
        guard let re = hlCountSetupRegex else { return false }
        let range = NSRange(text.startIndex..., in: text)
        return re.firstMatch(in: text, options: [], range: range) != nil
    }

    /// (?<![a-z])tag(?![a-z]) 匹配
    private static func containsIsolated(_ text: String, _ tag: String) -> Bool {
        guard let re = try? NSRegularExpression(pattern: "(?<![a-z])\(tag)(?![a-z])") else { return false }
        let range = NSRange(text.startIndex..., in: text)
        return re.firstMatch(in: text, options: [], range: range) != nil
    }
}
