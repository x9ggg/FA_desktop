import Foundation

/// AI 层对外契约。UI/ViewModel 只依赖这些类型。

enum AnalysisStage: String, Sendable { case stage1, stage2 }

enum OrchestratorEvent: Sendable {
    case insufficientData(String)
    case stage1Started
    case stage1Retry(attempt: Int, reason: String)
    case stage1Failed(String)
    case stage1Done
    case stage2Started(strategyFiles: [String])
    case stage2Retry(attempt: Int, reason: String)
    case stage2Failed(String)
    case stage2Done
    case recordSaved(URL?)
    case cancelled
    /// Fired once when the immutable Analysis Run identity is established.
    case runCreated(AnalysisRunID)
}

/// 流式回调（主线程外调用，UI 侧自行跳线程）
struct StreamCallbacks: Sendable {
    var onEvent: @Sendable (OrchestratorEvent) -> Void = { _ in }
    var onReasoningToken: @Sendable (AnalysisStage, String) -> Void = { _, _ in }
    var onContentToken: @Sendable (AnalysisStage, String) -> Void = { _, _ in }
    /// 每阶段的完整请求消息与原始回复（原始面板展示用）
    var onRoundRecorded: @Sendable (AnalysisRound) -> Void = { _ in }
    var onUsage: @Sendable (AIUsage) -> Void = { _ in }
}

struct AnalysisRound: Sendable {
    var stage: AnalysisStage
    var systemPrompt: String
    var userPrompt: String
    var rawResponse: String
    var validationInfo: String
}

struct AIUsage: Equatable, Sendable {
    var promptTokens = 0
    var cachedPromptTokens = 0
    var completionTokens = 0
    var totalTokens = 0

    mutating func add(_ other: AIUsage) {
        promptTokens += other.promptTokens
        cachedPromptTokens += other.cachedPromptTokens
        completionTokens += other.completionTokens
        totalTokens += other.totalTokens
    }
}

/// Injectable LLM streaming boundary for formal offline tests (no network).
protocol LLMStreamingClient: Sendable {
    func streamChat(
        messages: [ChatMessage],
        provider: ProviderSettings,
        cancel: CancelToken,
        onReasoning: @escaping @Sendable (String) -> Void,
        onContent: @escaping @Sendable (String) -> Void
    ) async throws -> AIReply
}

/// 分析结果（stage JSON 为归一化后的动态 JSON；UI 用便捷访问器读取）
struct AnalysisOutcome: Sendable {
    var stage1: JSONValue?
    var stage2: JSONValue?
    var strategyFiles: [String] = []
    var usage = AIUsage()
    var gateShortcircuited = false
    var errorMessage: String? // nil = 成功（仍以 terminalStatus 为准）
    var recordURL: URL?
    /// Immutable Analysis Run identity for this submission.
    var runID: AnalysisRunID?
    /// Terminal end state; nil only if the orchestrator aborted before sealing a run (should not happen).
    var terminalStatus: AnalysisRunTerminalStatus?
    /// Eligible Analysis Snapshot bound to the run.
    var snapshot: AnalysisSnapshot?
    /// No-plan source when no Reference Trading Plan is current.
    var noPlanSource: NoPlanSource?
    /// Immediate Opportunity Notice (non-replayable; not a plan).
    var immediateOpportunityNotice: ImmediateOpportunityNotice?
    /// Analysis Conflict evidence when program and model disagree substantively.
    var analysisConflict: AnalysisConflict?
    /// True when a limit/breakout Reference Trading Plan survived program safeguards.
    var hasReferenceTradingPlan = false
    /// Typed Reference Trading Plan produced by the Program Safety Gate.
    var referencePlan: ReferenceTradingPlan?
}

final class CancelToken: @unchecked Sendable {
    private let lock = NSLock()
    private var _cancelled = false
    var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return _cancelled
    }
    func cancel() {
        lock.lock(); _cancelled = true; lock.unlock()
    }
}
