import Foundation

// MARK: - Tracking Budget (CONTEXT.md / ADR-0033)

/// Optional user-supplied price table; without it, estimated cost is neither set nor displayed.
struct TokenPriceTable: Sendable, Codable, Equatable {
    /// Price per 1_000_000 prompt tokens (user units, e.g. USD).
    var promptPerMillion: Double
    /// Price per 1_000_000 completion tokens.
    var completionPerMillion: Double

    init(promptPerMillion: Double, completionPerMillion: Double) {
        self.promptPerMillion = promptPerMillion
        self.completionPerMillion = completionPerMillion
    }

    func estimateCost(promptTokens: Int, completionTokens: Int) -> Double {
        let p = Double(promptTokens) / 1_000_000.0 * promptPerMillion
        let c = Double(completionTokens) / 1_000_000.0 * completionPerMillion
        return p + c
    }

    func estimateCost(usage: AIUsage) -> Double {
        estimateCost(promptTokens: usage.promptTokens, completionTokens: usage.completionTokens)
    }
}

/// Explicit maximum run count and token allowance for one Tracking Session.
/// Estimated-cost allowance exists only when the user supplies a TokenPriceTable.
struct TrackingBudget: Sendable, Codable, Equatable {
    /// Hard maximum number of Analysis Runs in this session (must be ≥ 1).
    var maxRunCount: Int
    /// Hard maximum total tokens consumed by session runs (must be ≥ 1).
    var tokenBudget: Int
    /// Optional cost cap; only meaningful when `priceTable` is non-nil.
    var estimatedCostCap: Double?
    /// User-supplied price table. Nil ⇒ cost cap must not be set or displayed.
    var priceTable: TokenPriceTable?

    init(
        maxRunCount: Int,
        tokenBudget: Int,
        estimatedCostCap: Double? = nil,
        priceTable: TokenPriceTable? = nil
    ) throws {
        guard maxRunCount >= 1 else {
            throw TrackingSessionError.invalidBudget("maxRunCount must be ≥ 1")
        }
        guard tokenBudget >= 1 else {
            throw TrackingSessionError.invalidBudget("tokenBudget must be ≥ 1")
        }
        // Cost cap only when price table is present (acceptance #8).
        if estimatedCostCap != nil, priceTable == nil {
            throw TrackingSessionError.costCapRequiresPriceTable
        }
        if let cap = estimatedCostCap, cap <= 0 {
            throw TrackingSessionError.invalidBudget("estimatedCostCap must be > 0 when set")
        }
        if let table = priceTable,
           !table.promptPerMillion.isFinite || !table.completionPerMillion.isFinite
            || table.promptPerMillion < 0 || table.completionPerMillion < 0 {
            throw TrackingSessionError.invalidBudget("price table values must be finite and ≥ 0")
        }
        self.maxRunCount = maxRunCount
        self.tokenBudget = tokenBudget
        self.estimatedCostCap = priceTable == nil ? nil : estimatedCostCap
        self.priceTable = priceTable
    }
}

// MARK: - Pause reasons

/// Why a Tracking Session stopped scheduling new Analysis Runs.
enum TrackingPauseReason: String, Sendable, Codable, Equatable {
    case budgetExhaustedRuns = "budget_exhausted_runs"
    case budgetExhaustedTokens = "budget_exhausted_tokens"
    case budgetExhaustedCost = "budget_exhausted_cost"
    case consecutiveValidationFailures = "consecutive_validation_failures"
    case providerRateLimit = "provider_rate_limit"
    case bindingFault = "binding_fault"
    case userPaused = "user_paused"
    /// Application restart never auto-resumes; session is left paused.
    case applicationRestart = "application_restart"

    var displayLabel: String {
        switch self {
        case .budgetExhaustedRuns: return "运行次数预算耗尽"
        case .budgetExhaustedTokens: return "Token 预算耗尽"
        case .budgetExhaustedCost: return "预计成本上限耗尽"
        case .consecutiveValidationFailures: return "连续校验失败"
        case .providerRateLimit: return "Provider Rate-Limit Pause"
        case .bindingFault: return "Series Binding 故障"
        case .userPaused: return "用户暂停"
        case .applicationRestart: return "应用重启（不会自动恢复）"
        }
    }
}

