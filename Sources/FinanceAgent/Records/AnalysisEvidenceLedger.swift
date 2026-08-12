import Foundation

/// Durable, versioned evidence registered for every succeeded Analysis Run.
/// Forecast evaluations are created once and never replaced; replay remains observable
/// until it reaches a terminal deterministic outcome.
struct AnalysisEvidenceEntry: Codable, Equatable, Identifiable, Sendable {
    var id: String { runID.value }

    let runID: AnalysisRunID
    let seriesIdentityKey: String
    let snapshotK1OpenTimeUTCMs: Double
    let cohort: ForecastAccuracyCohort
    let timeframe: String
    let session: MarketSessionRules
    let sourceTracePath: String?
    let nextBarPredictionJSON: String?
    let cyclePredictionJSON: String?
    let replayPlan: ReplayPlanInput?
    let registeredAtUTC: Date
    /// Capture delay from the Eligible Analysis Snapshot (ADR-0057 / 0058). nil when unknown — never 0 as sentinel.
    let captureDelaySeconds: TimeInterval?

    var sourceInvalidated: Bool
    var nextBarEvaluation: NextBarForecastEvaluation?
    var cycleEvaluation: CycleForecastEvaluation?
    var replayOutcome: PlanReplayOutcome?
    var humanCycleCorrections: [HumanCycleCorrection]

    var sourceTraceIsAvailable: Bool {
        guard !sourceInvalidated, let sourceTracePath else { return false }
        return FileManager.default.fileExists(atPath: sourceTracePath)
    }

    var replayIsTerminal: Bool {
        guard let replayOutcome else { return false }
        return replayOutcome.label != .incomplete
    }
}

struct AnalysisEvidenceRefresh: Equatable, Sendable {
    var createdNextBarRunIDs: [AnalysisRunID] = []
    var createdCycleRunIDs: [AnalysisRunID] = []
    var updatedReplayRunIDs: [AnalysisRunID] = []

    var changed: Bool {
        !createdNextBarRunIDs.isEmpty
            || !createdCycleRunIDs.isEmpty
            || !updatedReplayRunIDs.isEmpty
    }
}

/// App-owned evidence ledger. It survives restart so pending +1/+20 evaluations can finish
/// when the relevant closed bars later arrive.
struct AnalysisEvidenceLedger: Codable, Equatable, Sendable {
    static let schemaVersion = "analysis-evidence-v2"

    var schemaVersion = Self.schemaVersion
    private(set) var entries: [AnalysisEvidenceEntry] = []

    mutating func register(
        runID: AnalysisRunID,
        snapshot: AnalysisSnapshot,
        strategyVersion: StrategyVersion,
        stage2: JSONValue,
        replayPlan: ReplayPlanInput?,
        sourceTraceURL: URL?,
        now: Date = Date()
    ) {
        guard !entries.contains(where: { $0.runID == runID }) else { return }
        let cohort = ForecastAccuracyCohort(
            strategyVersion: strategyVersion.identityKey,
            marketDataProviderID: snapshot.provenance.providerID,
            priceAdjustmentPolicy: snapshot.series.priceAdjustmentPolicy.rawValue,
            timeframe: snapshot.series.timeframe,
            assetClass: nil
        )
        // `unpredictable` is a deliberate terminal forecast state, not an observation
        // waiting for market data. Excluding it here prevents permanent recovery polling.
        let nextJSON = Self.scoreablePredictionJSON(stage2["next_bar_prediction"])
        let cycleJSON = Self.scoreablePredictionJSON(stage2["next_cycle_prediction"])
        entries.append(AnalysisEvidenceEntry(
            runID: runID,
            seriesIdentityKey: snapshot.series.identityKey,
            snapshotK1OpenTimeUTCMs: snapshot.k1OpenTimeUTCMs,
            cohort: cohort,
            timeframe: snapshot.series.timeframe,
            session: snapshot.series.session,
            sourceTracePath: sourceTraceURL?.path,
            nextBarPredictionJSON: nextJSON,
            cyclePredictionJSON: cycleJSON,
            replayPlan: replayPlan,
            registeredAtUTC: now,
            captureDelaySeconds: snapshot.provenance.captureDelaySeconds,
            sourceInvalidated: false,
            nextBarEvaluation: nil,
            cycleEvaluation: nil,
            replayOutcome: nil,
            humanCycleCorrections: []
        ))
    }

