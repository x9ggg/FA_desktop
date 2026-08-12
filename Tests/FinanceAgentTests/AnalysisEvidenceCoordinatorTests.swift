import XCTest
@testable import FinanceAgentCore

/// Offline fake for the narrow EvidenceMarketHistory seam (no network).
private final class FakeEvidenceMarketHistory: EvidenceMarketHistory, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var historicalCallCount = 0
    private(set) var lowerTimeframeCallCount = 0
    var historicalBars: [KlineBar] = []
    var historicalError: Error?
    var lowerTimeframeEvidence: ReplayLowerTimeframeEvidence?
    var lowerTimeframeError: Error?

    func historicalSnapshot(
        includingOpenTimeUTCMs requiredOpen: Double,
        maxBars: Int,
        pageSize: Int
    ) async throws -> [KlineBar] {
        lock.lock(); historicalCallCount += 1; lock.unlock()
        if let historicalError { throw historicalError }
        _ = pageSize
        _ = requiredOpen
        return Array(historicalBars.prefix(maxBars))
    }

    func fetchReplayLowerTimeframeEvidence(
        seriesIdentityKey: String,
        parentBarsNewestFirst: [KlineBar],
        ambiguousParentOpenTimes: [Double],
        maxFetchBars: Int
    ) async throws -> ReplayLowerTimeframeEvidence? {
        lock.lock(); lowerTimeframeCallCount += 1; lock.unlock()
        if let lowerTimeframeError { throw lowerTimeframeError }
        _ = seriesIdentityKey
        _ = parentBarsNewestFirst
        _ = ambiguousParentOpenTimes
        _ = maxFetchBars
        return lowerTimeframeEvidence
    }
}

/// Mutable host context so preferred run / binding can change between observes.
@MainActor
private final class EvidenceHostContext {
    var seriesIdentityKey: String?
    var preferredRunID: AnalysisRunID?
}

/// Real-time Analysis Evidence lifecycle via AnalysisEvidenceCoordinator interface.
/// Asserts view + typed notices; does not assert in-flight flags or Chinese copy.
@MainActor
final class AnalysisEvidenceCoordinatorTests: XCTestCase {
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