/// Lifecycle of one Tracking Session (default: no session / inactive).
enum TrackingSessionStatus: String, Sendable, Codable, Equatable {
    /// No active session (Continuous Tracking default).
    case inactive
    /// Authorized and may schedule the next Analysis Run on the next trigger bar.
    case active
    /// Paused; requires explicit user action to resume (never auto on restart).
    case paused
}

// MARK: - Tracking Session

struct TrackingSessionID: Hashable, Sendable, Codable, Equatable {
    let value: String
    init(_ value: String = UUID().uuidString.lowercased()) { self.value = value }
}

/// User-authorized, bounded sequence of Analysis Runs for one Series Binding (ADR-0033).
struct TrackingSession: Sendable, Codable, Equatable {
    let id: TrackingSessionID
    /// Identity key of the bound Market Series (one Series Binding).
    let seriesIdentityKey: String
    /// Display summary for UI.
    let seriesDisplaySummary: String
    let budget: TrackingBudget
    var status: TrackingSessionStatus
    var pauseReason: TrackingPauseReason?
    /// Completed Analysis Runs attributed to this session.
    var completedRunCount: Int
    /// Cumulative tokens (prompt+completion totals as reported).
    var tokensUsed: Int
    var promptTokensUsed: Int
    var completionTokensUsed: Int
    /// Cumulative estimated cost when price table is present; otherwise always nil.
    var estimatedCostUsed: Double?
    /// Open time (UTC ms) of the forming bar that should trigger the next run; nil when unknown.
    var nextTriggerBarOpenTimeUTCMs: Double?
    /// Consecutive validation-failure streak (resets on success).
    var consecutiveValidationFailures: Int
    /// Bars that closed while paused/rate-limited/down — recorded but never backfilled.
    var missedTriggerBarOpenTimesUTCMs: [Double]
    let createdAtUTC: Date
    var updatedAtUTC: Date
    /// When true, session was restored from disk and must not auto-resume.
    var restoredFromDisk: Bool

    /// Continuous UI summary: runs, tokens, optional cost, next bar, pause reason.
    var statusDisplayLine: String {
        var parts: [String] = []
        parts.append("跟踪 \(completedRunCount)/\(budget.maxRunCount) 次")
        parts.append("token \(tokensUsed)/\(budget.tokenBudget)")
        if let table = budget.priceTable {
            let used = estimatedCostUsed ?? 0
            if let cap = budget.estimatedCostCap {
                parts.append(String(format: "成本 ≈ %.4f/%.4f", used, cap))
            } else {
                parts.append(String(format: "成本 ≈ %.4f（无上限）", used))
            }
            _ = table
        }
        if let next = nextTriggerBarOpenTimeUTCMs {
            parts.append("下次触发棒 \(Int(next))")
        }
        switch status {
        case .inactive:
            parts.append("未启用")
        case .active:
            parts.append("进行中")
        case .paused:
            parts.append("已暂停" + (pauseReason.map { "：\($0.displayLabel)" } ?? ""))
        }
        return parts.joined(separator: " · ")
    }

    var isSchedulingAllowed: Bool {
        status == .active && pauseReason == nil
    }

    /// Estimated cost is only meaningful when a price table was supplied.
    var displaysEstimatedCost: Bool {
        budget.priceTable != nil
    }
}

// MARK: - Errors

enum TrackingSessionError: Error, Equatable, LocalizedError {
    case invalidBudget(String)
    case costCapRequiresPriceTable
    case bindingRequired
    case alreadyActive
    case notActive
    case seriesMismatch
    case budgetAlreadyExhausted

