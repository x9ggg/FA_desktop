import Foundation

// MARK: - Replay Policy Version (ADR-0016, 0017)

/// Versioned deterministic rule set for plan replay (program-owned; model cannot modify).
enum ReplayPolicyVersion: String, Sendable, Codable, Equatable, CaseIterable {
    /// First policy: 20 closed bars max Holding Horizon for every filled Replay Position.
    case v1 = "replay-policy-v1"

    /// Product-default policy version.
    static let current: ReplayPolicyVersion = .v1

    /// Maximum Holding Horizon in closed bars after hypothetical entry (ADR-0016/0017).
    var holdingHorizonBars: Int {
        switch self {
        case .v1: return 20
        }
    }

    var displayLabel: String {
        switch self {
        case .v1: return "Replay Policy v1（持有期 20 根收盘棒）"
        }
    }
}

// MARK: - Plan input for replay

/// Direction of a replayable Reference Trading Plan.
enum ReplayDirection: String, Sendable, Codable, Equatable {
    case long = "做多"
    case short = "做空"

    static func parse(_ raw: String) -> ReplayDirection? {
        switch ProgramSafetyGate.normalizeDirection(raw) {
        case "做多": return .long
        case "做空": return .short
        default: return nil
        }
    }
}

/// Order type admitted by replay (market orders are never replayable).
enum ReplayOrderType: String, Sendable, Codable, Equatable {
    case limit = "限价单"
    case breakout = "突破单"

    static func parse(_ raw: String) -> ReplayOrderType? {
        switch raw.trimmingCharacters(in: .whitespaces) {
        case ReferenceOrderType.limit.rawValue, "limit", "Limit": return .limit
        case ReferenceOrderType.breakout.rawValue, "breakout", "Breakout": return .breakout
        default: return nil
        }
    }
}

/// Immutable levels from a Reference Trading Plan used as replay input.
struct ReplayPlanInput: Equatable, Sendable, Codable {
    var direction: ReplayDirection
    var orderType: ReplayOrderType
    /// Planned Entry Price (R denominator uses this, not the fill).
    var plannedEntry: Double
    var stop: Double
    var tp1: Double
    var tp2: Double?

    /// Absolute distance plannedEntry ↔ stop (one R).
    var oneR: Double { abs(plannedEntry - stop) }

    /// Build from Reference Trading Plan fields; returns nil when geometry/type is not replayable.
    static func fromReference(
        orderType rawType: String,
        direction rawDirection: String,
        entry: Double,
        stop: Double,
        tp1: Double,
        tp2: Double? = nil
    ) -> ReplayPlanInput? {
        guard let orderType = ReplayOrderType.parse(rawType),
              let direction = ReplayDirection.parse(rawDirection)
        else { return nil }
        let plan = ReplayPlanInput(
            direction: direction,
            orderType: orderType,
            plannedEntry: entry,
            stop: stop,
            tp1: tp1,
            tp2: tp2
        )
        guard plan.isGeometricallyValid else { return nil }
        return plan
    }

    var isGeometricallyValid: Bool {
        guard oneR > 0, plannedEntry.isFinite, stop.isFinite, tp1.isFinite else { return false }
        switch direction {
        case .long:
            guard stop < plannedEntry && plannedEntry < tp1 else { return false }
            if let tp2 { guard tp1 < tp2 && tp2.isFinite else { return false } }
        case .short:
            guard tp1 < plannedEntry && plannedEntry < stop else { return false }
            if let tp2 { guard tp2 < tp1 && tp2.isFinite else { return false } }
        }
        return true
    }
}

// MARK: - Fill / Position / Exit

/// Hypothetical entry produced by gap-aware fill rules (ADR-0021).
struct ReplayFill: Equatable, Sendable, Codable {
    /// Replay Fill Price (may differ from Planned Entry on gaps).
    var fillPrice: Double
    /// Planned Entry Price retained for R definition and audit.
    var plannedEntry: Double
    /// Open time (ms) of the Entry Window bar that filled.
    var entryBarOpenTimeUTCMs: Double
    /// True when fill used the bar open due to a gap rule.
    var filledAtOpenGap: Bool
}

/// Independent hypothetical position after a fill inside the Entry Window (ADR-0013).
struct ReplayPosition: Equatable, Sendable, Codable {
    var plan: ReplayPlanInput
    var fill: ReplayFill
    /// Policy that governs this position (fixed at creation; model cannot change).
    var policyVersion: ReplayPolicyVersion
    var holdingHorizonBars: Int

    init(plan: ReplayPlanInput, fill: ReplayFill, policyVersion: ReplayPolicyVersion = .current) {
        self.plan = plan
        self.fill = fill
        self.policyVersion = policyVersion
        // Program rule owns horizon — never taken from the model.
        self.holdingHorizonBars = policyVersion.holdingHorizonBars
    }
}

/// Why a path-resolved position exited.
enum ReplayExitReason: String, Sendable, Codable, Equatable {
    case stop
    case tp1
}

