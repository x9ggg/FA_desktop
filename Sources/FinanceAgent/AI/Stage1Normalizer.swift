import Foundation

/// 阶段一 JSON 归一化核心规则。
enum Stage1Normalizer {
    /// - 拆 {"stage1_diagnosis": {...}} 嵌套
    /// - 程序覆写 direction（§2.3 五信号投票——业务规则）
    /// - 程序节点注入 gate_trace（§1.1 头插，§2.3/§2.4 覆写）
    /// - strategy_files_needed 缺失时跑 router 补齐
    /// - program_features 注入；detected_patterns 合并写回
    /// - 枚举别名归一；bar_by_bar_summary 补齐 5 条；gate_result 缺失→unknown
    static func normalizeStage1(_ raw: JSONValue, frame: KlineFrame) -> JSONValue {
        var stage1 = unwrap(raw)
        guard var obj = stage1.objectValue else { return stage1 }

        // ── 程序覆写 direction（§2.3 投票结果为权威）──
        let (direction, _) = DecisionNodes.judgeDirection(frame)
        obj["direction"] = .string(direction)

        // ── 程序节点注入 gate_trace（剔除模型输出的 1.1/2.3/2.4/14/14.1/汇总节点）──
        let programNodes = DecisionNodes.programGateNodes(frame)
        var trace = obj["gate_trace"]?.arrayValue ?? []
        trace = trace.filter { item in
            let id = item["node_id"].stringValue ?? ""
            if ["1.1", "2.3", "2.4", "14", "14.1"].contains(id) { return false }
            if ["gate_end", "gate_summary", "summary"].contains(id) { return false }
            return true
        }
        // §1.1 头插，§2.3/§2.4 按节点序插入（简化：合并后稳定排序）
        var merged = programNodes + trace
        merged.sort { nodeSortKey($0) < nodeSortKey($1) }
        obj["gate_trace"] = .array(merged)

        stage1 = .object(obj)

        // ── program_features 注入 ──
        obj["program_features"] = MarketFeatures.buildProgramFeaturesDict(frame)
        stage1 = .object(obj)

        // ── detected_patterns 合并写回 ──
        obj["detected_patterns"] = .array(
            PatternRouting.mergeDetectedPatterns(stage1, frame: frame).map { .string($0) }
        )
        stage1 = .object(obj)

        // ── strategy_files_needed 补齐 ──
        let sfn = obj["strategy_files_needed"]?.arrayValue ?? []
        if sfn.isEmpty {
            obj["strategy_files_needed"] = .array(
                StrategyRouter.routeStrategyFiles(stage1: stage1, frame: frame).map { .string($0) }
            )
        }

        // ── 枚举别名归一 + bar_type 服从程序几何表 ──
        let geoBySeq = Dictionary(
            uniqueKeysWithValues: KlineFeatures.computeKlineGeometryFeatures(frame)
                .map { ($0.seq, $0.barType) }
        )
        if var summary = obj["bar_by_bar_summary"]?.arrayValue {
            for i in summary.indices {
                guard var item = summary[i].objectValue else { continue }
                if let ce = item["context_effect"]?.stringValue {
                    item["context_effect"] = .string(normalizeContextEffect(ce))
                }
                if let role = item["role"]?.stringValue, role == "continuation" {
                    item["role"] = .string("confirmation")
                }
                // bar_type 权威 = 程序几何表
                if let barStr = item["bar"]?.stringValue, let seq = parseKSeq(barStr),
                   let programType = geoBySeq[seq] {
                    item["bar_type"] = .string(programType)
                }
                summary[i] = .object(item)
            }
            // 不足 5 条时补齐占位（窗口≥5 根时覆盖 K5–K1）
            let want = min(5, frame.bars.count)
            if summary.count < want {
                let covered = Set(summary.compactMap { $0["bar"].stringValue.flatMap(parseKSeq) })
                for seq in 1...want where !covered.contains(seq) && summary.count < want {
                    summary.append(.object([
                        "bar": .string("K\(seq)"),
                        "role": .string("structure"),
                        "bar_type": .string(geoBySeq[seq] ?? "other"),
                        "context_effect": .string("neutral"),
                        "follow_through": .string(seq == 1 ? "pending" : "no"),
                        "trapped_side": .string("unknown"),
                        "reason": .string("程序补齐占位：模型未输出该K线摘要。"),
                    ]))
                }
                summary.sort { (parseKSeq($0["bar"].stringValue ?? "") ?? 99) < (parseKSeq($1["bar"].stringValue ?? "") ?? 99) }
            }
            obj["bar_by_bar_summary"] = .array(summary)
        }

        // ── gate_result 缺失 → unknown ──
        if obj["gate_result"]?.stringValue == nil {
            obj["gate_result"] = .string("unknown")
        }

        return .object(obj)
    }

    // MARK: - 内部

    /// 拆 {"stage1_diagnosis": {...}} 之类的单键包装。
    static func unwrap(_ raw: JSONValue) -> JSONValue {
        guard let obj = raw.objectValue else { return raw }
        for key in ["stage1_diagnosis", "stage1", "diagnosis"] {
            if let inner = obj[key], inner.objectValue != nil,
               obj["cycle_position"] == nil {
                return inner
            }
        }
        return raw
    }

    static func normalizeContextEffect(_ v: String) -> String {
        switch v {
        case "strengthen_bull": return "strengthens_bull"
        case "strengthen_bear": return "strengthens_bear"
        case "weaken_bull": return "weakens_bull"
        case "weaken_bear": return "weakens_bear"
        default: return v
        }
    }

    static func parseKSeq(_ text: String) -> Int? {
        guard let range = text.range(of: "K\\s*(\\d+)", options: [.regularExpression, .caseInsensitive]) else {
            return nil
        }
        let digits = text[range].filter(\.isNumber)
        return Int(digits)
    }

    /// gate_trace 节点排序键（1.2 → (1,2)）。
    static func nodeSortKey(_ item: JSONValue) -> (Int, Int) {
        let id = item["node_id"].stringValue ?? ""
        let parts = id.split(separator: ".", maxSplits: 1)
        let major = parts.first.flatMap { Int($0) } ?? 999
        let minor = parts.count > 1 ? (Int(parts[1].filter(\.isNumber)) ?? 999) : 0
        return (major, minor)
    }
}