    var errorDescription: String? {
        switch self {
        case .invalidBudget(let m): return "无效 Tracking Budget：\(m)"
        case .costCapRequiresPriceTable:
            return "只有用户提供价格表时才允许设置预计成本上限。"
        case .bindingRequired:
            return "启用 Tracking Session 需要已确认的 Series Binding。"
        case .alreadyActive:
            return "已有进行中的 Tracking Session。"
        case .notActive:
            return "当前没有活动的 Tracking Session。"
        case .seriesMismatch:
            return "Tracking Session 绑定的 Series Binding 与当前不一致。"
        case .budgetAlreadyExhausted:
            return "Tracking Budget 已耗尽；请显式创建新的 Tracking Session。"
        }
    }
}

// MARK: - Observation / Effect (ADR-0033 pause policy seam)

/// Narrow market-coordination observation fed into `TrackingSessionController.observe`.
/// Intentionally free of market-data module types so the controller stays independently testable.
struct TrackingObservation: Sendable, Equatable {
    /// Identity key of the currently active Series Binding, if any.
    var activeSeriesIdentityKey: String?
    /// Whether the provider is under Provider Rate-Limit Pause.
    var isRateLimitPaused: Bool
    /// Binding Fault message when present; nil when the binding is healthy.
    var bindingFaultMessage: String?
    /// Whether a confirmed Series Binding is currently established for the active series.
    var hasConfirmedBinding: Bool

    init(
        activeSeriesIdentityKey: String? = nil,
        isRateLimitPaused: Bool = false,
        bindingFaultMessage: String? = nil,
        hasConfirmedBinding: Bool = false
    ) {
        self.activeSeriesIdentityKey = activeSeriesIdentityKey
        self.isRateLimitPaused = isRateLimitPaused
        self.bindingFaultMessage = bindingFaultMessage
        self.hasConfirmedBinding = hasConfirmedBinding
    }
}

/// Pure description of consequences from a Tracking Session lifecycle step.
/// ViewModel applies side effects (persist, settings mirror, cancel wait) from this value only.
struct TrackingEffect: Sendable, Equatable {
    var didPause: Bool
    var pauseReason: TrackingPauseReason?
    var shouldCancelPendingWait: Bool
    var shouldPersistSession: Bool
    /// Mirror of whether the session is runnable (`status == .active`). Single source for the tracking toggle.
    var keepAnalysisFlag: Bool
    var statusLine: String

    /// Idempotent empty effect: no pause, no persist, no cancel. `keepAnalysisFlag` still reflects runnable state.
    static func noop(keepAnalysisFlag: Bool, statusLine: String) -> TrackingEffect {
        TrackingEffect(
            didPause: false,
            pauseReason: nil,
            shouldCancelPendingWait: false,
            shouldPersistSession: false,
            keepAnalysisFlag: keepAnalysisFlag,
            statusLine: statusLine
        )
    }
}

// MARK: - Controller (pure domain lifecycle)

/// Owns Tracking Session start/pause/budget accounting. No network, no auto-resume.
struct TrackingSessionController: Sendable, Equatable {
    /// Threshold of consecutive validation failures that pauses the session.
    static let validationFailurePauseThreshold = 2

    private(set) var session: TrackingSession?

    /// Continuous Tracking is off by default (no session).
    var isEnabled: Bool {
        guard let session else { return false }
        return session.status == .active || session.status == .paused
    }

    var statusDisplayLine: String {
        session?.statusDisplayLine ?? "持续跟踪：关闭（默认）"
    }

    /// Whether the session may schedule new Analysis Runs right now.
    var isRunnable: Bool {
        session?.status == .active
    }

    // MARK: Start