/// Hypothetical exit produced by gap-aware exit rules (ADR-0022).
struct ReplayExit: Equatable, Sendable, Codable {
    var exitPrice: Double
    var reason: ReplayExitReason
    /// Open time (ms) of the exit bar.
    var exitBarOpenTimeUTCMs: Double
    /// Bars after entry at which exit occurred (1...holdingHorizon).
    var barsHeld: Int
    /// True when exit used the bar open due to a gap through the level.
    var exitedAtOpenGap: Bool
}

/// Separate TP2 observation; never changes Primary Replay P&L (ADR-0015).
struct ExtendedTargetHit: Equatable, Sendable, Codable {
    var tp2Price: Double
    /// Open time (ms) of the bar on which TP2 was first observed as reached.
    var barOpenTimeUTCMs: Double
    /// Bars after entry when TP2 was observed.
    var barsHeld: Int
}

// MARK: - Outcome labels & P&L

/// Intuitive Primary Replay outcome state (not a realized trade).
enum PrimaryReplayState: String, Sendable, Codable, Equatable {
    /// Path-resolved exit at TP1 (gross hypothetical profit in R).
    case profit
    /// Path-resolved exit at stop (gross hypothetical loss in R).
    case loss
    /// Holding Horizon reached without TP1 or stop.
    case timedOut
    /// Path Ambiguity or other non-labelable terminal (no win/loss).
    case uncertain
    /// Entry Window closed without a fill.
    case unfilled
    /// Filled but fewer than Holding Horizon bars observed and no terminal exit yet.
    case incomplete
}

/// Gross hypothetical Primary Replay P&L in R multiples (ADR-0015, 0012).
struct PrimaryReplayPnL: Equatable, Sendable, Codable {
    /// R multiple from fill → exit; nil when not a path-resolved terminal exit.
    var rMultiple: Double?
    var state: PrimaryReplayState
    /// Always true in v1: no fees, spread, extra slippage, or currency conversion.
    var isGrossHypothetical: Bool
    /// Always false: product boundary — never account P&L.
    var isAccountPnL: Bool

    static func terminal(rMultiple: Double, state: PrimaryReplayState) -> PrimaryReplayPnL {
        PrimaryReplayPnL(
            rMultiple: rMultiple,
            state: state,
            isGrossHypothetical: true,
            isAccountPnL: false
        )
    }

    static func nonTerminal(state: PrimaryReplayState) -> PrimaryReplayPnL {
        PrimaryReplayPnL(
            rMultiple: nil,
            state: state,
            isGrossHypothetical: true,
            isAccountPnL: false
        )
    }
}

/// High-level Plan Replay Outcome label (never "realized trade").
enum PlanReplayLabel: String, Sendable, Codable, Equatable {
    case win = "win"
    case loss = "loss"
    case timedOut = "timed_out"
    case pathAmbiguity = "path_ambiguity"
    case unfilled = "unfilled"
    case incomplete = "incomplete"

    var displayLabelZH: String {
        switch self {
        case .win: return "假设盈利"
        case .loss: return "假设亏损"
        case .timedOut: return "超时未决"
        case .pathAmbiguity: return "路径不确定"
        case .unfilled: return "未成交过期"
        case .incomplete: return "观察未完成"
        }
    }
}

/// Single-sample contribution to Replay Coverage (ADR-0014).
struct ReplayCoverageSample: Equatable, Sendable, Codable {
    /// Filled positions that reached a terminal evaluation (win/loss/timeout/ambiguity).
    var isEligible: Bool
    /// Trigger and exit ordering fully determined (win/loss/timeout count as resolved paths).
    var isPathResolved: Bool
    /// Mutually exclusive levels touched without order (counts in coverage denominator).
    var isPathAmbiguous: Bool
    var isUnfilled: Bool
    var isTimedOut: Bool
}

/// Aggregate Replay Coverage over many Plan Replay Outcomes.
struct ReplayCoverage: Equatable, Sendable, Codable {
    var eligibleCount: Int
    var pathResolvedCount: Int
    var pathAmbiguousCount: Int
    var unfilledCount: Int
    var timedOutCount: Int

    /// Share of eligible samples whose path can be determined (ambiguous stay in denominator).
    var coverageRatio: Double? {
        guard eligibleCount > 0 else { return nil }
        return Double(pathResolvedCount) / Double(eligibleCount)
    }

    static let empty = ReplayCoverage(
        eligibleCount: 0, pathResolvedCount: 0, pathAmbiguousCount: 0,
        unfilledCount: 0, timedOutCount: 0
    )

    static func aggregate(_ samples: [ReplayCoverageSample]) -> ReplayCoverage {
        var c = ReplayCoverage.empty
        for s in samples {
            if s.isUnfilled { c.unfilledCount += 1 }
            if s.isTimedOut { c.timedOutCount += 1 }
            if s.isEligible {
                c.eligibleCount += 1
                if s.isPathResolved { c.pathResolvedCount += 1 }
                if s.isPathAmbiguous { c.pathAmbiguousCount += 1 }
            }
        }
        return c
    }

