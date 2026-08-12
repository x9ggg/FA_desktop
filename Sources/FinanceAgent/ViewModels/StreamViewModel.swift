import Foundation

/// "实时"页流式文本缓冲：思考/正文同窗格分段展示。
@MainActor
final class StreamViewModel: ObservableObject {
    enum SegmentKind { case reasoning, content, notice }

    struct Segment: Identifiable, Equatable {
        let id: Int
        var header: String? // 分段标题，如 "—— 阶段一 思考 ——"
        var kind: SegmentKind
        var label: String // 阶段一 | 阶段二 | 追问
        var text: String
    }

    @Published private(set) var segments: [Segment] = []
    @Published private(set) var currentLabel = ""
    @Published private(set) var reasoningChars = 0 // 当前 label 累计
    @Published private(set) var contentChars = 0
    @Published private(set) var totalChars = 0 // 自动滚底触发器
    @Published var phaseTitle = "等待分析"

    // 追问输入态
    @Published var followupInput = ""
    @Published var followupEnabled = false
    @Published var followupStreaming = false
    /// 每次 reset 递增：供 MonoRichTextView 区分"追加"与"清空重来"
    @Published private(set) var generation = 0

    private var nextID = 0

    var statsLine: String {
        let label = currentLabel.isEmpty ? "—" : currentLabel
        if reasoningChars > 0 && contentChars > 0 {
            return "\(label) 思考\(fmt(reasoningChars))+回答\(fmt(contentChars))字"
        }
        if contentChars > 0 { return "\(label) 回答\(fmt(contentChars))字" }
        return "\(label) 思考\(fmt(reasoningChars))字"
    }

    private func fmt(_ n: Int) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        return f.string(from: NSNumber(value: n)) ?? "\(n)"
    }

    func reset() {
        segments = []
        currentLabel = ""
        reasoningChars = 0
        contentChars = 0
        totalChars = 0
        phaseTitle = "等待分析"
        // 注意：不在这里清 followupStreaming。它是"追问是否在飞"的闸门，
        // 只能由追问任务自己在结束时（endFollowup）放开，否则点"清空"会放行第二次发送，
        // 造成两个 send 并发写同一个会话。
        nextID = 0
        generation &+= 1
    }

    func beginStage(_ stage: AnalysisStage) {
        let label = stage == .stage1 ? "阶段一" : "阶段二"
        beginLabel(label)
        phaseTitle = stage == .stage1 ? "阶段一 · 市场诊断" : "阶段二 · 交易决策"
    }

    func beginFollowup(userText: String) {
        beginLabel("追问")
        phaseTitle = "追问"
        appendNotice("【追问】\(userText)")
        followupStreaming = true
    }

    func endFollowup() {
        followupStreaming = false
        phaseTitle = "追问完成"
    }

    private func beginLabel(_ label: String) {
        currentLabel = label
        reasoningChars = 0
        contentChars = 0
    }

    func appendNotice(_ text: String) {
        nextID += 1
        segments.append(Segment(id: nextID, header: nil, kind: .notice, label: currentLabel, text: text))
        totalChars += text.count
    }

    func appendReasoning(label: String, _ token: String) {
        append(kind: .reasoning, label: label, token: token)
        if label == currentLabel { reasoningChars += token.count }
    }

    func appendContent(label: String, _ token: String) {
        append(kind: .content, label: label, token: token)
        if label == currentLabel { contentChars += token.count }
    }

    private func append(kind: SegmentKind, label: String, token: String) {
        if var last = segments.last, last.kind == kind, last.label == label {
            last.text += token
            segments[segments.count - 1] = last
        } else {
            nextID += 1
            let kindZH = kind == .reasoning ? "思考" : "正文"
            segments.append(Segment(
                id: nextID,
                header: "—— \(label) \(kindZH) ——",
                kind: kind,
                label: label,
                text: token
            ))
        }
        totalChars += token.count
    }

    static func label(for stage: AnalysisStage) -> String {
        stage == .stage1 ? "阶段一" : "阶段二"
    }
}