    /// Evaluate registered evidence against a single confirmed Market Series.
    /// Bars are provider-isolated by the caller and must include the source K1 so an old,
    /// truncated window can never masquerade as the plan's Entry Window.
    mutating func refresh(
        closedBarsNewestFirst: [KlineBar],
        seriesIdentityKey: String,
        lowerTimeframeBarsByParentOpenMs: [Double: [KlineBar]] = [:],
        now: Date = Date()
    ) -> AnalysisEvidenceRefresh {
        let closed = closedBarsNewestFirst.filter(\.closed)
        var result = AnalysisEvidenceRefresh()

        for index in entries.indices where entries[index].seriesIdentityKey == seriesIdentityKey {
            let k1 = entries[index].snapshotK1OpenTimeUTCMs
            guard closed.contains(where: { abs($0.tsOpen - k1) < 0.5 }) else { continue }
            // Immutable observations may only use the calendar-contiguous prefix after K1.
            // A missing expected bar keeps later evidence pending instead of re-labeling it
            // as next-bar or +20.
            let observationBars = Self.contiguousObservationBars(
                closedBars: closed,
                snapshotK1OpenTimeUTCMs: k1,
                timeframe: entries[index].timeframe,
                sessionKey: entries[index].session.sessionKey
            )

            let source = ForecastEvaluationSource(
                analysisRunID: entries[index].runID.value,
                isDeleted: !entries[index].sourceTraceIsAvailable,
                isInvalidated: entries[index].sourceInvalidated
            )

            if entries[index].nextBarEvaluation == nil,
               let raw = entries[index].nextBarPredictionJSON,
               let prediction = try? JSONValue.parse(raw),
               let evaluation = ForecastEvaluationService.evaluateNextBarIfReady(
                    prediction: prediction,
                    closedBarsNewestFirst: observationBars,
                    snapshotK1OpenTimeUTCMs: k1,
                    cohort: entries[index].cohort,
                    source: source,
                    evaluatedAtUTC: now
               ) {
                entries[index].nextBarEvaluation = evaluation
                result.createdNextBarRunIDs.append(entries[index].runID)
            }

            if entries[index].cycleEvaluation == nil,
               let raw = entries[index].cyclePredictionJSON,
               let prediction = try? JSONValue.parse(raw),
               let evaluation = ForecastEvaluationService.evaluateCycleIfReady(
                    prediction: prediction,
                    closedBarsNewestFirst: observationBars,
                    snapshotK1OpenTimeUTCMs: k1,
                    cohort: entries[index].cohort,
                    source: source,
                    evaluatedAtUTC: now
               ) {
                entries[index].cycleEvaluation = evaluation
                result.createdCycleRunIDs.append(entries[index].runID)
            }

            let unresolvedBar = entries[index].replayOutcome?.ambiguityBarOpenTimeUTCMs
            let hasNewLowerTimeframeEvidence = unresolvedBar.flatMap {
                lowerTimeframeBarsByParentOpenMs[$0]
            }?.isEmpty == false
            if (!entries[index].replayIsTerminal || hasNewLowerTimeframeEvidence),
               let plan = entries[index].replayPlan {
                let subsequent = observationBars
                    .filter { $0.tsOpen > k1 }
                    .sorted { $0.tsOpen < $1.tsOpen }
                if !subsequent.isEmpty {
                    let raw = PlanReplayEngine.evaluate(
                        plan: plan,
                        subsequentClosedBars: subsequent,
                        lowerTimeframeBarsByParentOpenMs: lowerTimeframeBarsByParentOpenMs,
                        policy: .current
                    )
                    // ADR-0057: inherit snapshot capture delay so Calibration can stratify by delay.
                    let outcome = raw.withCaptureDelay(entries[index].captureDelaySeconds)
                    if entries[index].replayOutcome != outcome {
                        entries[index].replayOutcome = outcome
                        result.updatedReplayRunIDs.append(entries[index].runID)
                    }
                }
            }
        }
        return result
    }

    private static func scoreablePredictionJSON(_ prediction: JSONValue) -> String? {
        guard prediction.objectValue != nil,
              prediction["unpredictable"].boolValue != true,
              prediction["probabilities"].objectValue != nil else { return nil }
        return prediction.serialized()
    }

    /// K1 plus the longest exact calendar-contiguous prefix after it, newest-first.
    private static func contiguousObservationBars(
        closedBars: [KlineBar],
        snapshotK1OpenTimeUTCMs k1: Double,
        timeframe: String,
        sessionKey: String,
        calendar: any TradingCalendarProviding = CompositeTradingCalendar()
    ) -> [KlineBar] {
        guard calendar.isCalendarKnown(sessionKey: sessionKey) else { return [] }
        let ordered = closedBars.sorted { $0.tsOpen < $1.tsOpen }
        guard let sourceIndex = ordered.firstIndex(where: { abs($0.tsOpen - k1) < 0.5 }) else {
            return []
        }
        var contiguous = [ordered[sourceIndex]]
        var previousOpen = ordered[sourceIndex].tsOpen
        for candidate in ordered.dropFirst(sourceIndex + 1) {
            guard let expected = calendar.expectedNextOpenMs(
                afterOpenMs: previousOpen,
                timeframe: timeframe,
                sessionKey: sessionKey
            ) else { break }
            if abs(candidate.tsOpen - expected) <= 1 {
                contiguous.append(candidate)
                previousOpen = candidate.tsOpen
            } else {
                // Any earlier or later unexpected bar makes the chain unverifiable.
                // Never skip an observed bar merely because a calendar rule was too broad.
                break
            }
        }
        return Array(contiguous.reversed())
    }