    func merging(_ other: ReplayCoverage) -> ReplayCoverage {
        ReplayCoverage(
            eligibleCount: eligibleCount + other.eligibleCount,
            pathResolvedCount: pathResolvedCount + other.pathResolvedCount,
            pathAmbiguousCount: pathAmbiguousCount + other.pathAmbiguousCount,
            unfilledCount: unfilledCount + other.unfilledCount,
            timedOutCount: timedOutCount + other.timedOutCount
        )
    }
}

/// Hypothetical evaluation of a Reference Trading Plan (ADR-0012, 0037).
/// Never creates actual trades, real positions, or account P&L.
struct PlanReplayOutcome: Equatable, Sendable, Codable {
    /// Always true — Plan Replay Outcome is never a realized trade result.
    var isHypothetical: Bool
    /// Always true in v1 — gross, no fees/spread/extra slippage.
    var isGross: Bool
    /// Always false — product does not record executions or account P&L.
    var createsActualTrade: Bool
    /// Always false.
    var recordsAccountPnL: Bool

    var policyVersion: ReplayPolicyVersion
    var label: PlanReplayLabel
    var primaryPnL: PrimaryReplayPnL
    var fill: ReplayFill?
    var position: ReplayPosition?
    var exit: ReplayExit?
    var extendedTargetHit: ExtendedTargetHit?
    /// True when Path Ambiguity prevented a win/loss label.
    var hasPathAmbiguity: Bool
    /// Parent bar whose intrabar order could not be resolved. This lets production
    /// request same-provider lower-timeframe evidence and refine the outcome later.
    var ambiguityBarOpenTimeUTCMs: Double? = nil
    var coverageSample: ReplayCoverageSample
    /// Capture delay inherited from the Analysis Snapshot that produced the plan (ADR-0057 / 0058).
    /// nil when unknown — never invent 0. Enables Calibration Cohort stratification by delay.
    var captureDelaySeconds: TimeInterval? = nil

    /// Presentation helper: short disclaimer for UI / export.
    var hypotheticalDisclaimer: String {
        "假设回放结果（非实际成交）。毛结果、不含费用/点差/额外滑点，不构成账户盈亏。"
    }

    var displayStateLabel: String { label.displayLabelZH }

    /// Stamp snapshot capture delay onto this outcome (post-hoc attribution; does not change labels).
    func withCaptureDelay(_ delay: TimeInterval?) -> PlanReplayOutcome {
        var copy = self
        copy.captureDelaySeconds = delay
        return copy
    }
}

// MARK: - Engine

/// Deterministic pure-function Plan Replay Engine.
///
/// Bar order convention for inputs:
/// - `entryWindowBar`: the single next closed bar after the analysis snapshot (Entry Window).
/// - `postEntryBars`: closed bars **after** the entry-window bar, chronological oldest-first.
///   At most `policy.holdingHorizonBars` are evaluated; extras are ignored.
/// - `lowerTimeframeBarsByParentOpenMs`: optional same-provider LTF bars keyed by parent bar
///   `tsOpen`, each value chronological oldest-first within that parent bar.
enum PlanReplayEngine {