    private func snapshot(providerID: String = "fake-provider") -> AnalysisSnapshot {
        let series = makeMarketSeries(
            providerID: providerID,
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

    private func stage2NextBarOnly() -> JSONValue {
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
                "unpredictable": .bool(true),
                "cycle": .null,
                "probabilities": .null,
            ]),
        ])
    }

    private func strategy(model: String) -> StrategyVersion {
        var settings = AppSettings()
        settings.provider.model = model
        return StrategyVersion.from(settings: settings)
    }

    private func makeTempTraceURL() throws -> (directory: URL, file: URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("fa-evidence-coord-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("source-trace.json")
        try Data("{}".utf8).write(to: file)
        return (directory, file)
    }

    private func makeCoordinator(
        history: FakeEvidenceMarketHistory = FakeEvidenceMarketHistory(),
        clock: ControllableMarketClock = ControllableMarketClock(
            now: Date(timeIntervalSince1970: 1_700_100_000)
        ),
        host: EvidenceHostContext
    ) -> (AnalysisEvidenceCoordinator, FakeEvidenceMarketHistory) {
        let coordinator = AnalysisEvidenceCoordinator(
            clock: clock,
            ledger: AnalysisEvidenceLedger(),
            persistsToDisk: false,
            historyProvider: { history },
            seriesIdentityKeyProvider: { host.seriesIdentityKey },
            preferredRunIDProvider: { host.preferredRunID }
        )
        return (coordinator, history)
    }

    // MARK: - Real-time scoring path

    func testTargetBarArrivalScoresNextBarExactlyOnceAndReplayNotice() throws {
        let source = snapshot()
        let runID = AnalysisRunID("coord-next-bar-1")
        let host = EvidenceHostContext()
        host.seriesIdentityKey = source.series.identityKey
        host.preferredRunID = runID
        let (coord, history) = makeCoordinator(host: host)
        let temp = try makeTempTraceURL()
        defer { try? FileManager.default.removeItem(at: temp.directory) }

        let registerUpdate = coord.register(
            runID: runID,
            snapshot: source,
            strategyVersion: strategy(model: "model-a"),
            stage2: stage2NextBarOnly(),
            replayPlan: ReplayPlanInput(
                direction: .long,
                orderType: .breakout,
                plannedEntry: 100,
                stop: 99,
                tp1: 102,
                tp2: nil
            ),
            sourceTraceURL: temp.file
        )
        XCTAssertTrue(registerUpdate.notices.isEmpty)
        XCTAssertNil(registerUpdate.view.currentNextBarEvaluation)

        // K1 + next bar (bullish) + breakout fill for Plan Replay.
        let next = bar(index: 1, open: 99.5, high: 100.5, low: 99.2, close: 100.2)
        let fill = bar(index: 2, open: 101, high: 102.5, low: 100.5, close: 102)
        let allBars = ([fill, next] + source.closedBars).sorted { $0.tsOpen > $1.tsOpen }

        let first = coord.observe(
            closedBarsNewestFirst: allBars,
            seriesIdentityKey: source.series.identityKey,
            timeframe: "15m"
        )

        let nextBarNotices = first.notices.compactMap { notice -> AnalysisRunID? in
            if case .nextBarScored(let id) = notice { return id }
            return nil
        }
        XCTAssertEqual(nextBarNotices, [runID], "target bar must score next-bar exactly once")
        XCTAssertNotNil(first.view.currentNextBarEvaluation)
        XCTAssertEqual(first.view.currentNextBarEvaluation?.hit, true)

        let replayNotices = first.notices.compactMap { notice -> AnalysisRunID? in
            if case .replayAdvanced(let id, _) = notice { return id }
            return nil
        }
        XCTAssertEqual(replayNotices, [runID], "replay advancement must emit a typed notice")
        XCTAssertNotNil(first.view.currentReplayOutcome)

        // Re-observe the same bars: immutable evaluations → no new notices.
        let second = coord.observe(
            closedBarsNewestFirst: allBars,
            seriesIdentityKey: source.series.identityKey,
            timeframe: "15m"
        )
        XCTAssertTrue(second.notices.isEmpty, "duplicate observation must not re-score or re-announce")
        XCTAssertEqual(second.view.currentNextBarEvaluation, first.view.currentNextBarEvaluation)
        XCTAssertEqual(history.historicalCallCount, 0)
    }

    func testRepeatedObserveWithoutNewBarsProducesNoNotices() throws {
        let source = snapshot()
        let runID = AnalysisRunID("coord-idempotent")
        let host = EvidenceHostContext()
        host.seriesIdentityKey = source.series.identityKey
        host.preferredRunID = runID
        let (coord, _) = makeCoordinator(host: host)
        let temp = try makeTempTraceURL()
        defer { try? FileManager.default.removeItem(at: temp.directory) }

        _ = coord.register(
            runID: runID,
            snapshot: source,
            strategyVersion: strategy(model: "model-a"),
            stage2: stage2NextBarOnly(),
            replayPlan: nil,
            sourceTraceURL: temp.file
        )

        let next = bar(index: 1, open: 100, high: 102, low: 99, close: 101.5)
        let allBars = ([next] + source.closedBars).sorted { $0.tsOpen > $1.tsOpen }

        let scored = coord.observe(
            closedBarsNewestFirst: allBars,
            seriesIdentityKey: source.series.identityKey,
            timeframe: "15m"
        )
        XCTAssertEqual(
            scored.notices.filter {
                if case .nextBarScored = $0 { return true }
                return false
            }.count,
            1
        )

        for _ in 0..<3 {
            let again = coord.observe(
                closedBarsNewestFirst: allBars,
                seriesIdentityKey: source.series.identityKey,
                timeframe: "15m"
            )
            XCTAssertTrue(again.notices.isEmpty)
        }
    }

    // MARK: - ADR-0018 cohort isolation

    func testAccuracySamplesNeverCrossCalibrationCohorts() throws {
        let source = snapshot()
        let runA = AnalysisRunID("coord-cohort-a")
        let runB = AnalysisRunID("coord-cohort-b")
        let host = EvidenceHostContext()
        host.seriesIdentityKey = source.series.identityKey
        let (coord, _) = makeCoordinator(host: host)
        let tempA = try makeTempTraceURL()
        let tempB = try makeTempTraceURL()
        defer {
            try? FileManager.default.removeItem(at: tempA.directory)
            try? FileManager.default.removeItem(at: tempB.directory)
        }

        _ = coord.register(
            runID: runA,
            snapshot: source,
            strategyVersion: strategy(model: "model-a"),
            stage2: stage2NextBarOnly(),
            replayPlan: nil,
            sourceTraceURL: tempA.file
        )
        _ = coord.register(
            runID: runB,
            snapshot: source,
            strategyVersion: strategy(model: "model-b"),
            stage2: stage2NextBarOnly(),
            replayPlan: nil,
            sourceTraceURL: tempB.file
        )

        let next = bar(index: 1, open: 100, high: 102, low: 99, close: 101.5)
        let allBars = ([next] + source.closedBars).sorted { $0.tsOpen > $1.tsOpen }

        // Score both cohorts in one observe (preferred A only affects panel selection).
        host.preferredRunID = runA
        let updateA = coord.observe(
            closedBarsNewestFirst: allBars,
            seriesIdentityKey: source.series.identityKey,
            timeframe: "15m"
        )
        XCTAssertEqual(
            updateA.notices.filter { if case .nextBarScored = $0 { return true }; return false }.count,
            2,
            "both runs score; notices list both"
        )
        // Accuracy pool is preferred cohort only — never 2 pooled across Strategy Versions.
        XCTAssertEqual(updateA.view.nextBarAccuracySampleCount, 1)
        XCTAssertEqual(
            updateA.view.currentNextBarEvaluation?.cohort.strategyVersion,
            strategy(model: "model-a").identityKey
        )

        host.preferredRunID = runB
        let updateB = coord.observe(
            closedBarsNewestFirst: allBars,
            seriesIdentityKey: source.series.identityKey,
            timeframe: "15m"
        )
        XCTAssertTrue(updateB.notices.isEmpty)
        XCTAssertEqual(updateB.view.nextBarAccuracySampleCount, 1)
        XCTAssertEqual(
            updateB.view.currentNextBarEvaluation?.cohort.strategyVersion,
            strategy(model: "model-b").identityKey
        )
        XCTAssertNotEqual(
            updateA.view.currentNextBarEvaluation?.cohort.identityKey,
            updateB.view.currentNextBarEvaluation?.cohort.identityKey
        )
    }

    func testRegisterThenObserveWithoutTargetBarLeavesPending() {
        let source = snapshot()
        let runID = AnalysisRunID("coord-pending")
        let host = EvidenceHostContext()
        host.seriesIdentityKey = source.series.identityKey
        host.preferredRunID = runID
        let (coord, _) = makeCoordinator(host: host)

        _ = coord.register(
            runID: runID,
            snapshot: source,
            strategyVersion: strategy(model: "model-a"),
            stage2: stage2NextBarOnly(),
            replayPlan: nil,
            sourceTraceURL: nil
        )

        let onlySource = source.closedBars.sorted { $0.tsOpen > $1.tsOpen }
        let update = coord.observe(
            closedBarsNewestFirst: onlySource,
            seriesIdentityKey: source.series.identityKey,
            timeframe: "15m"
        )
        XCTAssertTrue(update.notices.isEmpty)
        XCTAssertNil(update.view.currentNextBarEvaluation)
        XCTAssertEqual(update.view.nextBarAccuracySampleCount, 0)
    }
}
