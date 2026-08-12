import XCTest
@testable import FinanceAgentCore

/// Preliminary Replay Win Rate: ledger query + pure aggregator (parent #1 / issue #3).
/// Asserts structured fields and ADR rules; does not assert Chinese copy strings.
final class ReplayWinRateAggregatorTests: XCTestCase {

    // MARK: - Fixtures

    private let stepMs: Double = 900_000
    private let t0: Double = 1_700_000_000_000
    private let k1: Double = 1_700_000_000_000

    private func cohort(
        strategy: String = "strategy-v-test-1",
        provider: String = "fake-provider",
        policy: String = "raw"
    ) -> ForecastAccuracyCohort {
        ForecastAccuracyCohort(
            strategyVersion: strategy,
            marketDataProviderID: provider,
            priceAdjustmentPolicy: policy,
            timeframe: "15m",
            assetClass: nil
        )
    }

    private func bar(
        openMs: Double,
        o: Double, h: Double, l: Double, c: Double
    ) -> KlineBar {
        KlineBar(
            seq: 1,
            tsOpen: openMs,
            open: o, high: h, low: l, close: c,
            volume: 100,
            closed: true
        )
    }

    private func bar(
        index: Int,
        open: Double,
        high: Double,
        low: Double,
        close: Double
    ) -> KlineBar {
        KlineBar(
            seq: index,
            tsOpen: k1 + Double(index) * stepMs,
            open: open,
            high: high,
            low: low,
            close: close,
            volume: 100,
            closed: true
        )
    }

    private func longLimit(
        entry: Double = 100,
        stop: Double = 99,
        tp1: Double = 102,
        tp2: Double? = 104
    ) -> ReplayPlanInput {
        ReplayPlanInput(
            direction: .long,
            orderType: .limit,
            plannedEntry: entry,
            stop: stop,
            tp1: tp1,
            tp2: tp2
        )
    }

    private func neutralBars(count: Int, startMs: Double, mid: Double = 100.5) -> [KlineBar] {
        (0..<count).map { i in
            bar(
                openMs: startMs + Double(i) * stepMs,
                o: mid, h: mid + 0.3, l: mid - 0.3, c: mid
            )
        }
    }

    private func winOutcome() -> PlanReplayOutcome {
        let plan = longLimit()
        let entry = bar(openMs: t0, o: 100.2, h: 100.5, l: 99.8, c: 100.1)
        let tp = bar(openMs: t0 + stepMs, o: 101, h: 102.5, l: 100.9, c: 102)
        return PlanReplayEngine.evaluate(
            plan: plan,
            entryWindowBar: entry,
            postEntryBars: [tp]
        )
    }

    private func lossOutcome() -> PlanReplayOutcome {
        let plan = longLimit()
        let entry = bar(openMs: t0, o: 100.2, h: 100.5, l: 99.8, c: 100.1)
        let stopBar = bar(openMs: t0 + stepMs, o: 100, h: 100.5, l: 98.5, c: 99)
        return PlanReplayEngine.evaluate(
            plan: plan,
            entryWindowBar: entry,
            postEntryBars: [stopBar]
        )
    }

    private func pathAmbiguousOutcome() -> PlanReplayOutcome {
        let plan = longLimit()
        let entry = bar(openMs: t0, o: 100.2, h: 100.5, l: 99.8, c: 100.1)
        let wide = bar(openMs: t0 + stepMs, o: 100.5, h: 102.5, l: 98.5, c: 101)
        return PlanReplayEngine.evaluate(
            plan: plan,
            entryWindowBar: entry,
            postEntryBars: [wide],
            lowerTimeframeBarsByParentOpenMs: [:]
        )
    }

    private func timedOutOutcome() -> PlanReplayOutcome {
        let plan = longLimit()
        let entry = bar(openMs: t0, o: 100.2, h: 100.5, l: 99.8, c: 100.1)
        let post = neutralBars(count: 20, startMs: t0 + stepMs, mid: 100.5)
        return PlanReplayEngine.evaluate(
            plan: plan,
            entryWindowBar: entry,
            postEntryBars: post,
            policy: .v1
        )
    }