    /// Evaluate one Reference Trading Plan under the declared Replay Policy Version.
    static func evaluate(
        plan: ReplayPlanInput,
        entryWindowBar: KlineBar,
        postEntryBars: [KlineBar],
        lowerTimeframeBarsByParentOpenMs: [Double: [KlineBar]] = [:],
        policy: ReplayPolicyVersion = .current
    ) -> PlanReplayOutcome {
        precondition(plan.isGeometricallyValid, "ReplayPlanInput must be geometrically valid")

        // 1) Entry Window: only the next closed bar may fill.
        guard let fill = attemptFill(plan: plan, bar: entryWindowBar) else {
            return unfilledOutcome(policy: policy)
        }

        let position = ReplayPosition(plan: plan, fill: fill, policyVersion: policy)
        let horizon = position.holdingHorizonBars

        // A fill can be followed by a stop/target in the Entry Window bar itself. Resolve
        // that path before advancing to later bars; otherwise the replay would erase real
        // same-bar ambiguity and could assign a false later outcome.
        if let entryBarOutcome = evaluateEntryWindowExit(
            position: position,
            bar: entryWindowBar,
            lowerTimeframeBars: lowerTimeframeBarsByParentOpenMs[entryWindowBar.tsOpen] ?? [],
            policy: policy
        ) {
            return entryBarOutcome
        }

        // 2) Replay Position continues independently after plan expiry (Entry Window closed).
        let barsToEvaluate = Array(postEntryBars.prefix(horizon))
        var extended: ExtendedTargetHit?
        var barsHeld = 0

        for bar in barsToEvaluate {
            barsHeld += 1
            let touch = classifyTouches(plan: plan, bar: bar)

            // Extended Target Hit may be recorded when TP2 is reached before a stop-determined exit.
            if extended == nil, touch.tp2, !touch.stop {
                extended = ExtendedTargetHit(
                    tp2Price: plan.tp2 ?? bar.high,
                    barOpenTimeUTCMs: bar.tsOpen,
                    barsHeld: barsHeld
                )
            } else if extended == nil, touch.tp2, touch.stop, touch.tp1 {
                // All three: only record TP2 if path resolves to TP1 (handled below after resolve).
            }

            if touch.stop && touch.tp1 {
                // Same-bar stop + TP1 → prefer LTF path resolution (ADR-0014).
                let ltf = lowerTimeframeBarsByParentOpenMs[bar.tsOpen] ?? []
                switch resolvePathAmbiguity(plan: plan, parentBar: bar, lowerTimeframeBars: ltf) {
                case .stop(let price, let atOpen):
                    // Stop wins — no Extended Target Hit claim on ambiguous primary path.
                    return terminalExitOutcome(
                        position: position,
                        exit: ReplayExit(
                            exitPrice: price,
                            reason: .stop,
                            exitBarOpenTimeUTCMs: bar.tsOpen,
                            barsHeld: barsHeld,
                            exitedAtOpenGap: atOpen
                        ),
                        extended: nil,
                        policy: policy
                    )
                case .tp1(let price, let atOpen):
                    if extended == nil, touch.tp2 || tp2Reached(plan: plan, bar: bar) {
                        extended = ExtendedTargetHit(
                            tp2Price: plan.tp2 ?? price,
                            barOpenTimeUTCMs: bar.tsOpen,
                            barsHeld: barsHeld
                        )
                    }
                    return terminalExitOutcome(
                        position: position,
                        exit: ReplayExit(
                            exitPrice: price,
                            reason: .tp1,
                            exitBarOpenTimeUTCMs: bar.tsOpen,
                            barsHeld: barsHeld,
                            exitedAtOpenGap: atOpen
                        ),
                        extended: extended,
                        policy: policy
                    )
                case .ambiguous:
                    return pathAmbiguityOutcome(
                        position: position,
                        barsHeld: barsHeld,
                        barOpenTimeUTCMs: bar.tsOpen,
                        policy: policy
                    )
                }
            }

            if touch.stop {
                let (price, atOpen) = stopExitPrice(plan: plan, bar: bar)
                return terminalExitOutcome(
                    position: position,
                    exit: ReplayExit(
                        exitPrice: price,
                        reason: .stop,
                        exitBarOpenTimeUTCMs: bar.tsOpen,
                        barsHeld: barsHeld,
                        exitedAtOpenGap: atOpen
                    ),
                    extended: nil,
                    policy: policy
                )
            }

            if touch.tp1 {
                if extended == nil, touch.tp2 || tp2Reached(plan: plan, bar: bar) {
                    extended = ExtendedTargetHit(
                        tp2Price: plan.tp2 ?? plan.tp1,
                        barOpenTimeUTCMs: bar.tsOpen,
                        barsHeld: barsHeld
                    )
                }
                let (price, atOpen) = tp1ExitPrice(plan: plan, bar: bar)
                return terminalExitOutcome(
                    position: position,
                    exit: ReplayExit(
                        exitPrice: price,
                        reason: .tp1,
                        exitBarOpenTimeUTCMs: bar.tsOpen,
                        barsHeld: barsHeld,
                        exitedAtOpenGap: atOpen
                    ),
                    extended: extended,
                    policy: policy
                )
            }
        }

        // 3) Horizon / incomplete
        if barsHeld >= horizon {
            return timedOutOutcome(position: position, policy: policy)
        }
        return incompleteOutcome(position: position, policy: policy)
    }

    /// Evaluate stop/TP1 touches on the same bar that filled the plan.
    ///
    /// A gap fill is present from the bar open, so ordinary exit ordering applies. For an
    /// intrabar fill, same-provider lower-timeframe bars are preferred. Without them, only
    /// geometrically certain paths are labelled: limit-entry then stop, or breakout-entry
    /// then TP1. Every other ordering remains Path Ambiguity rather than being invented.
    private static func evaluateEntryWindowExit(
        position: ReplayPosition,
        bar: KlineBar,
        lowerTimeframeBars: [KlineBar],
        policy: ReplayPolicyVersion
    ) -> PlanReplayOutcome? {
        let plan = position.plan
        let touch = classifyTouches(plan: plan, bar: bar)
        guard touch.stop || touch.tp1 else { return nil }

        let resolution: PathResolution
        if position.fill.filledAtOpenGap {
            if touch.stop && touch.tp1 {
                resolution = resolvePathAmbiguity(
                    plan: plan,
                    parentBar: bar,
                    lowerTimeframeBars: lowerTimeframeBars
                )
            } else if touch.stop {
                let (price, gap) = stopExitPrice(plan: plan, bar: bar)
                resolution = .stop(price: price, atOpenGap: gap)
            } else {
                let (price, gap) = tp1ExitPrice(plan: plan, bar: bar)
                resolution = .tp1(price: price, atOpenGap: gap)
            }
        } else if !lowerTimeframeBars.isEmpty {
            resolution = resolveEntryWindowPath(plan: plan, lowerTimeframeBars: lowerTimeframeBars)
        } else if touch.stop && touch.tp1 {
            resolution = .ambiguous
        } else {
            switch (plan.orderType, plan.direction, touch.stop, touch.tp1) {
            case (.limit, _, true, false):
                // A non-gap limit fill is crossed before the more adverse stop.
                let (price, gap) = stopExitPrice(plan: plan, bar: bar)
                resolution = .stop(price: price, atOpenGap: gap)
            case (.breakout, _, false, true):
                // A non-gap breakout trigger is crossed before the farther TP1.
                let (price, gap) = tp1ExitPrice(plan: plan, bar: bar)
                resolution = .tp1(price: price, atOpenGap: gap)
            default:
                // TP1 may precede a limit fill, or stop may precede a breakout fill.
                resolution = .ambiguous
            }
        }

        switch resolution {
        case .stop(let price, let atOpen):
            return terminalExitOutcome(
                position: position,
                exit: ReplayExit(
                    exitPrice: price,
                    reason: .stop,
                    exitBarOpenTimeUTCMs: bar.tsOpen,
                    barsHeld: 0,
                    exitedAtOpenGap: atOpen
                ),
                extended: nil,
                policy: policy
            )
        case .tp1(let price, let atOpen):
            let extended: ExtendedTargetHit? = touch.tp2
                ? ExtendedTargetHit(
                    tp2Price: plan.tp2 ?? price,
                    barOpenTimeUTCMs: bar.tsOpen,
                    barsHeld: 0
                )
                : nil
            return terminalExitOutcome(
                position: position,
                exit: ReplayExit(
                    exitPrice: price,
                    reason: .tp1,
                    exitBarOpenTimeUTCMs: bar.tsOpen,
                    barsHeld: 0,
                    exitedAtOpenGap: atOpen
                ),
                extended: extended,
                policy: policy
            )
        case .ambiguous:
            return pathAmbiguityOutcome(
                position: position,
                barsHeld: 0,
                barOpenTimeUTCMs: bar.tsOpen,
                policy: policy
            )
        }
    }