    /// Create a Tracking Session bound to one Series Binding with required budgets.
    @discardableResult
    mutating func start(
        binding: ConfirmedSeriesBinding,
        budget: TrackingBudget,
        now: Date = Date(),
        id: TrackingSessionID = TrackingSessionID()
    ) throws -> TrackingEffect {
        if let existing = session, existing.status == .active {
            throw TrackingSessionError.alreadyActive
        }
        let series = binding.marketSeries
        session = TrackingSession(
            id: id,
            seriesIdentityKey: series.identityKey,
            seriesDisplaySummary: binding.displaySummary,
            budget: budget,
            status: .active,
            pauseReason: nil,
            completedRunCount: 0,
            tokensUsed: 0,
            promptTokensUsed: 0,
            completionTokensUsed: 0,
            estimatedCostUsed: budget.priceTable == nil ? nil : 0,
            nextTriggerBarOpenTimeUTCMs: nil,
            consecutiveValidationFailures: 0,
            missedTriggerBarOpenTimesUTCMs: [],
            createdAtUTC: now,
            updatedAtUTC: now,
            restoredFromDisk: false
        )
        return effectAfterLifecycleChange(
            didPause: false,
            shouldCancelPendingWait: false,
            shouldPersistSession: true
        )
    }

    // MARK: Pause / stop

    mutating func pause(reason: TrackingPauseReason, now: Date = Date()) {
        guard var s = session else { return }
        s.status = .paused
        s.pauseReason = reason
        s.updatedAtUTC = now
        // Clear pending trigger so downtime does not schedule a catch-up.
        s.nextTriggerBarOpenTimeUTCMs = nil
        session = s
    }

    /// Explicit user stop — session returns to inactive (off).
    @discardableResult
    mutating func stop(now: Date = Date()) -> TrackingEffect {
        guard var s = session else {
            return effectAfterLifecycleChange(
                didPause: false,
                shouldCancelPendingWait: true,
                shouldPersistSession: true
            )
        }
        s.status = .inactive
        s.pauseReason = .userPaused
        s.nextTriggerBarOpenTimeUTCMs = nil
        s.updatedAtUTC = now
        session = s
        return effectAfterLifecycleChange(
            didPause: false,
            shouldCancelPendingWait: true,
            shouldPersistSession: true
        )
    }

    /// User-authorized resume after pause (never called automatically on restart).
    @discardableResult
    mutating func resume(bindingSeriesIdentityKey: String?, now: Date = Date()) throws -> TrackingEffect {
        guard var s = session else { throw TrackingSessionError.notActive }
        guard s.status == .paused else { throw TrackingSessionError.notActive }
        guard let bindingSeriesIdentityKey,
              bindingSeriesIdentityKey == s.seriesIdentityKey else {
            throw TrackingSessionError.seriesMismatch
        }
        guard budgetExhaustionReason(s) == nil else {
            throw TrackingSessionError.budgetAlreadyExhausted
        }
        s.status = .active
        s.pauseReason = nil
        s.consecutiveValidationFailures = 0
        s.restoredFromDisk = false
        s.updatedAtUTC = now
        session = s
        return effectAfterLifecycleChange(
            didPause: false,
            shouldCancelPendingWait: false,
            shouldPersistSession: true
        )
    }

    // MARK: Market-coordination observe (pause policy ownership)

    /// Feed a narrow coordination observation. When the session is active and a pause condition
    /// applies (priority: binding identity mismatch → rate-limit → binding fault), records the
    /// current next trigger bar as missed, pauses, and returns an effect. Non-active sessions
    /// are an idempotent no-op (no effect side-flags, no persist). Fault clearing never auto-resumes.
    mutating func observe(_ observation: TrackingObservation, now: Date = Date()) -> TrackingEffect {
        guard let s = session, s.status == .active else {
            return TrackingEffect.noop(keepAnalysisFlag: isRunnable, statusLine: statusDisplayLine)
        }

        let pauseReason: TrackingPauseReason?
        if !observation.hasConfirmedBinding
            || observation.activeSeriesIdentityKey != s.seriesIdentityKey {
            pauseReason = .bindingFault
        } else if observation.isRateLimitPaused {
            pauseReason = .providerRateLimit
        } else if observation.bindingFaultMessage != nil {
            pauseReason = .bindingFault
        } else {
            pauseReason = nil
        }

        guard let reason = pauseReason else {
            return TrackingEffect.noop(keepAnalysisFlag: true, statusLine: statusDisplayLine)
        }

        return pauseForPolicy(reason: reason, now: now)
    }