    private func unfilledOutcome() -> PlanReplayOutcome {
        let plan = longLimit()
        let entry = bar(openMs: t0, o: 101, h: 102, l: 100.5, c: 101)
        return PlanReplayEngine.evaluate(
            plan: plan,
            entryWindowBar: entry,
            postEntryBars: []
        )
    }

    private func incompleteOutcome() -> PlanReplayOutcome {
        let plan = longLimit()
        let entry = bar(openMs: t0, o: 100.2, h: 100.5, l: 99.8, c: 100.1)
        let post = neutralBars(count: 19, startMs: t0 + stepMs, mid: 100.5)
        return PlanReplayEngine.evaluate(
            plan: plan,
            entryWindowBar: entry,
            postEntryBars: post
        )
    }

    private func snapshot() -> AnalysisSnapshot {
        let series = makeMarketSeries(
            providerID: "fake-provider",
            exchangeOrVenue: "BINANCE",
            sourceSymbol: "BTCUSDT",
            timeframe: "15m"
        )
        let historical = (0..<40).map { offset in
            bar(index: -offset, open: 100, high: 101, low: 99, close: 100.2)
        }
        return AnalysisSnapshot(
            series: series,
            closedBars: historical,
            provenance: SnapshotProvenance.from(
                series: series,
                trustTier: .official,
                requestTimeUTC: Date(timeIntervalSince1970: 1_700_000_100)
            ),
            k1OpenTimeUTCMs: k1
        )
    }

