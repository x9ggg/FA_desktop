import SwiftUI

/// 二元决策.txt 的节点摘要索引（进程级只解析一次，供"未走分支"文案使用）。
private enum DecisionTreeCatalog {
    static let nodes: [String: DecisionTreeNode] = {
        var map: [String: DecisionTreeNode] = [:]
        for section in DecisionTree.parseDecisionTree(PromptLibrary.shared.strategyText("二元决策.txt")) {
            for node in section.nodes { map[node.id] = node }
        }
        return map
    }()

    static func node(_ rawID: String) -> DecisionTreeNode? {
        let id = rawID.trimmingCharacters(in: CharacterSet(charactersIn: "§ \t"))
        return nodes[id]
    }
}

/// "决策树"页：把 traceRows + terminal 画成纵向二元决策流程图。
/// 布局全部使用固定常量（卡片宽高 / 连接段高度），内容尺寸可直接算出，
/// 因此不需要嵌套 GeometryReader；缩放 = scaleEffect + 计算出的 frame。
struct DecisionGraphView: View {
    @ObservedObject var vm: WorkbenchViewModel

    @State private var scale: CGFloat = 1
    @State private var gestureBase: CGFloat = 1
    @State private var selectedNode: Int?

    // MARK: - 布局常量

    private let ghostW: CGFloat = 148 // 未走分支虚线框宽
    private let gapW: CGFloat = 14 // 卡片与虚线框间距（同时是虚线引出线长度）
    private let cardW: CGFloat = 300
    private let cardH: CGFloat = 78
    private let linkH: CGFloat = 30 // 节点之间的连接段高度
    private let bandH: CGFloat = 34 // 阶段分隔带高度
    private let terminalW: CGFloat = 420
    private let padH: CGFloat = 12
    private let padV: CGFloat = 10
    private static let minScale: CGFloat = 0.5
    private static let maxScale: CGFloat = 2.0

    private var rowW: CGFloat { ghostW * 2 + gapW * 2 + cardW }
    private var centerX: CGFloat { rowW / 2 }
    private var contentW: CGFloat { rowW + padH * 2 }
    private var contentH: CGFloat { items.reduce(padV * 2) { $0 + $1.height(cardH: cardH, linkH: linkH, bandH: bandH) } }

    private var d: AnalysisDisplay? { vm.display }

    // MARK: - body

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("二元决策树")
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(Theme.fg)

            hud

            Divider().overlay(Theme.surface4)