    /// Pause with ADR-0033 miss bookkeeping and a full effect (shared by observe and budget paths).
    @discardableResult
    mutating func pauseForPolicy(reason: TrackingPauseReason, now: Date = Date()) -> TrackingEffect {
        guard let s = session, s.status == .active else {
            return TrackingEffect.noop(keepAnalysisFlag: isRunnable, statusLine: statusDisplayLine)
        }
        // Record current next trigger bar as missed before clearing it (never backfill).
        if let next = s.nextTriggerBarOpenTimeUTCMs {
            noteMissedTriggerBar(openTimeUTCMs: next, now: now)
        }
        pause(reason: reason, now: now)
        return TrackingEffect(
            didPause: true,
            pauseReason: reason,
            shouldCancelPendingWait: true,
            shouldPersistSession: true,
            keepAnalysisFlag: false,
            statusLine: statusDisplayLine
        )
    }

    /// Effect describing current session state after an explicit lifecycle change (start/resume/stop).
    func effectAfterLifecycleChange(
        didPause: Bool,
        shouldCancelPendingWait: Bool,
        shouldPersistSession: Bool
    ) -> TrackingEffect {
        TrackingEffect(
            didPause: didPause,
            pauseReason: didPause ? session?.pauseReason : nil,
            shouldCancelPendingWait: shouldCancelPendingWait,
            shouldPersistSession: shouldPersistSession,
            keepAnalysisFlag: isRunnable,
            statusLine: statusDisplayLine
        )
    }

    /// Effect when enable is refused (no binding / start error): toggle off, no session write required.
    func effectForEnableFailure(statusLine: String? = nil) -> TrackingEffect {
        TrackingEffect(
            didPause: false,
            pauseReason: nil,
            shouldCancelPendingWait: false,
            shouldPersistSession: false,
            keepAnalysisFlag: false,
            statusLine: statusLine ?? statusDisplayLine
        )
    }

    // MARK: Trigger bar bookkeeping

    /// Record the forming bar that should fire the next Analysis Run.
    mutating func setNextTriggerBar(openTimeUTCMs: Double?, now: Date = Date()) {
        guard var s = session, s.status == .active else { return }
        s.nextTriggerBarOpenTimeUTCMs = openTimeUTCMs
        s.updatedAtUTC = now
        session = s
    }

    /// A bar closed while the session could not run (pause / rate-limit / downtime).
    /// Records the miss and never schedules a backfill run for it.
    mutating func noteMissedTriggerBar(openTimeUTCMs: Double, now: Date = Date()) {
        guard var s = session else { return }
        if !s.missedTriggerBarOpenTimesUTCMs.contains(where: { abs($0 - openTimeUTCMs) < 0.5 }) {
            s.missedTriggerBarOpenTimesUTCMs.append(openTimeUTCMs)
        }
        // Never set nextTrigger to a missed bar for catch-up.
        s.updatedAtUTC = now
        session = s
    }

    /// Whether the controller may start a new Analysis Run right now.
    func canStartRun(bindingSeriesIdentityKey: String?) -> Bool {
        guard let s = session, s.isSchedulingAllowed else { return false }
        guard let key = bindingSeriesIdentityKey, key == s.seriesIdentityKey else { return false }
        return !isBudgetExhausted(s)
    }

    /// Remaining hard token allowance available to the next Analysis Run.
    var remainingTokenAllowance: Int? {
        guard let s = session, s.status == .active else { return nil }
        return max(0, s.budget.tokenBudget - s.tokensUsed)
    }

    // MARK: Accounting after a run