    private func makeTraceURL() throws -> (directory: URL, trace: URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("financeagent-replay-wr-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let trace = directory.appendingPathComponent("source-trace.json")
        try Data("{}".utf8).write(to: trace)
        return (directory, trace)
    }

    private func strategyVersion(model: String) -> StrategyVersion {
        var settings = AppSettings()
        settings.provider.model = model
        return StrategyVersion.from(settings: settings)
    }

    /// Entry fill then TP1 on the next bar (terminal win for ledger refresh).
    private func winBars() -> [KlineBar] {
        [
            bar(index: 1, open: 100.2, high: 100.5, low: 99.8, close: 100.1),
            bar(index: 2, open: 101, high: 102.5, low: 100.9, close: 102),
        ]
    }

    // MARK: - Ledger: eligibleReplayOutcomes

    func testEligibleReplayOutcomesIsolatesStrategyVersions() throws {
        let (directory, trace) = try makeTraceURL()
        defer { try? FileManager.default.removeItem(at: directory) }

        let source = snapshot()
        var ledger = AnalysisEvidenceLedger()
        let runA = AnalysisRunID("replay-wr-a")
        let runB = AnalysisRunID("replay-wr-b")
        ledger.register(
            runID: runA,
            snapshot: source,
            strategyVersion: strategyVersion(model: "model-a"),
            stage2: .object([:]),
            replayPlan: longLimit(),
            sourceTraceURL: trace
        )
        ledger.register(
            runID: runB,
            snapshot: source,
            strategyVersion: strategyVersion(model: "model-b"),
            stage2: .object([:]),
            replayPlan: longLimit(),
            sourceTraceURL: trace
        )

        let allBars = (source.closedBars + winBars()).sorted { $0.tsOpen > $1.tsOpen }
        _ = ledger.refresh(
            closedBarsNewestFirst: allBars,
            seriesIdentityKey: source.series.identityKey
        )

        let cohortA = ledger.entry(for: runA)!.cohort
        let cohortB = ledger.entry(for: runB)!.cohort
        XCTAssertNotEqual(cohortA.strategyVersion, cohortB.strategyVersion)

        let outcomesA = ledger.eligibleReplayOutcomes(cohort: cohortA)
        let outcomesB = ledger.eligibleReplayOutcomes(cohort: cohortB)
        XCTAssertEqual(outcomesA.count, 1)
        XCTAssertEqual(outcomesB.count, 1)
        XCTAssertEqual(outcomesA.first?.label, .win)
        XCTAssertEqual(outcomesB.first?.label, .win)
        XCTAssertTrue(ledger.eligibleReplayOutcomes(cohort: cohort(strategy: "unknown")).isEmpty)
    }

    func testEligibleReplayOutcomesExcludesUnavailableSourceTrace() throws {
        let (directory, trace) = try makeTraceURL()
        defer { try? FileManager.default.removeItem(at: directory) }

        let source = snapshot()
        var ledger = AnalysisEvidenceLedger()
        let runID = AnalysisRunID("replay-wr-trace")
        ledger.register(
            runID: runID,
            snapshot: source,
            strategyVersion: strategyVersion(model: "model-a"),
            stage2: .object([:]),
            replayPlan: longLimit(),
            sourceTraceURL: trace
        )
        let allBars = (source.closedBars + winBars()).sorted { $0.tsOpen > $1.tsOpen }
        _ = ledger.refresh(
            closedBarsNewestFirst: allBars,
            seriesIdentityKey: source.series.identityKey
        )
        let cohort = ledger.entry(for: runID)!.cohort
        XCTAssertEqual(ledger.eligibleReplayOutcomes(cohort: cohort).count, 1)

        try FileManager.default.removeItem(at: trace)
        XCTAssertTrue(ledger.eligibleReplayOutcomes(cohort: cohort).isEmpty)
    }

    func testEligibleReplayOutcomesExcludesIncomplete() throws {
        let (directory, trace) = try makeTraceURL()
        defer { try? FileManager.default.removeItem(at: directory) }

        let source = snapshot()
        var ledger = AnalysisEvidenceLedger()
        let runID = AnalysisRunID("replay-wr-incomplete")
        ledger.register(
            runID: runID,
            snapshot: source,
            strategyVersion: strategyVersion(model: "model-a"),
            stage2: .object([:]),
            replayPlan: longLimit(),
            sourceTraceURL: trace
        )
        // Entry fill + 19 neutral post bars → incomplete (horizon is 20).
        var future = [bar(index: 1, open: 100.2, high: 100.5, low: 99.8, close: 100.1)]
        for i in 2...20 {
            future.append(bar(index: i, open: 100.5, high: 100.8, low: 100.2, close: 100.5))
        }
        let allBars = (source.closedBars + future).sorted { $0.tsOpen > $1.tsOpen }
        _ = ledger.refresh(
            closedBarsNewestFirst: allBars,
            seriesIdentityKey: source.series.identityKey
        )
        XCTAssertEqual(ledger.entry(for: runID)?.replayOutcome?.label, .incomplete)
        let cohort = ledger.entry(for: runID)!.cohort
        XCTAssertTrue(ledger.eligibleReplayOutcomes(cohort: cohort).isEmpty)
    }

    // MARK: - Aggregator: pure function rules

    func testReplayWinRateEmptyReturnsNil() {
        XCTAssertNil(
            ForecastAccuracyAggregator.replayWinRate(outcomes: [], cohort: cohort())
        )
        XCTAssertNil(
            ForecastAccuracyAggregator.replayWinRate(
                outcomes: [incompleteOutcome()],
                cohort: cohort()
            )
        )
    }

    func testReplayWinRateIgnoresIncompleteInMixedList() {
        let outcomes = [winOutcome(), incompleteOutcome(), lossOutcome()]
        let report = ForecastAccuracyAggregator.replayWinRate(
            outcomes: outcomes,
            cohort: cohort()
        )
        XCTAssertNotNil(report)
        XCTAssertEqual(report?.sampleSize, 2)
        XCTAssertEqual(report!.winRate, 0.5, accuracy: 1e-12)
    }

    func testPathAmbiguityExcludedFromWinLossButInCoverageDenominator() {
        let outcomes = [winOutcome(), pathAmbiguousOutcome()]
        let report = ForecastAccuracyAggregator.replayWinRate(
            outcomes: outcomes,
            cohort: cohort()
        )
        XCTAssertNotNil(report)
        // Only the win is a decided trial.
        XCTAssertEqual(report?.sampleSize, 1)
        XCTAssertEqual(report!.winRate, 1.0, accuracy: 1e-12)
        XCTAssertEqual(report?.coverage.eligibleCount, 2)
        XCTAssertEqual(report?.coverage.pathResolvedCount, 1)
        XCTAssertEqual(report?.coverage.pathAmbiguousCount, 1)
        XCTAssertEqual(report!.coverage.coverageRatio!, 0.5, accuracy: 1e-12)
        XCTAssertFalse(outcomes[1].label == .win || outcomes[1].label == .loss)
        XCTAssertEqual(outcomes[1].label, .pathAmbiguity)
    }

    func testTimedOutNotWinOrLossAndCountedSeparately() {
        let outcomes = [winOutcome(), timedOutOutcome(), lossOutcome()]
        let report = ForecastAccuracyAggregator.replayWinRate(
            outcomes: outcomes,
            cohort: cohort()
        )
        XCTAssertNotNil(report)
        XCTAssertEqual(report?.sampleSize, 2)
        XCTAssertEqual(report!.winRate, 0.5, accuracy: 1e-12)
        XCTAssertEqual(report?.coverage.timedOutCount, 1)
        XCTAssertEqual(outcomes[1].label, .timedOut)
        XCTAssertNotEqual(outcomes[1].label, .win)
        XCTAssertNotEqual(outcomes[1].label, .loss)
    }

    func testUnfilledNotInWinLossAndCountedSeparately() {
        let outcomes = [winOutcome(), unfilledOutcome()]
        let report = ForecastAccuracyAggregator.replayWinRate(
            outcomes: outcomes,
            cohort: cohort()
        )
        XCTAssertNotNil(report)
        XCTAssertEqual(report?.sampleSize, 1)
        XCTAssertEqual(report!.winRate, 1.0, accuracy: 1e-12)
        XCTAssertEqual(report?.coverage.unfilledCount, 1)
        // Unfilled is not eligible for coverage ratio denominator.
        XCTAssertEqual(report?.coverage.eligibleCount, 1)
    }

    func testADR0059FiveElementsPresentIncludingLowSampleWarning() {
        let outcomes = [winOutcome(), lossOutcome(), winOutcome()]
        let report = ForecastAccuracyAggregator.replayWinRate(
            outcomes: outcomes,
            cohort: cohort()
        )
        XCTAssertNotNil(report)
        XCTAssertEqual(report?.sampleSize, 3)
        XCTAssertEqual(report!.winRate, 2.0 / 3.0, accuracy: 1e-12)
        XCTAssertNotNil(report?.confidenceInterval95)
        XCTAssertNotNil(report?.coverage.coverageRatio)
        XCTAssertNotNil(report?.lowSampleWarning)
        XCTAssertEqual(report?.displayLabel, ForecastMetricVocabulary.preliminaryReplayWinRate)
        XCTAssertEqual(report?.strategyVersion, "strategy-v-test-1")
        XCTAssertTrue(report!.summaryLine.contains("n=3"))
        XCTAssertTrue(report!.summaryLine.contains("95% CI"))
        XCTAssertTrue(report!.summaryLine.contains("coverage"))
    }

    func testNOneDoesNotCrashAndCIWithinUnitInterval() {
        let report = ForecastAccuracyAggregator.replayWinRate(
            outcomes: [winOutcome()],
            cohort: cohort()
        )
        XCTAssertNotNil(report)
        XCTAssertEqual(report?.sampleSize, 1)
        XCTAssertEqual(report!.winRate, 1.0, accuracy: 1e-12)
        XCTAssertGreaterThanOrEqual(report!.confidenceInterval95.lowerBound, 0)
        XCTAssertLessThanOrEqual(report!.confidenceInterval95.upperBound, 1)
        XCTAssertLessThanOrEqual(
            report!.confidenceInterval95.lowerBound,
            report!.confidenceInterval95.upperBound
        )
        XCTAssertNotNil(report?.lowSampleWarning)
    }

    func testLowSampleWarningThresholdAt20() {
        var below: [PlanReplayOutcome] = []
        for _ in 0..<19 {
            below.append(winOutcome())
        }
        let belowReport = ForecastAccuracyAggregator.replayWinRate(
            outcomes: below,
            cohort: cohort()
        )
        XCTAssertNotNil(belowReport?.lowSampleWarning)
        XCTAssertEqual(belowReport?.sampleSize, 19)

        below.append(lossOutcome())
        let atThreshold = ForecastAccuracyAggregator.replayWinRate(
            outcomes: below,
            cohort: cohort()
        )
        XCTAssertNil(atThreshold?.lowSampleWarning)
        XCTAssertEqual(atThreshold?.sampleSize, 20)
        XCTAssertEqual(atThreshold!.winRate, 19.0 / 20.0, accuracy: 1e-12)
    }

    func testReportStampsRequestedCohortWithoutPooling() {
        // Outcomes carry no cohort; isolation is the ledger's job. The aggregator stamps
        // the cohort the caller asked for so Strategy Version remains visible on the report.
        let outcomes = [winOutcome(), lossOutcome()]
        let reportA = ForecastAccuracyAggregator.replayWinRate(
            outcomes: outcomes,
            cohort: cohort(strategy: "vA")
        )
        let reportB = ForecastAccuracyAggregator.replayWinRate(
            outcomes: outcomes,
            cohort: cohort(strategy: "vB")
        )
        XCTAssertEqual(reportA?.strategyVersion, "vA")
        XCTAssertEqual(reportB?.strategyVersion, "vB")
        XCTAssertEqual(reportA?.sampleSize, reportB?.sampleSize)
        XCTAssertEqual(reportA!.winRate, reportB!.winRate, accuracy: 1e-12)
    }

    // MARK: - Coordinator wiring

    @MainActor
    func testCoordinatorSurfacesReplayWinRateOnView() throws {
        let (directory, trace) = try makeTraceURL()
        defer { try? FileManager.default.removeItem(at: directory) }

        let source = snapshot()
        let runID = AnalysisRunID("replay-wr-coord")
        let host = EvidenceHostContext()
        host.seriesIdentityKey = source.series.identityKey
        host.preferredRunID = runID

        let coordinator = AnalysisEvidenceCoordinator(
            clock: SystemMarketClock(),
            ledger: AnalysisEvidenceLedger(),
            persistsToDisk: false,
            historyProvider: { nil },
            seriesIdentityKeyProvider: { host.seriesIdentityKey },
            preferredRunIDProvider: { host.preferredRunID }
        )

        _ = coordinator.register(
            runID: runID,
            snapshot: source,
            strategyVersion: strategyVersion(model: "model-a"),
            stage2: .object([:]),
            replayPlan: longLimit(),
            sourceTraceURL: trace
        )

        let allBars = (source.closedBars + winBars()).sorted { $0.tsOpen > $1.tsOpen }
        let update = coordinator.observe(
            closedBarsNewestFirst: allBars,
            seriesIdentityKey: source.series.identityKey,
            timeframe: "15m"
        )

        XCTAssertEqual(update.view.currentReplayOutcome?.label, .win)
        XCTAssertEqual(update.view.replayWinRateSampleCount, 1)
        XCTAssertNotNil(update.view.replayWinRateReport)
        XCTAssertEqual(update.view.replayWinRateReport?.sampleSize, 1)
        XCTAssertEqual(update.view.replayWinRateReport!.winRate, 1.0, accuracy: 1e-12)
        XCTAssertEqual(
            update.view.replayWinRateReport?.displayLabel,
            ForecastMetricVocabulary.preliminaryReplayWinRate
        )
    }
}

/// Preferred-run / series-binding host for coordinator tests in this file.
@MainActor
private final class EvidenceHostContext {
    var seriesIdentityKey: String?
    var preferredRunID: AnalysisRunID?
}
