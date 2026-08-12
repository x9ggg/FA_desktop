import Foundation

/// 二元决策树解析（供 UI 全树展示）与闸门短路合成。

struct DecisionTreeNode: Sendable, Identifiable {
    var id: String        // 节点号，如 "2.3"、"9.0P"
    var title: String
    var branchYes: String // 是 分支摘要
    var branchNo: String  // 否 分支摘要
}

struct DecisionTreeSection: Sendable, Identifiable {
    var id: String        // 章号，如 "2"
    var title: String
    var nodes: [DecisionTreeNode]
}

enum DecisionTree {
    /// 解析 二元决策.txt：`## N. 章` / `### N.N 节点`，抽取 是/否 分支摘要。
    static func parseDecisionTree(_ text: String) -> [DecisionTreeSection] {
        var sections: [DecisionTreeSection] = []
        var currentSection: DecisionTreeSection?
        var currentNode: DecisionTreeNode?

        let sectionRe = try? NSRegularExpression(pattern: "^##\\s+(\\d+)\\.\\s+(.+)$")
        let nodeRe = try? NSRegularExpression(pattern: "^###\\s+([\\d.]+[A-Z]?)\\s+(.+)$")
        let branchRe = try? NSRegularExpression(pattern: "^(是|否)(?:[，,][^：:\\n]+)?[：:]\\s*(.*)$")

        func flushNode() {
            if let node = currentNode {
                currentSection?.nodes.append(node)
                currentNode = nil
            }
        }
        func flushSection() {
            flushNode()
            if let s = currentSection { sections.append(s) }
            currentSection = nil
        }
        func firstMatch(_ re: NSRegularExpression?, _ line: String) -> [String]? {
            guard let re else { return nil }
            let range = NSRange(line.startIndex..., in: line)
            guard let m = re.firstMatch(in: line, options: [], range: range) else { return nil }
            var groups: [String] = []
            for i in 0..<m.numberOfRanges {
                if let r = Range(m.range(at: i), in: line) {
                    groups.append(String(line[r]))
                } else {
                    groups.append("")
                }
            }
            return groups
        }

        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(rawLine)
            if let g = firstMatch(sectionRe, line) {
                flushSection()
                currentSection = DecisionTreeSection(id: g[1], title: g[2], nodes: [])
                continue
            }
            if let g = firstMatch(nodeRe, line) {
                flushNode()
                currentNode = DecisionTreeNode(id: g[1], title: g[2], branchYes: "", branchNo: "")
                continue
            }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if currentNode != nil, let g = firstMatch(branchRe, trimmed) {
                let branch = g[1]
                let rest = g[2]
                if branch == "是" {
                    if currentNode!.branchYes.isEmpty { currentNode!.branchYes = rest }
                } else {
                    if currentNode!.branchNo.isEmpty { currentNode!.branchNo = rest }
                }
                continue
            }
        }
        flushSection()
        return sections
    }

    /// 阶段一 gate_result∈{wait,unknown} 时程序合成阶段二结果（照 build_stage2_gate_wait_response）。
    static func buildStage2GateWaitResponse(stage1: JSONValue) -> JSONValue {
        let gateTrace = stage1["gate_trace"].arrayValue ?? []
        let last = gateTrace.last ?? .object([:])
        let nodeID = last["node_id"].stringValue ?? "1.3"
        let label = last["reason"].stringValue.flatMap { $0.isEmpty ? nil : $0 }
            ?? last["action"].stringValue
            ?? "闸门未通过，等待更清晰信号"

        let gateResult = stage1["gate_result"].stringValue ?? "wait"
        let cycle = stage1["cycle_position"].stringValue ?? ""
        let direction = stage1["direction"].stringValue ?? ""
        let keySignals = stage1["key_signals"].arrayValue ?? []
        let riskWarning = stage1["risk_warning"].stringValue ?? ""

        return .object([
            "decision": .object([
                "order_direction": .null,
                "order_type": .string(ReferenceOrderType.noOrder.rawValue),
                "entry_price": .null,
                "take_profit_price": .null,
                "take_profit_price_2": .null,
                "stop_loss_price": .null,
                "reasoning": .string(
                    "阶段一闸门结论为「\(gateResult)」，在节点 \(nodeID) 停止：\(label)。"
                    + "未进入阶段二策略分支评估。No-Plan 来源：程序闸门。"
                ),
                "diagnosis_confidence": stage1["diagnosis_confidence"].isNull
                    ? .number(0) : stage1["diagnosis_confidence"],
                "diagnosis_confidence_reasoning": .string(
                    riskWarning.isEmpty ? "闸门在 \(nodeID)，市场诊断置信度沿用阶段一。" : riskWarning
                ),
                "trade_confidence": .number(0),
                "trade_confidence_reasoning": .string(
                    "程序安全闸门短路：Stage Two 未调用。模型置信度不作为方案门槛。"
                ),
                "key_factors": .array(Array(keySignals.prefix(5))),
                "watch_points": .array([.string("等待结构明朗或闸门节点转为可继续")]),
                "risk_assessment": .string(riskWarning.isEmpty ? "闸门等待" : riskWarning),
                "invalidation_condition": .null,
            ]),
            "diagnosis_summary": .object([
                "cycle_position": .string(cycle),
                "direction": .string(direction),
                "key_signals": .array(keySignals),
            ]),
            "decision_trace": .array([]),
            "terminal": .object([
                "node_id": .string(nodeID),
                "outcome": .string("wait"),
                "label": .string(label),
            ]),
            "gate_shortcircuited": .bool(true),
            "no_plan_source": .string(NoPlanSource.programGate.rawValue),
            "immediate_opportunity_notice": .null,
            "analysis_conflict": .null,
            "next_bar_prediction": .object([
                "direction": .null,
                "probabilities": .null,
                "reasoning": .string(
                    "阶段一闸门结论为「\(gateResult)」（节点 \(nodeID)），"
                    + "未进入策略分支评估，亦不预测下一根 K 线方向。"
                ),
                "unpredictable": .bool(true),
                "features_used": .array([.string("stage1_diagnosis")]),
            ]),
            "next_cycle_prediction": .object([
                "cycle": .null,
                "direction": .null,
                "probabilities": .null,
                "reasoning": .string("阶段一闸门未通过（\(nodeID)），未进入阶段二周期演变评估。"),
                "unpredictable": .bool(true),
                "features_used": .array([.string("stage1_diagnosis")]),
            ]),
        ])
    }
}