    /// Convenience: entry window is `subsequentClosedBars[0]`; remaining are post-entry.
    /// `subsequentClosedBars` must be chronological oldest-first after the snapshot K1 bar.
    static func evaluate(
        plan: ReplayPlanInput,
        subsequentClosedBars: [KlineBar],
        lowerTimeframeBarsByParentOpenMs: [Double: [KlineBar]] = [:],
        policy: ReplayPolicyVersion = .current
    ) -> PlanReplayOutcome {
        guard let entryBar = subsequentClosedBars.first else {
            return unfilledOutcome(policy: policy)
        }
        let post = Array(subsequentClosedBars.dropFirst())
        return evaluate(
            plan: plan,
            entryWindowBar: entryBar,
            postEntryBars: post,
            lowerTimeframeBarsByParentOpenMs: lowerTimeframeBarsByParentOpenMs,
            policy: policy
        )
    }

    // MARK: - Entry fills (ADR-0021)

    /// Attempt fill on the single Entry Window bar. Nil → Unfilled Expiry.
    static func attemptFill(plan: ReplayPlanInput, bar: KlineBar) -> ReplayFill? {
        switch (plan.orderType, plan.direction) {
        case (.limit, .long):
            // Limit long: low must reach/through entry.
            guard bar.low <= plan.plannedEntry else { return nil }
            // Favorable gap: open below limit → fill at open.
            if bar.open < plan.plannedEntry {
                return fill(plan: plan, price: bar.open, bar: bar, gap: true)
            }
            return fill(plan: plan, price: plan.plannedEntry, bar: bar, gap: false)

        case (.limit, .short):
            guard bar.high >= plan.plannedEntry else { return nil }
            // Favorable gap: open above limit → fill at open.
            if bar.open > plan.plannedEntry {
                return fill(plan: plan, price: bar.open, bar: bar, gap: true)
            }
            return fill(plan: plan, price: plan.plannedEntry, bar: bar, gap: false)

        case (.breakout, .long):
            // Breakout long: high must reach/through entry.
            guard bar.high >= plan.plannedEntry else { return nil }
            // Adverse gap: open above trigger → fill at open.
            if bar.open > plan.plannedEntry {
                return fill(plan: plan, price: bar.open, bar: bar, gap: true)
            }
            return fill(plan: plan, price: plan.plannedEntry, bar: bar, gap: false)

        case (.breakout, .short):
            guard bar.low <= plan.plannedEntry else { return nil }
            // Adverse gap: open below trigger → fill at open.
            if bar.open < plan.plannedEntry {
                return fill(plan: plan, price: bar.open, bar: bar, gap: true)
            }
            return fill(plan: plan, price: plan.plannedEntry, bar: bar, gap: false)
        }
    }

    private static func fill(plan: ReplayPlanInput, price: Double, bar: KlineBar, gap: Bool) -> ReplayFill {
        ReplayFill(
            fillPrice: price,
            plannedEntry: plan.plannedEntry,
            entryBarOpenTimeUTCMs: bar.tsOpen,
            filledAtOpenGap: gap
        )
    }

    // MARK: - Exit prices (ADR-0022)

    private struct LevelTouches: Equatable {
        var stop: Bool
        var tp1: Bool
        var tp2: Bool
    }