    /// Parent bars that are currently Path Ambiguity and can be refined with
    /// same-provider lower-timeframe evidence.
    func ambiguousReplayBars(seriesIdentityKey: String) -> [Double] {
        entries.compactMap { entry in
            guard entry.seriesIdentityKey == seriesIdentityKey,
                  entry.replayOutcome?.label == .pathAmbiguity else { return nil }
            return entry.replayOutcome?.ambiguityBarOpenTimeUTCMs
        }
    }

    /// Oldest source K1 still needed to finish at least one forecast/replay observation.
    /// The workbench uses this to request a larger same-binding history window after a
    /// long restart instead of leaving evidence permanently pending when the live window
    /// has already truncated the source bar.
    func oldestPendingSnapshotK1(seriesIdentityKey: String) -> Double? {
        entries.compactMap { entry -> Double? in
            guard entry.seriesIdentityKey == seriesIdentityKey else { return nil }
            let nextPending = entry.nextBarPredictionJSON != nil && entry.nextBarEvaluation == nil
            let cyclePending = entry.cyclePredictionJSON != nil && entry.cycleEvaluation == nil
            let replayPending = entry.replayPlan != nil && !entry.replayIsTerminal
            return nextPending || cyclePending || replayPending
                ? entry.snapshotK1OpenTimeUTCMs
                : nil
        }.min()
    }

    mutating func invalidateSource(runID: AnalysisRunID) {
        guard let index = entries.firstIndex(where: { $0.runID == runID }) else { return }
        entries[index].sourceInvalidated = true
    }

    mutating func appendHumanCorrection(
        runID: AnalysisRunID,
        correctedCycle: MarketCycleClass,
        note: String,
        now: Date = Date()
    ) -> HumanCycleCorrection? {
        guard let index = entries.firstIndex(where: { $0.runID == runID }),
              let evaluation = entries[index].cycleEvaluation else { return nil }
        let correction = HumanCycleCorrection.append(
            to: evaluation,
            correctedCycle: correctedCycle,
            reviewerNote: note,
            at: now
        )
        entries[index].humanCycleCorrections.append(correction)
        return correction
    }

    func entry(for runID: AnalysisRunID?) -> AnalysisEvidenceEntry? {
        guard let runID else { return nil }
        return entries.first { $0.runID == runID }
    }

    func eligibleNextBarEvaluations(cohort: ForecastAccuracyCohort) -> [NextBarForecastEvaluation] {
        entries.compactMap { entry in
            guard entry.cohort == cohort, entry.sourceTraceIsAvailable else { return nil }
            return entry.nextBarEvaluation
        }
    }

    func eligibleCycleEvaluations(cohort: ForecastAccuracyCohort) -> [CycleForecastEvaluation] {
        entries.compactMap { entry in
            guard entry.cohort == cohort, entry.sourceTraceIsAvailable else { return nil }
            return entry.cycleEvaluation
        }
    }

    /// Terminal Plan Replay Outcomes for one cohort (same filters as the forecast queries).
    func eligibleReplayOutcomes(cohort: ForecastAccuracyCohort) -> [PlanReplayOutcome] {
        entries.compactMap { entry in
            guard entry.cohort == cohort, entry.sourceTraceIsAvailable else { return nil }
            guard let outcome = entry.replayOutcome, outcome.label != .incomplete else { return nil }
            return outcome
        }
    }
}

enum AnalysisEvidenceStore {
    static var fileURL: URL {
        AppPaths.evaluationsDir.appendingPathComponent("evidence-ledger.json")
    }

    static func load() -> AnalysisEvidenceLedger {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: fileURL),
              let ledger = try? decoder.decode(AnalysisEvidenceLedger.self, from: data),
              ledger.schemaVersion == AnalysisEvidenceLedger.schemaVersion else {
            return AnalysisEvidenceLedger()
        }
        return ledger
    }

    static func save(_ ledger: AnalysisEvidenceLedger, refresh: AnalysisEvidenceRefresh? = nil) {
        try? FileManager.default.createDirectory(
            at: AppPaths.evaluationsDir,
            withIntermediateDirectories: true
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(ledger) else { return }
        try? data.write(to: fileURL, options: .atomic)

        guard let refresh else { return }
        for runID in refresh.createdNextBarRunIDs {
            guard let evaluation = ledger.entry(for: runID)?.nextBarEvaluation else { continue }
            writeImmutable(evaluation, basename: "\(runID.value)-next-bar.json", encoder: encoder)
        }
        for runID in refresh.createdCycleRunIDs {
            guard let evaluation = ledger.entry(for: runID)?.cycleEvaluation else { continue }
            writeImmutable(evaluation, basename: "\(runID.value)-cycle.json", encoder: encoder)
        }
    }

    private static func writeImmutable<T: Encodable>(
        _ value: T,
        basename: String,
        encoder: JSONEncoder
    ) {
        let url = AppPaths.evaluationsDir.appendingPathComponent(basename)
        guard !FileManager.default.fileExists(atPath: url.path),
              let data = try? encoder.encode(value) else { return }
        try? data.write(to: url, options: [.atomic, .withoutOverwriting])
    }
}
