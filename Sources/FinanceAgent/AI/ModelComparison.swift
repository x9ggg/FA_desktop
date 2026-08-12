import Foundation

// MARK: - Comparison DTOs (thin; consume already-produced run outputs)

/// Side-by-side view of one completed Analysis Run for Model Comparison.
/// Built only from existing stage outputs / plan fields — no new scoring model.
struct ModelComparisonRunView: Sendable, Equatable, Identifiable {
    var id: String { runID.value }

    let runID: AnalysisRunID
    let strategyVersion: StrategyVersion
    let snapshotIdentity: AnalysisSnapshotIdentity
    let terminalStatus: AnalysisRunTerminalStatus

    // Reference Trading Plan fields (display only; never merged)
    let orderType: String
    let orderDirection: String?
    let entryPrice: Double?
    let stopLossPrice: Double?
    let takeProfit1: Double?
    let takeProfit2: Double?
    let noPlan: Bool
    let reasoningSummary: String

    // Stage-one highlights for agreement/difference inspection
    let cyclePosition: String?
    let direction: String?
    let gateResult: String?

    /// Canonical `ForecastConflict` produced by Stage2Normalizer (if any).
    let forecastConflict: ForecastConflict?
}

// MARK: - Comparison result (no consensus plan)

/// Named field agreement / difference between independent runs.
struct ModelComparisonFieldDelta: Sendable, Equatable, Identifiable {
    var id: String { field }
    let field: String
    /// Per-run values in the same order as `ModelComparisonResult.runs`.
    let values: [String]
    let isAgreement: Bool
}

/// One run's already-produced Forecast Conflict, for side-by-side display.
struct ModelComparisonForecastConflict: Sendable, Equatable, Identifiable {
    var id: String { runID.value }
    let runID: AnalysisRunID
    let conflict: ForecastConflict
}

/// Side-by-side Model Comparison of independent Analysis Runs (ADR-0035).
/// Exposes agreements, differences, Forecast Conflicts, and Reference Trading Plans.
/// Never votes, merges, or synthesizes a consensus plan.
struct ModelComparisonResult: Sendable, Equatable {
    let runs: [ModelComparisonRunView]
    let agreements: [ModelComparisonFieldDelta]
    let differences: [ModelComparisonFieldDelta]
    /// Forecast conflicts already present on individual runs (display only).
    let forecastConflicts: [ModelComparisonForecastConflict]
    /// Explicit plans side by side — one entry per run, never combined.
    let referencePlans: [ModelComparisonRunView]
    /// Always false: product never creates a consensus plan.
    let synthesizesConsensusPlan: Bool
    /// Human-readable disclaimer for UI.
    let disclaimer: String

    /// Rejected: no merged plan field exists on this type.
    /// Callers must never invent one from agreements.
    var hasConsensusPlan: Bool { false }
}

enum ModelComparisonError: Error, Equatable, LocalizedError {
    case needAtLeastTwoRuns
    case runNotTerminal
    case snapshotsDiffer
    case consensusPlanForbidden

    var errorDescription: String? {
        switch self {
        case .needAtLeastTwoRuns:
            return "Model Comparison 需要至少两个独立的 Analysis Run。"
        case .runNotTerminal:
            return "只能对比已结束的 Analysis Run。"
        case .snapshotsDiffer:
            return "Model Comparison 只能并排比较同一 Analysis Snapshot 的独立运行。"
        case .consensusPlanForbidden:
            return "禁止投票或合并方案为共识计划；仅并排展示。"
        }
    }
}

// MARK: - Builder

enum ModelComparisonService {