    /// Attribute a finished Analysis Run to the session; may auto-pause on budget or failures.
    /// Returns a `TrackingEffect` of the same shape as rate-limit / binding-fault observe pauses.
    @discardableResult
    mutating func recordCompletedRun(
        usage: AIUsage,
        validationFailed: Bool,
        now: Date = Date()
    ) -> TrackingEffect {
        guard var s = session else {
            return TrackingEffect.noop(keepAnalysisFlag: false, statusLine: statusDisplayLine)
        }
        guard s.status == .active || s.status == .paused else {
            return TrackingEffect.noop(keepAnalysisFlag: false, statusLine: statusDisplayLine)
        }

        s.completedRunCount += 1
        s.promptTokensUsed += usage.promptTokens
        s.completionTokensUsed += usage.completionTokens
        s.tokensUsed += usage.totalTokens > 0
            ? usage.totalTokens
            : (usage.promptTokens + usage.completionTokens)

        if let table = s.budget.priceTable {
            let delta = table.estimateCost(usage: usage)
            s.estimatedCostUsed = (s.estimatedCostUsed ?? 0) + delta
        } else {
            s.estimatedCostUsed = nil
        }

        if validationFailed {
            s.consecutiveValidationFailures += 1
        } else {
            s.consecutiveValidationFailures = 0
        }

        s.updatedAtUTC = now
        session = s

        if s.status == .active {
            if s.consecutiveValidationFailures >= Self.validationFailurePauseThreshold {
                return pauseForPolicy(reason: .consecutiveValidationFailures, now: now)
            }
            if let reason = budgetExhaustionReason(s) {
                return pauseForPolicy(reason: reason, now: now)
            }
        }
        return effectAfterLifecycleChange(
            didPause: false,
            shouldCancelPendingWait: false,
            shouldPersistSession: true
        )
    }

    /// External faults from market-data coordination (direct entry; prefer `observe`).
    mutating func noteProviderRateLimit(now: Date = Date()) {
        _ = pauseForPolicy(reason: .providerRateLimit, now: now)
    }

    mutating func noteBindingFault(now: Date = Date()) {
        _ = pauseForPolicy(reason: .bindingFault, now: now)
    }

    // MARK: Restart policy (ADR-0033)

    /// Apply restart policy: restored sessions never auto-resume.
    /// Call after decoding persisted state on application launch.
    mutating func applyRestartPolicy(now: Date = Date()) {
        guard var s = session else { return }
        if s.status == .active || s.status == .paused {
            s.status = .paused
            s.pauseReason = .applicationRestart
            s.nextTriggerBarOpenTimeUTCMs = nil
            s.restoredFromDisk = true
            s.updatedAtUTC = now
            session = s
        }
    }

    /// Serialize session for disk. On load, always call `applyRestartPolicy`.
    func persistedState() -> TrackingSession? {
        session
    }

    mutating func restorePersisted(_ saved: TrackingSession?, now: Date = Date()) {
        session = saved
        applyRestartPolicy(now: now)
    }

    // MARK: Helpers

    private func isBudgetExhausted(_ s: TrackingSession) -> Bool {
        budgetExhaustionReason(s) != nil
    }

    private func budgetExhaustionReason(_ s: TrackingSession) -> TrackingPauseReason? {
        if s.completedRunCount >= s.budget.maxRunCount {
            return .budgetExhaustedRuns
        }
        if s.tokensUsed >= s.budget.tokenBudget {
            return .budgetExhaustedTokens
        }
        if let cap = s.budget.estimatedCostCap,
           s.budget.priceTable != nil,
           let used = s.estimatedCostUsed,
           used >= cap {
            return .budgetExhaustedCost
        }
        return nil
    }
}

// MARK: - Persistence helpers

enum TrackingSessionStore {
    static var fileURL: URL {
        AppPaths.configDir.appendingPathComponent("tracking_session.json")
    }

    static func load() -> TrackingSession? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        return try? JSONDecoder().decode(TrackingSession.self, from: data)
    }

    static func save(_ session: TrackingSession?) {
        AppPaths.ensureDirs()
        let url = fileURL
        if let session {
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            if let data = try? enc.encode(session) {
                try? data.write(to: url, options: .atomic)
            }
        } else {
            try? FileManager.default.removeItem(at: url)
        }
    }
}