    private static func classifyTouches(plan: ReplayPlanInput, bar: KlineBar) -> LevelTouches {
        switch plan.direction {
        case .long:
            return LevelTouches(
                stop: bar.open <= plan.stop || bar.low <= plan.stop,
                tp1: bar.open >= plan.tp1 || bar.high >= plan.tp1,
                tp2: plan.tp2.map { bar.open >= $0 || bar.high >= $0 } ?? false
            )
        case .short:
            return LevelTouches(
                stop: bar.open >= plan.stop || bar.high >= plan.stop,
                tp1: bar.open <= plan.tp1 || bar.low <= plan.tp1,
                tp2: plan.tp2.map { bar.open <= $0 || bar.low <= $0 } ?? false
            )
        }
    }

    private static func tp2Reached(plan: ReplayPlanInput, bar: KlineBar) -> Bool {
        guard let tp2 = plan.tp2 else { return false }
        switch plan.direction {
        case .long: return bar.open >= tp2 || bar.high >= tp2
        case .short: return bar.open <= tp2 || bar.low <= tp2
        }
    }

    /// Stop exit: gap through stop → open (may lose more than 1R); else stop price.
    static func stopExitPrice(plan: ReplayPlanInput, bar: KlineBar) -> (price: Double, atOpenGap: Bool) {
        switch plan.direction {
        case .long:
            if bar.open <= plan.stop { return (bar.open, true) }
            return (plan.stop, false)
        case .short:
            if bar.open >= plan.stop { return (bar.open, true) }
            return (plan.stop, false)
        }
    }

    /// TP1 exit: gap through TP1 → open (may gain more than planned TP1 R); else TP1 price.
    static func tp1ExitPrice(plan: ReplayPlanInput, bar: KlineBar) -> (price: Double, atOpenGap: Bool) {
        switch plan.direction {
        case .long:
            if bar.open >= plan.tp1 { return (bar.open, true) }
            return (plan.tp1, false)
        case .short:
            if bar.open <= plan.tp1 { return (bar.open, true) }
            return (plan.tp1, false)
        }
    }

    // MARK: - Path Ambiguity (ADR-0014)

    private enum PathResolution: Equatable {
        case stop(price: Double, atOpenGap: Bool)
        case tp1(price: Double, atOpenGap: Bool)
        case ambiguous
    }

    /// Resolve same-bar stop+TP1 using lower-timeframe bars from the same provider when available.
    private static func resolvePathAmbiguity(
        plan: ReplayPlanInput,
        parentBar: KlineBar,
        lowerTimeframeBars: [KlineBar]
    ) -> PathResolution {
        _ = parentBar // parent identity is the dictionary key supplied by the caller
        if lowerTimeframeBars.isEmpty {
            return .ambiguous
        }

        // Walk LTF bars chronologically; first decisive single-sided touch wins.
        // If an LTF bar itself touches both, that LTF bar is ambiguous → overall unresolved
        // (engine does not invent order; one LTF level only per ADR-0014).
        for ltf in lowerTimeframeBars {
            let t = classifyTouches(plan: plan, bar: ltf)
            if t.stop && t.tp1 {
                return .ambiguous
            }
            if t.stop {
                let (p, g) = stopExitPrice(plan: plan, bar: ltf)
                return .stop(price: p, atOpenGap: g)
            }
            if t.tp1 {
                let (p, g) = tp1ExitPrice(plan: plan, bar: ltf)
                return .tp1(price: p, atOpenGap: g)
            }
        }

        // LTF present but never touches either level while parent did → cannot explain order.
        return .ambiguous
    }

    /// Resolve an Entry Window bar using chronological lower-timeframe evidence. Exit
    /// touches before the first fill are ignored. If fill and exit occur inside one LTF bar
    /// without a provable order, the result remains ambiguous.
    private static func resolveEntryWindowPath(
        plan: ReplayPlanInput,
        lowerTimeframeBars: [KlineBar]
    ) -> PathResolution {
        var filled = false
        for ltf in lowerTimeframeBars.sorted(by: { $0.tsOpen < $1.tsOpen }) {
            if !filled {
                guard let ltfFill = attemptFill(plan: plan, bar: ltf) else { continue }
                filled = true
                let touches = classifyTouches(plan: plan, bar: ltf)
                guard touches.stop || touches.tp1 else { continue }

                if ltfFill.filledAtOpenGap {
                    if touches.stop && touches.tp1 { return .ambiguous }
                    if touches.stop {
                        let (price, gap) = stopExitPrice(plan: plan, bar: ltf)
                        return .stop(price: price, atOpenGap: gap)
                    }
                    let (price, gap) = tp1ExitPrice(plan: plan, bar: ltf)
                    return .tp1(price: price, atOpenGap: gap)
                }

                // Within one LTF bar, retain only paths implied by level geometry.
                if touches.stop && touches.tp1 { return .ambiguous }
                if touches.stop, plan.orderType == .limit {
                    let (price, gap) = stopExitPrice(plan: plan, bar: ltf)
                    return .stop(price: price, atOpenGap: gap)
                }
                if touches.tp1, plan.orderType == .breakout {
                    let (price, gap) = tp1ExitPrice(plan: plan, bar: ltf)
                    return .tp1(price: price, atOpenGap: gap)
                }
                return .ambiguous
            }

            let touches = classifyTouches(plan: plan, bar: ltf)
            if touches.stop && touches.tp1 { return .ambiguous }
            if touches.stop {
                let (price, gap) = stopExitPrice(plan: plan, bar: ltf)
                return .stop(price: price, atOpenGap: gap)
            }
            if touches.tp1 {
                let (price, gap) = tp1ExitPrice(plan: plan, bar: ltf)
                return .tp1(price: price, atOpenGap: gap)
            }
        }
        return .ambiguous
    }