    /// Build a comparison view from independent completed runs.
    /// Refuses to produce any consensus / merged plan.
    static func compare(runs: [ModelComparisonRunView]) throws -> ModelComparisonResult {
        guard runs.count >= 2 else { throw ModelComparisonError.needAtLeastTwoRuns }
        for r in runs {
            guard r.terminalStatus == .succeeded || r.terminalStatus == .failed
                    || r.terminalStatus == .cancelled else {
                throw ModelComparisonError.runNotTerminal
            }
        }
        guard let first = runs.first,
              runs.dropFirst().allSatisfy({ first.snapshotIdentity.matches($0.snapshotIdentity) })
        else {
            throw ModelComparisonError.snapshotsDiffer
        }

        let fields: [(String, (ModelComparisonRunView) -> String)] = [
            ("order_type", { $0.orderType }),
            ("order_direction", { $0.orderDirection ?? "—" }),
            ("entry", { $0.entryPrice.map(Self.num) ?? "—" }),
            ("stop", { $0.stopLossPrice.map(Self.num) ?? "—" }),
            ("tp1", { $0.takeProfit1.map(Self.num) ?? "—" }),
            ("tp2", { $0.takeProfit2.map(Self.num) ?? "—" }),
            ("no_plan", { $0.noPlan ? "yes" : "no" }),
            ("cycle_position", { $0.cyclePosition ?? "—" }),
            ("stage1_direction", { $0.direction ?? "—" }),
            ("gate_result", { $0.gateResult ?? "—" }),
            ("forecast_conflict", {
                $0.forecastConflict.map {
                    let forecast = $0.cycleForecastDirection ?? $0.nextBarForecastDirection ?? "?"
                    return "\($0.planDirection) vs \(forecast)"
                }
                    ?? "none"
            }),
            ("strategy_version", { $0.strategyVersion.identityKey }),
            ("model", { $0.strategyVersion.modelID }),
        ]

        var agreements: [ModelComparisonFieldDelta] = []
        var differences: [ModelComparisonFieldDelta] = []
        for (name, extract) in fields {
            let values = runs.map(extract)
            let allEqual = values.allSatisfy { $0 == values[0] }
            let delta = ModelComparisonFieldDelta(field: name, values: values, isAgreement: allEqual)
            if allEqual {
                agreements.append(delta)
            } else {
                differences.append(delta)
            }
        }

        let conflicts: [ModelComparisonForecastConflict] = runs.compactMap { r in
            guard let c = r.forecastConflict else { return nil }
            return ModelComparisonForecastConflict(runID: r.runID, conflict: c)
        }

        return ModelComparisonResult(
            runs: runs,
            agreements: agreements,
            differences: differences,
            forecastConflicts: conflicts,
            referencePlans: runs,
            synthesizesConsensusPlan: false,
            disclaimer:
                "Model Comparison 仅并排展示独立 Analysis Run 的共识、差异、Forecast Conflict 与 Reference Trading Plan；"
                + "不投票、不合并、不生成共识方案。采纳由主观交易者自行决定。"
        )
    }

    /// Explicit API rejection: product never synthesizes a consensus plan from comparison.
    static func synthesizeConsensusPlan(from _: ModelComparisonResult) throws -> Never {
        throw ModelComparisonError.consensusPlanForbidden
    }

    /// Build a comparison row from an archived run entry + optional stage JSON.
    static func runView(
        run: AnalysisRun,
        strategyVersion: StrategyVersion,
        stage1: JSONValue? = nil,
        stage2: JSONValue? = nil
    ) -> ModelComparisonRunView {
        let decision = stage2?["decision"] ?? .null
        let orderType = decision["order_type"].stringValue ?? "—"
        let noPlan = orderType == ReferenceOrderType.noOrder.rawValue
            || !ReferenceOrderType.planTypes.contains(orderType)
        return ModelComparisonRunView(
            runID: run.id,
            strategyVersion: strategyVersion,
            snapshotIdentity: AnalysisSnapshotIdentity(snapshot: run.snapshot),
            terminalStatus: run.terminalStatus ?? .failed,
            orderType: orderType,
            orderDirection: decision["order_direction"].stringValue,
            entryPrice: decision["entry_price"].doubleValue,
            stopLossPrice: decision["stop_loss_price"].doubleValue,
            takeProfit1: decision["take_profit_price"].doubleValue,
            takeProfit2: decision["take_profit_price_2"].doubleValue,
            noPlan: noPlan,
            reasoningSummary: String((decision["reasoning"].stringValue ?? "").prefix(200)),
            cyclePosition: stage1?["cycle_position"].stringValue,
            direction: stage1?["direction"].stringValue,
            gateResult: stage1?["gate_result"].stringValue,
            forecastConflict: stage2.flatMap { ForecastConflict.fromJSON($0["forecast_conflict"]) }
        )
    }

    private static func num(_ v: Double) -> String {
        String(format: "%.6g", v)
    }
}