            if items.isEmpty {
                Text("—（提交分析后此处生成决策树）")
                    .font(.system(size: 12))
                    .foregroundColor(Theme.fg3)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Theme.bg)
                    .cornerRadius(Theme.radius)
            } else {
                graphArea
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.surface1)
    }

    // MARK: - 顶部 HUD

    private var hud: some View {
        let gateCount = (d?.traceRows ?? []).filter { $0.phase == "闸门" }.count
        let stratCount = (d?.traceRows ?? []).filter { $0.phase == "策略" }.count
        let gate = d?.gateResult ?? ""
        return HStack(spacing: 6) {
            chip("节点 \((d?.traceRows ?? []).count)", Theme.fg)
            chip("闸门 \(gateCount)", Theme.accentBlue)
            chip("策略 \(stratCount)", Theme.accent)
            chip("gate \(gate.isEmpty ? "—" : gate)", Self.gateColor(gate))
            chip("终点 \(terminalHeadline)", terminalTint)
            Spacer(minLength: 0)
        }
    }

    private func chip(_ text: String, _ color: Color) -> some View {
        Text(text)
            .font(Theme.mono(10))
            .foregroundColor(color)
            .lineLimit(1)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Theme.surface3)
            .cornerRadius(4)
    }

    private var terminalHeadline: String {
        guard let t = d?.terminal, !t.nodeID.isEmpty else { return "—" }
        return "§\(t.nodeID) \(t.outcomeZH)"
    }

    private var terminalTint: Color {
        guard let t = d?.terminal, !t.nodeID.isEmpty else { return Theme.fg3 }
        return Self.outcomeColor(t.outcome)
    }

    // MARK: - 图区（滚动 + 缩放）

    private var graphArea: some View {
        GeometryReader { geo in
            ScrollView([.vertical, .horizontal]) {
                graphBody
                    .frame(width: contentW, height: contentH, alignment: .top)
                    .scaleEffect(scale, anchor: .topLeading)
                    .frame(width: contentW * scale, height: contentH * scale, alignment: .topLeading)
            }
            .background(Theme.bg)
            .cornerRadius(Theme.radius)
            .gesture(
                MagnifyGesture()
                    .onChanged { v in scale = Self.clampScale(gestureBase * v.magnification) }
                    .onEnded { _ in gestureBase = scale }
            )
            .overlay(alignment: .topTrailing) {
                zoomBar(fit: fitScale(viewportW: geo.size.width))
                    .padding(8)
            }
        }
    }

    private func zoomBar(fit: CGFloat) -> some View {
        HStack(spacing: 4) {
            zoomButton("−") { setScale(scale - 0.1) }
            Text("\(Int(scale * 100))%")
                .font(Theme.mono(10))
                .foregroundColor(Theme.fg2)
                .frame(width: 36)
            zoomButton("+") { setScale(scale + 0.1) }
            zoomButton("适配") { setScale(fit) }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(Theme.surface3.opacity(0.92))
        .cornerRadius(Theme.radius)
    }

    private func zoomButton(_ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(Theme.fg2)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Theme.surface4)
                .cornerRadius(4)
        }
        .buttonStyle(.plain)
    }

    private func setScale(_ v: CGFloat) {
        scale = Self.clampScale(v)
        gestureBase = scale
    }

    private static func clampScale(_ v: CGFloat) -> CGFloat {
        min(max(v, minScale), maxScale)
    }

    private func fitScale(viewportW: CGFloat) -> CGFloat {
        guard viewportW > 1 else { return 1 }
        return Self.clampScale((viewportW - 4) / contentW)
    }

    // MARK: - 树主体

    private var graphBody: some View {
        VStack(spacing: 0) {
            ForEach(items) { item in
                switch item {
                case .band(_, let title, let sub):
                    phaseBand(title: title, sub: sub)
                case .link(_, let side, let label):
                    linkSegment(side: side, label: label)
                case .node(_, let node):
                    nodeRow(node)
                case .terminal(_, let title, let label, let colorKey, let note):
                    terminalCard(title: title, label: label, color: Self.outcomeColor(colorKey), note: note)
                }
            }
        }
        .padding(.horizontal, padH)
        .padding(.vertical, padV)
    }

    // MARK: 阶段分隔带

    private func phaseBand(title: String, sub: String) -> some View {
        HStack(spacing: 8) {
            Rectangle().fill(Theme.surface4).frame(height: 1)
            VStack(spacing: 1) {
                Text(title)
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(title.hasPrefix("阶段一") ? Theme.accentBlue : Theme.accent)
                Text(sub)
                    .font(.system(size: 9))
                    .foregroundColor(Theme.fg3)
            }
            .lineLimit(1)
            Rectangle().fill(Theme.surface4).frame(height: 1)
        }
        .frame(width: rowW, height: bandH)
    }

    // MARK: 连接段

    private func linkSegment(side: BranchSide, label: String) -> some View {
        ZStack {
            Path { p in
                p.move(to: CGPoint(x: centerX, y: 0))
                p.addLine(to: CGPoint(x: centerX, y: linkH - 6))
            }
            .stroke(Theme.surface4, lineWidth: 1.5)
            Path { p in // 箭头
                p.move(to: CGPoint(x: centerX - 4, y: linkH - 7))
                p.addLine(to: CGPoint(x: centerX + 4, y: linkH - 7))
                p.addLine(to: CGPoint(x: centerX, y: linkH - 1))
                p.closeSubpath()
            }
            .fill(Theme.surface4)
            if !label.isEmpty {
                Text(label)
                    .font(.system(size: 9, weight: .bold))
                    .foregroundColor(Self.answerColor(label))
                    .offset(x: side == .no ? -20 : 20, y: -3)
            }
        }
        .frame(width: rowW, height: linkH)
    }

    // MARK: 节点行（左=否 / 右=是；未走的一支画成虚线小框）

    private func nodeRow(_ n: GraphNode) -> some View {
        HStack(spacing: 0) {
            switch n.side {
            case .yes: // 走了「是」（右），未走的「否」画在左侧
                ghostBox(branch: "否", text: n.ghostText)
                dashLead()
                card(n)
                spacerBox(gapW + ghostW)
            case .no: // 走了「否」（左），未走的「是」画在右侧
                spacerBox(ghostW + gapW)
                card(n)
                dashLead()
                ghostBox(branch: "是", text: n.ghostText)
            case .other: // 中性 / 不适用：无明确二元分支
                spacerBox(ghostW + gapW)
                card(n)
                spacerBox(gapW + ghostW)
            }
        }
        .frame(width: rowW, height: cardH)
    }

    private func spacerBox(_ w: CGFloat) -> some View {
        Color.clear.frame(width: w, height: 1)
    }

    private func dashLead() -> some View {
        Path { p in
            p.move(to: CGPoint(x: 0, y: 0.5))
            p.addLine(to: CGPoint(x: gapW, y: 0.5))
        }
        .stroke(Theme.surface4, style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
        .frame(width: gapW, height: 1)
    }

    private func ghostBox(branch: String, text: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(branch) · 未走分支")
                .font(.system(size: 9, weight: .bold))
                .foregroundColor(Theme.fg3)
            Text(text.isEmpty ? "（未走此分支）" : text)
                .font(.system(size: 9))
                .foregroundColor(Theme.fg3)
                .lineLimit(3)
                .truncationMode(.tail)
        }
        .padding(6)
        .frame(width: ghostW, height: 58, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 4)
                .strokeBorder(
                    Theme.surface4,
                    style: StrokeStyle(lineWidth: 1, dash: [4, 3])
                )
        )
    }

    // MARK: 节点卡片

    private func card(_ n: GraphNode) -> some View {
        let color = Self.answerColor(n.row.answer)
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text("§\(n.row.nodeID)")
                    .font(Theme.mono(11))
                    .foregroundColor(n.row.phase == "闸门" ? Theme.accentBlue : Theme.accent)
                Text("步\(n.row.step)")
                    .font(Theme.mono(9))
                    .foregroundColor(Theme.fg3)
                Spacer(minLength: 0)
                Text(n.row.answer.isEmpty ? "—" : n.row.answer)
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(color)
                    .lineLimit(1)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(color.opacity(0.16))
                    .cornerRadius(4)
            }
            Text(n.row.question)
                .font(.system(size: 11))
                .foregroundColor(Theme.fg)
                .lineLimit(2)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(n.row.barBasis.isEmpty ? "K线依据 —" : "K线依据 \(n.row.barBasis)")
                .font(Theme.mono(9))
                .foregroundColor(Theme.fg2)
                .lineLimit(1)
        }
        .padding(8)
        .frame(width: cardW, height: cardH, alignment: .topLeading)
        .background(Theme.surface2)
        .overlay(
            RoundedRectangle(cornerRadius: Theme.radius)
                .strokeBorder(color.opacity(selectedNode == n.id ? 0.9 : 0.45), lineWidth: 1)
        )
        .cornerRadius(Theme.radius)
        .help(n.row.question)
        .onTapGesture { selectedNode = (selectedNode == n.id) ? nil : n.id }
        .popover(
            isPresented: Binding(
                get: { selectedNode == n.id },
                set: { if !$0, selectedNode == n.id { selectedNode = nil } }
            ),
            arrowEdge: .trailing
        ) {
            nodeDetail(n)
        }
    }

    private func nodeDetail(_ n: GraphNode) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("§\(n.row.nodeID)")
                    .font(Theme.mono(12))
                    .foregroundColor(n.row.phase == "闸门" ? Theme.accentBlue : Theme.accent)
                Text(n.row.phase)
                    .font(.system(size: 10))
                    .foregroundColor(Theme.fg3)
                Spacer(minLength: 0)
                Text(n.row.answer.isEmpty ? "—" : n.row.answer)
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(Self.answerColor(n.row.answer))
            }
            Text(n.row.question)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(Theme.fg)
                .fixedSize(horizontal: false, vertical: true)
            if !n.row.barBasis.isEmpty {
                Text("K线依据：\(n.row.barBasis)")
                    .font(Theme.mono(11))
                    .foregroundColor(Theme.fg2)
            }
            if !n.row.reason.isEmpty {
                Text(n.row.reason)
                    .font(.system(size: 11))
                    .foregroundColor(Theme.fg)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if n.side != .other {
                Divider().overlay(Theme.surface4)
                Text("未走的「\(n.side == .yes ? "否" : "是")」分支：\(n.ghostText.isEmpty ? "（策略库未给出摘要）" : n.ghostText)")
                    .font(.system(size: 10))
                    .foregroundColor(Theme.fg3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .frame(width: 340, alignment: .leading)
    }

    // MARK: 终点卡片

    private func terminalCard(title: String, label: String, color: Color, note: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 13, weight: .bold))
                .foregroundColor(color)
                .lineLimit(1)
            if !label.isEmpty {
                Text(label)
                    .font(.system(size: 11))
                    .foregroundColor(Theme.fg)
                    .lineLimit(2)
                    .truncationMode(.tail)
            }
            if !note.isEmpty {
                Text(note)
                    .font(.system(size: 10))
                    .foregroundColor(Theme.fg3)
                    .lineLimit(2)
            }
        }
        .padding(10)
        .frame(width: terminalW, height: note.isEmpty ? 78 : 98, alignment: .topLeading)
        .background(Theme.surface3)
        .overlay(
            RoundedRectangle(cornerRadius: Theme.radius)
                .strokeBorder(color.opacity(0.8), lineWidth: 1.5)
        )
        .cornerRadius(Theme.radius)
        .frame(width: rowW, alignment: .center)
    }

    // MARK: - 配色

    private static func answerColor(_ answer: String) -> Color {
        let a = answer.trimmingCharacters(in: .whitespaces)
        if a.hasPrefix("是") { return Theme.success }
        if a.hasPrefix("否") { return Theme.danger }
        if a.hasPrefix("中性") || a.hasPrefix("等待") { return Theme.warning }
        if a.hasPrefix("不适用") || a.isEmpty { return Theme.fg3 }
        if a.hasPrefix("多头") { return Theme.success }
        if a.hasPrefix("空头") { return Theme.danger }
        return Theme.fg2
    }

    private static func gateColor(_ gate: String) -> Color {
        switch gate {
        case "proceed": return Theme.success
        case "wait": return Theme.warning
        case "": return Theme.fg3
        default: return Theme.fg2
        }
    }

    private static func outcomeColor(_ outcome: String) -> Color {
        switch outcome {
        case "trade": return Theme.success
        case "wait": return Theme.warning
        case "reject": return Theme.danger
        case "proceed": return Theme.accent
        default: return Theme.fg3
        }
    }

    // MARK: - 图元模型

    private enum BranchSide { case yes, no, other }

    private struct GraphNode: Identifiable {
        var row: TraceRow
        var side: BranchSide
        var ghostText: String // 未走的那一支的摘要
        var id: Int { row.id }
    }

    private enum GraphItem: Identifiable {
        case band(Int, String, String)
        case link(Int, BranchSide, String)
        case node(Int, GraphNode)
        case terminal(Int, String, String, String, String) // 标题/label/outcome/说明

        var id: Int {
            switch self {
            case .band(let i, _, _), .link(let i, _, _), .node(let i, _): return i
            case .terminal(let i, _, _, _, _): return i
            }
        }

        func height(cardH: CGFloat, linkH: CGFloat, bandH: CGFloat) -> CGFloat {
            switch self {
            case .band: return bandH
            case .link: return linkH
            case .node: return cardH
            case .terminal(_, _, _, _, let note): return note.isEmpty ? 78 : 98
            }
        }
    }

    /// 由 traceRows + terminal 生成的图元序列（阶段带 / 连接段 / 节点 / 终点）。
    private var items: [GraphItem] {
        guard let d, !d.traceRows.isEmpty else { return [] }
        var out: [GraphItem] = []
        var seq = 0
        func next() -> Int { seq += 1; return seq }

        var lastPhase = ""
        for (i, row) in d.traceRows.enumerated() {
            let node = makeNode(row)
            if row.phase != lastPhase {
                let isGate = row.phase == "闸门"
                out.append(.band(
                    next(),
                    isGate ? "阶段一 · 闸门判断" : "阶段二 · 交易决策",
                    isGate ? "gate_trace · §0–§2 定性诊断" : "decision_trace · 结构 → 入场 → 风控 → 下单"
                ))
                lastPhase = row.phase
            } else if i > 0 {
                let prev = makeNode(d.traceRows[i - 1])
                out.append(.link(next(), prev.side, Self.branchLabel(prev.side)))
            }
            out.append(.node(next(), node))
        }

        // 终点
        let lastSide = d.traceRows.last.map { makeNode($0).side } ?? .other
        if let t = d.terminal, !t.nodeID.isEmpty {
            out.append(.link(next(), lastSide, Self.branchLabel(lastSide)))
            out.append(.terminal(
                next(),
                "终点 · §\(t.nodeID) · \(t.outcomeZH)",
                t.label,
                t.outcome,
                d.gateShortcircuited ? "闸门短路：未调用阶段二模型，决策为程序生成" : ""
            ))
        } else if !d.gateResult.isEmpty {
            out.append(.link(next(), lastSide, Self.branchLabel(lastSide)))
            out.append(.terminal(
                next(),
                "终点 · 无终点信息（gate_result=\(d.gateResult)）",
                "",
                "",
                d.gateShortcircuited ? "闸门短路：未调用阶段二模型，决策为程序生成" : ""
            ))
        }
        return out
    }

    private static func branchLabel(_ side: BranchSide) -> String {
        switch side {
        case .yes: return "是"
        case .no: return "否"
        case .other: return ""
        }
    }

    private func makeNode(_ row: TraceRow) -> GraphNode {
        let side = Self.side(of: row.answer)
        let catalog = DecisionTreeCatalog.node(row.nodeID)
        let ghost: String
        switch side {
        case .yes: ghost = catalog?.branchNo ?? ""
        case .no: ghost = catalog?.branchYes ?? ""
        case .other: ghost = ""
        }
        return GraphNode(row: row, side: side, ghostText: ghost)
    }

    private static func side(of answer: String) -> BranchSide {
        let a = answer.trimmingCharacters(in: .whitespaces)
        if a.hasPrefix("是") || a.contains("（是）") { return .yes }
        if a.hasPrefix("否") || a.contains("（否）") { return .no }
        return .other
    }
}