    // MARK: - R multiple

    /// Primary Replay P&L in R: uses planned entry for 1R, fill→exit for magnitude.
    static func rMultiple(plan: ReplayPlanInput, fillPrice: Double, exitPrice: Double) -> Double {
        let r = plan.oneR
        guard r > 0 else { return 0 }
        switch plan.direction {
        case .long:
            return (exitPrice - fillPrice) / r
        case .short:
            return (fillPrice - exitPrice) / r
        }
    }

    // MARK: - Outcome builders

    private static func baseFlags(policy: ReplayPolicyVersion) -> (
        isHypothetical: Bool, isGross: Bool, createsActualTrade: Bool, recordsAccountPnL: Bool, policy: ReplayPolicyVersion
    ) {
        (true, true, false, false, policy)
    }

    private static func unfilledOutcome(policy: ReplayPolicyVersion) -> PlanReplayOutcome {
        let f = baseFlags(policy: policy)
        return PlanReplayOutcome(
            isHypothetical: f.isHypothetical,
            isGross: f.isGross,
            createsActualTrade: f.createsActualTrade,
            recordsAccountPnL: f.recordsAccountPnL,
            policyVersion: f.policy,
            label: .unfilled,
            primaryPnL: .nonTerminal(state: .unfilled),
            fill: nil,
            position: nil,
            exit: nil,
            extendedTargetHit: nil,
            hasPathAmbiguity: false,
            coverageSample: ReplayCoverageSample(
                isEligible: false,
                isPathResolved: false,
                isPathAmbiguous: false,
                isUnfilled: true,
                isTimedOut: false
            )
        )
    }

    private static func terminalExitOutcome(
        position: ReplayPosition,
        exit: ReplayExit,
        extended: ExtendedTargetHit?,
        policy: ReplayPolicyVersion
    ) -> PlanReplayOutcome {
        let f = baseFlags(policy: policy)
        let r = rMultiple(
            plan: position.plan,
            fillPrice: position.fill.fillPrice,
            exitPrice: exit.exitPrice
        )
        let label: PlanReplayLabel
        let state: PrimaryReplayState
        switch exit.reason {
        case .tp1:
            label = .win
            state = .profit
        case .stop:
            label = .loss
            state = .loss
        }
        return PlanReplayOutcome(
            isHypothetical: f.isHypothetical,
            isGross: f.isGross,
            createsActualTrade: f.createsActualTrade,
            recordsAccountPnL: f.recordsAccountPnL,
            policyVersion: f.policy,
            label: label,
            primaryPnL: .terminal(rMultiple: r, state: state),
            fill: position.fill,
            position: position,
            exit: exit,
            extendedTargetHit: extended,
            hasPathAmbiguity: false,
            coverageSample: ReplayCoverageSample(
                isEligible: true,
                isPathResolved: true,
                isPathAmbiguous: false,
                isUnfilled: false,
                isTimedOut: false
            )
        )
    }

    private static func pathAmbiguityOutcome(
        position: ReplayPosition,
        barsHeld: Int,
        barOpenTimeUTCMs: Double,
        policy: ReplayPolicyVersion
    ) -> PlanReplayOutcome {
        let f = baseFlags(policy: policy)
        _ = barsHeld
        return PlanReplayOutcome(
            isHypothetical: f.isHypothetical,
            isGross: f.isGross,
            createsActualTrade: f.createsActualTrade,
            recordsAccountPnL: f.recordsAccountPnL,
            policyVersion: f.policy,
            label: .pathAmbiguity,
            primaryPnL: .nonTerminal(state: .uncertain),
            fill: position.fill,
            position: position,
            exit: nil,
            extendedTargetHit: nil,
            hasPathAmbiguity: true,
            ambiguityBarOpenTimeUTCMs: barOpenTimeUTCMs,
            coverageSample: ReplayCoverageSample(
                isEligible: true,
                isPathResolved: false,
                isPathAmbiguous: true,
                isUnfilled: false,
                isTimedOut: false
            )
        )
    }

    private static func timedOutOutcome(
        position: ReplayPosition,
        policy: ReplayPolicyVersion
    ) -> PlanReplayOutcome {
        let f = baseFlags(policy: policy)
        return PlanReplayOutcome(
            isHypothetical: f.isHypothetical,
            isGross: f.isGross,
            createsActualTrade: f.createsActualTrade,
            recordsAccountPnL: f.recordsAccountPnL,
            policyVersion: f.policy,
            label: .timedOut,
            primaryPnL: .nonTerminal(state: .timedOut),
            fill: position.fill,
            position: position,
            exit: nil,
            extendedTargetHit: nil,
            hasPathAmbiguity: false,
            coverageSample: ReplayCoverageSample(
                isEligible: true,
                isPathResolved: true, // order is determined: neither side hit within horizon
                isPathAmbiguous: false,
                isUnfilled: false,
                isTimedOut: true
            )
        )
    }

