import XCTest
@testable import FinanceAgentCore

/// Cross-ticket production seam: a succeeded run is registered once, survives encoding,
/// and later closed bars create immutable forecast evidence plus a replay outcome.
final class AnalysisEvidenceIntegrationTests: XCTestCase {
    private let k1: Double = 1_700_000_000_000
    private let step: Double = 900_000

    private func bar(
        index: Int,
        open: Double,
        high: Double,
        low: Double,
        close: Double
    ) -> KlineBar {
        KlineBar(
            seq: index,
            tsOpen: k1 + Double(index) * step,
            open: open,
            high: high,
            low: low,
            close: close,
            volume: 100,
            closed: true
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
            bar(
                index: -offset,
                open: 100,
                high: 101,
                low: 99,
                close: 100.2
            )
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

    private func stage2() -> JSONValue {
        .object([
            "next_bar_prediction": .object([
                "direction": .string("bullish"),
                "probabilities": .object([
                    "bullish": .number(70),
                    "bearish": .number(20),
                    "neutral": .number(10),
                ]),
                "unpredictable": .bool(false),
            ]),
            "next_cycle_prediction": .object([
                "cycle": .string("spike"),
                "direction": .string("bullish"),
                "probabilities": .object([
                    "spike": .number(65),
                    "micro_channel": .number(5),
                    "tight_channel": .number(5),
                    "normal_channel": .number(5),
                    "broad_channel": .number(5),
                    "trending_tr": .number(5),
                    "trading_range": .number(5),
                    "extreme_tr": .number(5),
                ]),
                "unpredictable": .bool(false),
            ]),
        ])
    }

    func testRegisteredEvidenceSurvivesRestartAndRefreshesFromClosedBars() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("financeagent-evidence-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let traceURL = directory.appendingPathComponent("source-trace.json")
        try Data("{}".utf8).write(to: traceURL)

        let sourceSnapshot = snapshot()
        let runID = AnalysisRunID("evidence-run-1")
        var settings = AppSettings()
        settings.provider.model = "model-a"
        var ledger = AnalysisEvidenceLedger()
        ledger.register(
            runID: runID,
            snapshot: sourceSnapshot,
            strategyVersion: StrategyVersion.from(settings: settings),
            stage2: stage2(),
            replayPlan: ReplayPlanInput(
                direction: .long,
                orderType: .breakout,
                plannedEntry: 100,
                stop: 99,
                tp1: 102,
                tp2: 104
            ),
            sourceTraceURL: traceURL
        )

        // Simulate app restart before either forecast target has closed.
        let encoded = try JSONEncoder().encode(ledger)
        ledger = try JSONDecoder().decode(AnalysisEvidenceLedger.self, from: encoded)

        var future = [
            bar(index: 1, open: 99.5, high: 100.5, low: 99.2, close: 100.2),
            bar(index: 2, open: 101, high: 102.5, low: 100.5, close: 102),
        ]
        for index in 3...20 {
            let base = 100 + Double(index)
            future.append(
                bar(index: index, open: base, high: base + 1, low: base, close: base + 0.8)
            )
        }
        let allBars = (sourceSnapshot.closedBars + future).sorted { $0.tsOpen > $1.tsOpen }
        let refresh = ledger.refresh(
            closedBarsNewestFirst: allBars,
            seriesIdentityKey: sourceSnapshot.series.identityKey,
            now: Date(timeIntervalSince1970: 1_700_100_000)
        )

        XCTAssertEqual(refresh.createdNextBarRunIDs, [runID])
        XCTAssertEqual(refresh.createdCycleRunIDs, [runID])
        XCTAssertEqual(refresh.updatedReplayRunIDs, [runID])
        XCTAssertEqual(ledger.entry(for: runID)?.nextBarEvaluation?.targetBarOpenTimeUTCMs, k1 + step)
        XCTAssertEqual(ledger.entry(for: runID)?.nextBarEvaluation?.hit, true)
        XCTAssertEqual(ledger.entry(for: runID)?.cycleEvaluation?.horizonClosedBars, 20)
        XCTAssertEqual(ledger.entry(for: runID)?.replayOutcome?.label, .win)
        XCTAssertEqual(
            ledger.eligibleNextBarEvaluations(cohort: ledger.entry(for: runID)!.cohort).count,
            1
        )

        // Statistics eligibility follows the live source trace, without mutating the
        // immutable evaluation that was already created.
        try FileManager.default.removeItem(at: traceURL)
        XCTAssertTrue(
            ledger.eligibleNextBarEvaluations(cohort: ledger.entry(for: runID)!.cohort).isEmpty
        )
    }

    func testEvidenceRefreshNeverCrossesSeriesBinding() throws {
        let sourceSnapshot = snapshot()
        var ledger = AnalysisEvidenceLedger()
        var settings = AppSettings()
        settings.provider.model = "model-a"
        let runID = AnalysisRunID("evidence-run-series")
        ledger.register(
            runID: runID,
            snapshot: sourceSnapshot,
            strategyVersion: StrategyVersion.from(settings: settings),
            stage2: stage2(),
            replayPlan: nil,
            sourceTraceURL: nil
        )
        let next = bar(index: 1, open: 100, high: 102, low: 99, close: 101.5)

        let refresh = ledger.refresh(
            closedBarsNewestFirst: [next] + sourceSnapshot.closedBars,
            seriesIdentityKey: "different-provider|different-series"
        )

        XCTAssertFalse(refresh.changed)
        XCTAssertNil(ledger.entry(for: runID)?.nextBarEvaluation)
    }

    func testPathAmbiguityIsRefinedBySameProviderLowerTimeframeEvidence() {
        let sourceSnapshot = snapshot()
        let runID = AnalysisRunID("evidence-run-ltf")
        var ledger = AnalysisEvidenceLedger()
        ledger.register(
            runID: runID,
            snapshot: sourceSnapshot,
            strategyVersion: StrategyVersion.from(settings: AppSettings()),
            stage2: .object([:]),
            replayPlan: ReplayPlanInput(
                direction: .long,
                orderType: .limit,
                plannedEntry: 100,
                stop: 99,
                tp1: 102,
                tp2: nil
            ),
            sourceTraceURL: nil
        )
        let entryWindow = bar(index: 1, open: 100.5, high: 102.5, low: 98.5, close: 101)
        let parents = ([entryWindow] + sourceSnapshot.closedBars).sorted { $0.tsOpen > $1.tsOpen }

        _ = ledger.refresh(
            closedBarsNewestFirst: parents,
            seriesIdentityKey: sourceSnapshot.series.identityKey
        )
        XCTAssertEqual(ledger.entry(for: runID)?.replayOutcome?.label, .pathAmbiguity)
        XCTAssertEqual(
            ledger.entry(for: runID)?.replayOutcome?.ambiguityBarOpenTimeUTCMs,
            entryWindow.tsOpen
        )

        let lower = [
            KlineBar(
                seq: 1, tsOpen: entryWindow.tsOpen,
                open: 100.5, high: 100.7, low: 99.8, close: 100.2,
                volume: 10, closed: true
            ),
            KlineBar(
                seq: 2, tsOpen: entryWindow.tsOpen + 60_000,
                open: 100.2, high: 102.2, low: 100, close: 102,
                volume: 10, closed: true
            ),
        ]
        let refined = ledger.refresh(
            closedBarsNewestFirst: parents,
            seriesIdentityKey: sourceSnapshot.series.identityKey,
            lowerTimeframeBarsByParentOpenMs: [entryWindow.tsOpen: lower]
        )

        XCTAssertEqual(refined.updatedReplayRunIDs, [runID])
        XCTAssertEqual(ledger.entry(for: runID)?.replayOutcome?.label, .win)
        XCTAssertFalse(ledger.entry(for: runID)?.replayOutcome?.hasPathAmbiguity ?? true)
    }

    func testPendingEvidenceRequestsHistoricalRecoveryWhenLiveWindowDropsSourceK1() {
        let sourceSnapshot = snapshot()
        let runID = AnalysisRunID("evidence-run-recovery")
        var ledger = AnalysisEvidenceLedger()
        ledger.register(
            runID: runID,
            snapshot: sourceSnapshot,
            strategyVersion: StrategyVersion.from(settings: AppSettings()),
            stage2: stage2(),
            replayPlan: nil,
            sourceTraceURL: nil
        )
        let truncatedLiveWindow = (60...120).map { index in
            bar(index: index, open: 100, high: 101, low: 99, close: 100.5)
        }.sorted { $0.tsOpen > $1.tsOpen }

        XCTAssertFalse(
            ledger.refresh(
                closedBarsNewestFirst: truncatedLiveWindow,
                seriesIdentityKey: sourceSnapshot.series.identityKey
            ).changed
        )
        XCTAssertEqual(
            ledger.oldestPendingSnapshotK1(seriesIdentityKey: sourceSnapshot.series.identityKey),
            k1
        )

        let recovered = (sourceSnapshot.closedBars + (1...120).map { index in
            bar(index: index, open: 100, high: 101, low: 99, close: 100.5)
        }).sorted { $0.tsOpen > $1.tsOpen }
        let refresh = ledger.refresh(
            closedBarsNewestFirst: recovered,
            seriesIdentityKey: sourceSnapshot.series.identityKey
        )
        XCTAssertEqual(refresh.createdNextBarRunIDs, [runID])
        XCTAssertEqual(refresh.createdCycleRunIDs, [runID])
        XCTAssertNil(
            ledger.oldestPendingSnapshotK1(seriesIdentityKey: sourceSnapshot.series.identityKey)
        )
    }

    func testUnpredictableForecastIsTerminalAndNeverRequestsHistoryRecovery() {
        let sourceSnapshot = snapshot()
        let runID = AnalysisRunID("evidence-run-unpredictable")
        let unpredictable: JSONValue = .object([
            "next_bar_prediction": .object([
                "unpredictable": .bool(true),
                "direction": .null,
                "probabilities": .null,
            ]),
            "next_cycle_prediction": .object([
                "unpredictable": .bool(true),
                "cycle": .null,
                "probabilities": .null,
            ]),
        ])
        var ledger = AnalysisEvidenceLedger()
        ledger.register(
            runID: runID,
            snapshot: sourceSnapshot,
            strategyVersion: StrategyVersion.from(settings: AppSettings()),
            stage2: unpredictable,
            replayPlan: nil,
            sourceTraceURL: nil
        )

        XCTAssertNil(ledger.entry(for: runID)?.nextBarPredictionJSON)
        XCTAssertNil(ledger.entry(for: runID)?.cyclePredictionJSON)
        XCTAssertNil(
            ledger.oldestPendingSnapshotK1(seriesIdentityKey: sourceSnapshot.series.identityKey)
        )
    }

    func testMissingExpectedBarKeepsForecastPendingUntilContinuityIsRestored() {
        let sourceSnapshot = snapshot()
        let runID = AnalysisRunID("evidence-run-gap")
        var ledger = AnalysisEvidenceLedger()
        ledger.register(
            runID: runID,
            snapshot: sourceSnapshot,
            strategyVersion: StrategyVersion.from(settings: AppSettings()),
            stage2: stage2(),
            replayPlan: nil,
            sourceTraceURL: nil
        )
        let k2Missing = bar(index: 2, open: 100, high: 103, low: 99, close: 102)
        let withGap = ([k2Missing] + sourceSnapshot.closedBars).sorted { $0.tsOpen > $1.tsOpen }

        let gapRefresh = ledger.refresh(
            closedBarsNewestFirst: withGap,
            seriesIdentityKey: sourceSnapshot.series.identityKey
        )
        XCTAssertFalse(gapRefresh.changed)
        XCTAssertNil(ledger.entry(for: runID)?.nextBarEvaluation)
        XCTAssertEqual(
            ledger.oldestPendingSnapshotK1(seriesIdentityKey: sourceSnapshot.series.identityKey),
            k1
        )

        let k2 = bar(index: 1, open: 100, high: 102, low: 99, close: 101)
        let continuous = ([k2Missing, k2] + sourceSnapshot.closedBars)
            .sorted { $0.tsOpen > $1.tsOpen }
        let repaired = ledger.refresh(
            closedBarsNewestFirst: continuous,
            seriesIdentityKey: sourceSnapshot.series.identityKey
        )
        XCTAssertEqual(repaired.createdNextBarRunIDs, [runID])
        XCTAssertEqual(ledger.entry(for: runID)?.nextBarEvaluation?.targetBarOpenTimeUTCMs, k1 + step)
    }

    func testProductionCompositeCalendarSkipsUSMarketHolidayForEvidence() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        let july3 = calendar.date(
            from: DateComponents(year: 2024, month: 7, day: 3, hour: 12, minute: 45)
        )!.timeIntervalSince1970 * 1_000
        let july5 = calendar.date(
            from: DateComponents(year: 2024, month: 7, day: 5, hour: 9, minute: 30)
        )!.timeIntervalSince1970 * 1_000
        let series = makeMarketSeries(
            providerID: "fake-provider",
            exchangeOrVenue: "NASDAQ",
            sourceSymbol: "AAPL",
            timeframe: "15m",
            priceAdjustmentPolicy: .rawAsTraded,
            session: MarketSessionRules(
                sessionKey: "us_equity",
                ianaTimeZone: "America/New_York"
            )
        )
        let sourceBar = KlineBar(
            seq: 1, tsOpen: july3,
            open: 100, high: 101, low: 99, close: 100.5,
            volume: 10, closed: true
        )
        let targetBar = KlineBar(
            seq: 1, tsOpen: july5,
            open: 101, high: 103, low: 100, close: 102,
            volume: 10, closed: true
        )
        let sourceSnapshot = AnalysisSnapshot(
            series: series,
            closedBars: [sourceBar],
            provenance: SnapshotProvenance.from(
                series: series,
                trustTier: .official,
                requestTimeUTC: Date(timeIntervalSince1970: july3 / 1_000)
            ),
            k1OpenTimeUTCMs: july3
        )
        let runID = AnalysisRunID("evidence-us-holiday")
        var ledger = AnalysisEvidenceLedger()
        ledger.register(
            runID: runID,
            snapshot: sourceSnapshot,
            strategyVersion: StrategyVersion.from(settings: AppSettings()),
            stage2: stage2(),
            replayPlan: nil,
            sourceTraceURL: nil
        )

        let refresh = ledger.refresh(
            closedBarsNewestFirst: [targetBar, sourceBar],
            seriesIdentityKey: series.identityKey
        )

        XCTAssertEqual(refresh.createdNextBarRunIDs, [runID])
        XCTAssertEqual(ledger.entry(for: runID)?.nextBarEvaluation?.targetBarOpenTimeUTCMs, july5)
    }
}