    private static func incompleteOutcome(
        position: ReplayPosition,
        policy: ReplayPolicyVersion
    ) -> PlanReplayOutcome {
        let f = baseFlags(policy: policy)
        return PlanReplayOutcome(
            isHypothetical: f.isHypothetical,
            isGross: f.isGross,
            createsActualTrade: f.createsActualTrade,
            recordsAccountPnL: f.recordsAccountPnL,
            policyVersion: f.policy,
            label: .incomplete,
            primaryPnL: .nonTerminal(state: .incomplete),
            fill: position.fill,
            position: position,
            exit: nil,
            extendedTargetHit: nil,
            hasPathAmbiguity: false,
            coverageSample: ReplayCoverageSample(
                isEligible: false,
                isPathResolved: false,
                isPathAmbiguous: false,
                isUnfilled: false,
                isTimedOut: false
            )
        )
    }
}

// MARK: - Presentation helpers (thin; no UI coupling)

enum PlanReplayPresentation {
    /// Human-readable R line, e.g. "+1.50R" / "−1.00R" / "—".
    static func formatRMultiple(_ value: Double?) -> String {
        guard let value else { return "—" }
        let sign = value > 0 ? "+" : ""
        return String(format: "%@%.2fR", sign, value)
    }

    /// Combined status text for summary strips.
    static func statusLine(for outcome: PlanReplayOutcome) -> String {
        let r = formatRMultiple(outcome.primaryPnL.rMultiple)
        var parts = [
            outcome.displayStateLabel,
            r,
            outcome.policyVersion.displayLabel,
        ]
        if outcome.extendedTargetHit != nil {
            parts.append("TP2 延伸目标命中")
        }
        parts.append(outcome.hypotheticalDisclaimer)
        return parts.joined(separator: " · ")
    }

    static func asJSON(_ outcome: PlanReplayOutcome) -> JSONValue {
        var obj: [String: JSONValue] = [
            "kind": .string("plan_replay_outcome"),
            "is_hypothetical": .bool(outcome.isHypothetical),
            "is_gross": .bool(outcome.isGross),
            "creates_actual_trade": .bool(outcome.createsActualTrade),
            "records_account_pnl": .bool(outcome.recordsAccountPnL),
            "replay_policy_version": .string(outcome.policyVersion.rawValue),
            "holding_horizon_bars": .number(Double(outcome.policyVersion.holdingHorizonBars)),
            "label": .string(outcome.label.rawValue),
            "label_zh": .string(outcome.label.displayLabelZH),
            "primary_state": .string(outcome.primaryPnL.state.rawValue),
            "primary_r_multiple": outcome.primaryPnL.rMultiple.map { .number($0) } ?? .null,
            "has_path_ambiguity": .bool(outcome.hasPathAmbiguity),
            "disclaimer": .string(outcome.hypotheticalDisclaimer),
        ]
        // ADR-0057 / 0058: omit when unknown — never serialize invented 0.
        if let delay = outcome.captureDelaySeconds {
            obj["capture_delay_seconds"] = .number(delay)
        }
        if let fill = outcome.fill {
            obj["fill"] = .object([
                "fill_price": .number(fill.fillPrice),
                "planned_entry": .number(fill.plannedEntry),
                "entry_bar_open_ms": .number(fill.entryBarOpenTimeUTCMs),
                "filled_at_open_gap": .bool(fill.filledAtOpenGap),
            ])
        } else {
            obj["fill"] = .null
        }
        if let exit = outcome.exit {
            obj["exit"] = .object([
                "exit_price": .number(exit.exitPrice),
                "reason": .string(exit.reason.rawValue),
                "exit_bar_open_ms": .number(exit.exitBarOpenTimeUTCMs),
                "bars_held": .number(Double(exit.barsHeld)),
                "exited_at_open_gap": .bool(exit.exitedAtOpenGap),
            ])
        } else {
            obj["exit"] = .null
        }
        if let ext = outcome.extendedTargetHit {
            obj["extended_target_hit"] = .object([
                "tp2_price": .number(ext.tp2Price),
                "bar_open_ms": .number(ext.barOpenTimeUTCMs),
                "bars_held": .number(Double(ext.barsHeld)),
            ])
        } else {
            obj["extended_target_hit"] = .null
        }
        obj["coverage"] = .object([
            "eligible": .bool(outcome.coverageSample.isEligible),
            "path_resolved": .bool(outcome.coverageSample.isPathResolved),
            "path_ambiguous": .bool(outcome.coverageSample.isPathAmbiguous),
            "unfilled": .bool(outcome.coverageSample.isUnfilled),
            "timed_out": .bool(outcome.coverageSample.isTimedOut),
        ])
        return .object(obj)
    }
}
