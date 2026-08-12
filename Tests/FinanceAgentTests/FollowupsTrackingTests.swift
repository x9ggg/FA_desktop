import XCTest
@testable import FinanceAgentCore

/// Ticket 06 — Follow-up Event, Reanalysis, Alternative-Model, Model Comparison, Tracking Session.
final class FollowupsTrackingTests: XCTestCase {

    // MARK: - Fixtures

    private func makeBars(count: Int = 40, k1Open: Double = 1_700_000_000_000) -> [KlineBar] {
        let step: Double = 900_000
        return (0..<count).map { i in
            let base = 100.0 + Double(i) * 0.1
            return KlineBar(
                seq: i + 1,
                tsOpen: k1Open - Double(i) * step,
                open: base,
                high: base + 1,
                low: base - 1,
                close: base + 0.3,
                volume: 100,
                closed: true
            )
        }
    }

    private func makeSnapshot(
        k1Open: Double = 1_700_000_000_000,
        symbol: String = "BTCUSDT",
        barCount: Int = 40
    ) -> AnalysisSnapshot {
        let bars = makeBars(count: barCount, k1Open: k1Open)
        let series = makeMarketSeries(
            providerID: "fake-provider",
            exchangeOrVenue: "BINANCE",
            sourceSymbol: symbol,
            timeframe: "15m"
        )
        let provenance = SnapshotProvenance.from(
            series: series,
            trustTier: .official,
            requestTimeUTC: Date(timeIntervalSince1970: 1_700_000_100)
        )
        return AnalysisSnapshot(
            series: series,
            closedBars: bars,
            provenance: provenance,
            k1OpenTimeUTCMs: k1Open
        )
    }

    private func makeRun(
        snapshot: AnalysisSnapshot,
        model: String = "model-a",
        id: AnalysisRunID = AnalysisRunID()
    ) -> AnalysisRun {
        var run = AnalysisRun(
            id: id,
            snapshot: snapshot,
            modelID: model,
            baseURL: "https://example.test/v1",
            decisionStance: "balanced",
            startedAtUTC: Date(timeIntervalSince1970: 1_700_000_200)
        )
        run.finish(.succeeded, at: Date(timeIntervalSince1970: 1_700_000_300))
        return run
    }

    private func strategy(model: String, stance: String = "balanced") -> StrategyVersion {
        StrategyVersion(
            modelID: model,
            baseURL: "https://example.test/v1",
            decisionStance: stance,
            promptBundleHash: PromptBundleIdentity.currentHash,
            materialRulesVersion: ProgramRuleVersions.materialRules,
            replayPolicyVersion: ProgramRuleVersions.replayPolicy
        )
    }

    private func makeBinding(symbol: String = "BTCUSDT") -> ConfirmedSeriesBinding {
        ConfirmedSeriesBinding(
            alias: symbol,
            timeframe: "15m",
            providerID: "fake-provider",
            providerTrustTier: .official,
            exchangeOrVenue: "BINANCE",
            sourceSymbol: symbol,
            session: MarketSessionDefaults.sessionRules(forExchange: "BINANCE"),
            priceAdjustmentPolicy: .rawAsTraded,
            confirmedAtUTC: Date(timeIntervalSince1970: 1_700_000_000)
        )
    }

    // MARK: 1 — Follow-up Event uses original snapshot (never refresh bars)

    func testFollowUpEventGroundedOnSourceSnapshotRejectsRefresh() throws {
        let source = makeSnapshot(k1Open: 1_700_000_000_000)
        let refreshed = makeSnapshot(k1Open: 1_700_000_900_000) // new K1 = different snapshot
        let runID = AnalysisRunID("run-source-1")

        let ok = try RunRelationshipService.makeFollowUpEventOnSourceSnapshot(
            sourceRunID: runID,
            sourceSnapshot: source,
            turnNumber: 1,
            userText: "这个止损依据是什么？",
            assistantText: "依据结构低点",
            now: Date(timeIntervalSince1970: 1_700_001_000)
        )
        XCTAssertEqual(ok.sourceRunID, runID)
        XCTAssertTrue(ok.snapshotIdentity.matches(AnalysisSnapshotIdentity(snapshot: source)))
        XCTAssertEqual(ok.userText, "这个止损依据是什么？")

        XCTAssertThrowsError(
            try RunRelationshipService.makeFollowUpEvent(
                sourceRunID: runID,
                sourceSnapshot: source,
                proposedSnapshot: refreshed,
                turnNumber: 2,
                userText: "用最新行情再看一眼"
            )
        ) { err in
            guard case RunRelationshipError.snapshotMismatch = err else {
                return XCTFail("expected snapshotMismatch, got \(err)")
            }
        }
    }

    func testFollowUpEventRejectsBarReplacementOnSameK1() throws {
        let source = makeSnapshot(k1Open: 1_700_000_000_000, barCount: 40)
        var tamperedBars = source.closedBars
        // Same K1 open time but different OHLC → different fingerprint.
        if var first = tamperedBars.first {
            first = KlineBar(
                seq: first.seq, tsOpen: first.tsOpen,
                open: first.open + 5, high: first.high + 5,
                low: first.low + 5, close: first.close + 5,
                volume: first.volume, closed: true
            )
            tamperedBars[0] = first
        }
        let tampered = AnalysisSnapshot(
            series: source.series,
            closedBars: tamperedBars,
            provenance: source.provenance,
            k1OpenTimeUTCMs: source.k1OpenTimeUTCMs
        )
        XCTAssertThrowsError(
            try RunRelationshipService.makeFollowUpEvent(
                sourceRunID: AnalysisRunID(),
                sourceSnapshot: source,
                proposedSnapshot: tampered,
                turnNumber: 1,
                userText: "q"
            )
        )
    }

    // MARK: 2 — Reanalysis Run with new snapshot + parent link

    func testReanalysisRunLinksParentAndUsesNewSnapshot() throws {
        let oldSnap = makeSnapshot(k1Open: 1_700_000_000_000)
        let newSnap = makeSnapshot(k1Open: 1_700_000_900_000)
        let parent = makeRun(snapshot: oldSnap, model: "model-a")
        let parentSV = strategy(model: "model-a")
        let childSV = strategy(model: "model-a")

        let made = try RunRelationshipService.makeReanalysisRun(
            parent: parent,
            parentStrategy: parentSV,
            newSnapshot: newSnap,
            childStrategy: childSV
        )
        XCTAssertEqual(made.link.kind, .reanalysis)
        XCTAssertEqual(made.link.parentRunID, parent.id)
        XCTAssertFalse(
            AnalysisSnapshotIdentity(snapshot: made.run.snapshot)
                .matches(AnalysisSnapshotIdentity(snapshot: parent.snapshot))
        )
        XCTAssertTrue(
            AnalysisSnapshotIdentity(snapshot: made.run.snapshot)
                .matches(AnalysisSnapshotIdentity(snapshot: newSnap))
        )
        XCTAssertNotEqual(made.run.id, parent.id)
    }

    func testReanalysisRejectsSameSnapshot() {
        let snap = makeSnapshot()
        let parent = makeRun(snapshot: snap)
        let sv = strategy(model: "model-a")
        XCTAssertThrowsError(
            try RunRelationshipService.makeReanalysisRun(
                parent: parent, parentStrategy: sv, newSnapshot: snap, childStrategy: sv
            )
        ) { err in
            guard case RunRelationshipError.reanalysisRequiresNewSnapshot = err else {
                return XCTFail("expected reanalysisRequiresNewSnapshot")
            }
        }
    }

    // MARK: 3 — Alternative-Model Run reuses old snapshot + independent Strategy Version

    func testAlternativeModelRunReusesSnapshotDifferentStrategy() throws {
        let snap = makeSnapshot()
        let parent = makeRun(snapshot: snap, model: "model-a")
        let parentSV = strategy(model: "model-a")
        let childSV = strategy(model: "model-b")

        let made = try RunRelationshipService.makeAlternativeModelRun(
            parent: parent,
            parentStrategy: parentSV,
            childStrategy: childSV
        )
        XCTAssertEqual(made.link.kind, .alternativeModel)
        XCTAssertEqual(made.link.parentRunID, parent.id)
        XCTAssertTrue(
            AnalysisSnapshotIdentity(snapshot: made.run.snapshot)
                .matches(AnalysisSnapshotIdentity(snapshot: parent.snapshot))
        )
        // Exact same bar fingerprint
        XCTAssertEqual(
            AnalysisSnapshotIdentity(snapshot: made.run.snapshot).barsFingerprint,
            AnalysisSnapshotIdentity(snapshot: parent.snapshot).barsFingerprint
        )
        XCTAssertEqual(made.run.modelID, "model-b")
        XCTAssertNotEqual(made.link.parentStrategyVersion.identityKey, made.link.childStrategyVersion.identityKey)
        XCTAssertNotEqual(made.run.id, parent.id)
    }

    func testAlternativeModelRequiresDifferentStrategy() {
        let snap = makeSnapshot()
        let parent = makeRun(snapshot: snap, model: "model-a")
        let sv = strategy(model: "model-a")
        XCTAssertThrowsError(
            try RunRelationshipService.makeAlternativeModelRun(
                parent: parent, parentStrategy: sv, childStrategy: sv
            )
        )
    }

    // MARK: 4 — Model Comparison side-by-side, no vote/merge

    func testModelComparisonSideBySideNoConsensusPlan() throws {
        let snap = makeSnapshot()
        var runA = makeRun(snapshot: snap, model: "model-a", id: AnalysisRunID("aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa"))
        var runB = makeRun(snapshot: snap, model: "model-b", id: AnalysisRunID("bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb"))
        runA.finish(.succeeded)
        runB.finish(.succeeded)

        let stage2A: JSONValue = .object([
            "decision": .object([
                "order_type": .string("限价单"),
                "order_direction": .string("做多"),
                "entry_price": .number(100),
                "stop_loss_price": .number(99),
                "take_profit_price": .number(102),
                "take_profit_price_2": .number(103),
                "reasoning": .string("A bullish"),
            ]),
            "forecast_conflict": .object([
                "kind": .string("forecast_conflict"),
                "plan_direction": .string("做多"),
                "cycle_forecast_direction": .string("bearish"),
                "note": .string("预测与方案方向不一致"),
            ]),
        ])
        let stage2B: JSONValue = .object([
            "decision": .object([
                "order_type": .string("不下单"),
                "order_direction": .null,
                "reasoning": .string("B no plan"),
            ]),
        ])
        let stage1: JSONValue = .object([
            "cycle_position": .string("trading_range"),
            "direction": .string("neutral"),
            "gate_result": .string("wait"),
        ])

        let vA = ModelComparisonService.runView(
            run: runA, strategyVersion: strategy(model: "model-a"),
            stage1: stage1, stage2: stage2A
        )
        let vB = ModelComparisonService.runView(
            run: runB, strategyVersion: strategy(model: "model-b"),
            stage1: stage1, stage2: stage2B
        )
        let result = try ModelComparisonService.compare(runs: [vA, vB])

        XCTAssertEqual(result.runs.count, 2)
        XCTAssertFalse(result.synthesizesConsensusPlan)
        XCTAssertFalse(result.hasConsensusPlan)
        XCTAssertEqual(result.referencePlans.count, 2)
        XCTAssertTrue(result.differences.contains { $0.field == "order_type" })
        XCTAssertTrue(result.agreements.contains { $0.field == "cycle_position" })
        XCTAssertEqual(result.forecastConflicts.count, 1)
        XCTAssertEqual(result.forecastConflicts[0].runID, runA.id)
        XCTAssertEqual(result.forecastConflicts[0].conflict.planDirection, "做多")

        // Explicit rejection of consensus synthesis
        XCTAssertThrowsError(try ModelComparisonService.synthesizeConsensusPlan(from: result)) { err in
            guard case ModelComparisonError.consensusPlanForbidden = err else {
                return XCTFail("expected consensusPlanForbidden")
            }
        }
    }

    func testModelComparisonRejectsDifferentSnapshots() {
        let runA = makeRun(snapshot: makeSnapshot(k1Open: 1_700_000_000_000), model: "model-a")
        let runB = makeRun(snapshot: makeSnapshot(k1Open: 1_700_000_900_000), model: "model-b")
        let views = [
            ModelComparisonService.runView(run: runA, strategyVersion: strategy(model: "model-a")),
            ModelComparisonService.runView(run: runB, strategyVersion: strategy(model: "model-b")),
        ]
        XCTAssertThrowsError(try ModelComparisonService.compare(runs: views)) { error in
            guard case ModelComparisonError.snapshotsDiffer = error else {
                return XCTFail("expected snapshotsDiffer, got \(error)")
            }
        }
    }

    // MARK: 5 — No automatic model failover inside one Analysis Run

    func testNoModelFailoverInsideActiveRun() {
        let snap = makeSnapshot()
        var run = AnalysisRun(
            id: AnalysisRunID(),
            snapshot: snap,
            modelID: "model-a",
            baseURL: "https://example.test/v1",
            decisionStance: "balanced",
            startedAtUTC: Date()
        )
        // Still running (no terminal status)
        XCTAssertFalse(run.isTerminal)
        let active = strategy(model: "model-a")
        let proposed = strategy(model: "model-b")
        XCTAssertThrowsError(
            try RunRelationshipService.assertNoModelFailover(
                activeRun: run, activeStrategy: active, proposedStrategy: proposed
            )
        ) { err in
            guard case RunRelationshipError.modelFailoverForbidden = err else {
                return XCTFail("expected modelFailoverForbidden")
            }
        }
        // After terminal, assert is a no-op (recovery is a separate Alternative-Model Run).
        run.finish(.failed)
        XCTAssertNoThrow(
            try RunRelationshipService.assertNoModelFailover(
                activeRun: run, activeStrategy: active, proposedStrategy: proposed
            )
        )
    }

    func testClassifySubmissionAlternativeVsReanalysis() {
        let oldSnap = makeSnapshot(k1Open: 1_700_000_000_000)
        let newSnap = makeSnapshot(k1Open: 1_700_000_900_000)
        let parent = makeRun(snapshot: oldSnap, model: "model-a")
        let svA = strategy(model: "model-a")
        let svB = strategy(model: "model-b")

        XCTAssertEqual(
            RunRelationshipService.classifySubmission(
                priorRun: parent, priorStrategy: svA, newSnapshot: newSnap, newStrategy: svA
            ),
            .reanalysis
        )
        XCTAssertEqual(
            RunRelationshipService.classifySubmission(
                priorRun: parent, priorStrategy: svA, newSnapshot: oldSnap, newStrategy: svB
            ),
            .alternativeModel
        )
        XCTAssertNil(
            RunRelationshipService.classifySubmission(
                priorRun: parent, priorStrategy: svA, newSnapshot: oldSnap, newStrategy: svA
            )
        )
    }

    // MARK: 6–12 — Tracking Session lifecycle

    func testContinuousTrackingDefaultOff() {
        let controller = TrackingSessionController()
        XCTAssertFalse(controller.isEnabled)
        XCTAssertNil(controller.session)
        XCTAssertTrue(controller.statusDisplayLine.contains("关闭") || controller.statusDisplayLine.contains("默认"))
    }

    func testTrackingSessionRequiresBindingMaxRunsAndTokenBudget() throws {
        var controller = TrackingSessionController()
        let binding = makeBinding()
        let budget = try TrackingBudget(maxRunCount: 5, tokenBudget: 10_000)
        try controller.start(binding: binding, budget: budget)
        XCTAssertEqual(controller.session?.status, .active)
        XCTAssertEqual(controller.session?.seriesIdentityKey, binding.marketSeries.identityKey)
        XCTAssertEqual(controller.session?.budget.maxRunCount, 5)
        XCTAssertEqual(controller.session?.budget.tokenBudget, 10_000)
        XCTAssertNil(controller.session?.budget.estimatedCostCap)
        XCTAssertNil(controller.session?.budget.priceTable)
        XCTAssertFalse(controller.session?.displaysEstimatedCost ?? true)
        XCTAssertFalse(controller.canStartRun(bindingSeriesIdentityKey: nil))
        XCTAssertFalse(controller.canStartRun(bindingSeriesIdentityKey: "different-series"))
        XCTAssertTrue(controller.canStartRun(bindingSeriesIdentityKey: binding.marketSeries.identityKey))
    }

    func testTrackingResumeRequiresCurrentConfirmedBinding() throws {
        var controller = TrackingSessionController()
        let binding = makeBinding()
        try controller.start(
            binding: binding,
            budget: try TrackingBudget(maxRunCount: 5, tokenBudget: 10_000)
        )
        controller.pause(reason: .userPaused)

        XCTAssertThrowsError(try controller.resume(bindingSeriesIdentityKey: nil))
        XCTAssertThrowsError(try controller.resume(bindingSeriesIdentityKey: "different-series"))
        XCTAssertNoThrow(
            try controller.resume(bindingSeriesIdentityKey: binding.marketSeries.identityKey)
        )
    }

    func testStrategyVersionUsesContentHashAndReplayPolicyV1() {
        XCTAssertEqual(PromptBundleIdentity.currentHash.count, 64)
        XCTAssertTrue(PromptBundleIdentity.currentHash.allSatisfy { $0.isHexDigit })
        XCTAssertEqual(ProgramRuleVersions.replayPolicy, ReplayPolicyVersion.v1.rawValue)
        XCTAssertFalse(strategy(model: "model-a").identityKey.contains("pending"))
    }

    func testStrategyVersionSeparatesEveryPromptCompositionToggle() {
        let baseline = AppSettings()
        let baselineVersion = StrategyVersion.from(settings: baseline)

        var patternBriefs = baseline
        patternBriefs.prompt.stage1InjectPatternBriefs.toggle()
        var fullLibrary = baseline
        fullLibrary.prompt.stage2LoadFullStrategyLibrary.toggle()
        var nextBar = baseline
        nextBar.general.enableNextBarPrediction.toggle()

        XCTAssertNotEqual(
            StrategyVersion.from(settings: patternBriefs).identityKey,
            baselineVersion.identityKey
        )
        XCTAssertNotEqual(
            StrategyVersion.from(settings: fullLibrary).identityKey,
            baselineVersion.identityKey
        )
        XCTAssertNotEqual(
            StrategyVersion.from(settings: nextBar).identityKey,
            baselineVersion.identityKey
        )
    }

    func testCostCapOnlyWithPriceTable() {
        XCTAssertThrowsError(
            try TrackingBudget(maxRunCount: 3, tokenBudget: 1000, estimatedCostCap: 1.5, priceTable: nil)
        ) { err in
            guard case TrackingSessionError.costCapRequiresPriceTable = err else {
                return XCTFail("expected costCapRequiresPriceTable")
            }
        }
        let table = TokenPriceTable(promptPerMillion: 1.0, completionPerMillion: 2.0)
        XCTAssertNoThrow(
            try TrackingBudget(maxRunCount: 3, tokenBudget: 1000, estimatedCostCap: 1.5, priceTable: table)
        )
        // Without price table, cost is not displayed.
        let noPrice = try! TrackingBudget(maxRunCount: 3, tokenBudget: 1000)
        XCTAssertNil(noPrice.estimatedCostCap)
        XCTAssertNil(noPrice.priceTable)
    }

    func testTrackingStatusLineExposesRunsTokensOptionalCostNextBarPause() throws {
        var controller = TrackingSessionController()
        // Modest prices so a small usage stays under the cost cap for the "active" line check.
        let table = TokenPriceTable(promptPerMillion: 1.0, completionPerMillion: 2.0)
        let budget = try TrackingBudget(
            maxRunCount: 10,
            tokenBudget: 100_000,
            estimatedCostCap: 50,
            priceTable: table
        )
        try controller.start(binding: makeBinding(), budget: budget)
        controller.setNextTriggerBar(openTimeUTCMs: 1_700_001_000_000)
        let lineBeforeRun = controller.statusDisplayLine
        XCTAssertTrue(lineBeforeRun.contains("1700001000000") || lineBeforeRun.contains("下次触发"), lineBeforeRun)

        let usage = AIUsage(promptTokens: 100, cachedPromptTokens: 0, completionTokens: 50, totalTokens: 150)
        controller.recordCompletedRun(usage: usage, validationFailed: false)
        let line = controller.statusDisplayLine
        XCTAssertTrue(line.contains("1/10"), line)
        XCTAssertTrue(line.contains("150") || line.contains("token"), line)
        XCTAssertTrue(line.contains("成本") || line.contains("≈"), line)
        XCTAssertEqual(controller.session?.status, .active)

        controller.pause(reason: .providerRateLimit)
        let paused = controller.statusDisplayLine
        XCTAssertTrue(paused.contains("暂停") || paused.contains("Rate-Limit"), paused)
        XCTAssertEqual(controller.session?.pauseReason, .providerRateLimit)
    }

    func testBudgetExhaustionPausesSession() throws {
        var controller = TrackingSessionController()
        let budget = try TrackingBudget(maxRunCount: 2, tokenBudget: 1_000_000)
        try controller.start(binding: makeBinding(), budget: budget)
        let usage = AIUsage(promptTokens: 10, cachedPromptTokens: 0, completionTokens: 5, totalTokens: 15)
        controller.recordCompletedRun(usage: usage, validationFailed: false)
        XCTAssertEqual(controller.session?.status, .active)
        controller.recordCompletedRun(usage: usage, validationFailed: false)
        XCTAssertEqual(controller.session?.status, .paused)
        XCTAssertEqual(controller.session?.pauseReason, .budgetExhaustedRuns)
        XCTAssertFalse(controller.canStartRun(bindingSeriesIdentityKey: controller.session?.seriesIdentityKey))
    }

    func testTokenBudgetExhaustionPausesSession() throws {
        var controller = TrackingSessionController()
        let budget = try TrackingBudget(maxRunCount: 100, tokenBudget: 100)
        try controller.start(binding: makeBinding(), budget: budget)
        let usage = AIUsage(promptTokens: 80, cachedPromptTokens: 0, completionTokens: 30, totalTokens: 110)
        controller.recordCompletedRun(usage: usage, validationFailed: false)
        XCTAssertEqual(controller.session?.status, .paused)
        XCTAssertEqual(controller.session?.pauseReason, .budgetExhaustedTokens)
    }

    func testConsecutiveValidationFailuresPauseSession() throws {
        var controller = TrackingSessionController()
        try controller.start(
            binding: makeBinding(),
            budget: try TrackingBudget(maxRunCount: 50, tokenBudget: 1_000_000)
        )
        let usage = AIUsage(promptTokens: 1, cachedPromptTokens: 0, completionTokens: 1, totalTokens: 2)
        controller.recordCompletedRun(usage: usage, validationFailed: true)
        XCTAssertEqual(controller.session?.status, .active)
        controller.recordCompletedRun(usage: usage, validationFailed: true)
        XCTAssertEqual(controller.session?.status, .paused)
        XCTAssertEqual(controller.session?.pauseReason, .consecutiveValidationFailures)
    }

    func testRateLimitAndBindingFaultPauseSession() throws {
        var controller = TrackingSessionController()
        try controller.start(
            binding: makeBinding(),
            budget: try TrackingBudget(maxRunCount: 50, tokenBudget: 1_000_000)
        )
        controller.noteProviderRateLimit()
        XCTAssertEqual(controller.session?.status, .paused)
        XCTAssertEqual(controller.session?.pauseReason, .providerRateLimit)

        // Restart a fresh session for binding fault path.
        controller = TrackingSessionController()
        try controller.start(
            binding: makeBinding(),
            budget: try TrackingBudget(maxRunCount: 50, tokenBudget: 1_000_000)
        )
        controller.noteBindingFault()
        XCTAssertEqual(controller.session?.status, .paused)
        XCTAssertEqual(controller.session?.pauseReason, .bindingFault)
    }

    // MARK: 11 — App restart never auto-resumes

    func testApplicationRestartNeverAutoResumesTrackingSession() throws {
        var controller = TrackingSessionController()
        try controller.start(
            binding: makeBinding(),
            budget: try TrackingBudget(maxRunCount: 10, tokenBudget: 50_000)
        )
        XCTAssertEqual(controller.session?.status, .active)
        let persisted = controller.persistedState()
        XCTAssertNotNil(persisted)

        // Simulate cold start: restore then apply restart policy.
        var restored = TrackingSessionController()
        restored.restorePersisted(persisted)
        XCTAssertEqual(restored.session?.status, .paused)
        XCTAssertEqual(restored.session?.pauseReason, .applicationRestart)
        XCTAssertTrue(restored.session?.restoredFromDisk == true)
        XCTAssertNil(restored.session?.nextTriggerBarOpenTimeUTCMs)
        XCTAssertFalse(restored.canStartRun(bindingSeriesIdentityKey: restored.session?.seriesIdentityKey))

        // Explicit user resume is required.
        try restored.resume(bindingSeriesIdentityKey: restored.session?.seriesIdentityKey)
        XCTAssertEqual(restored.session?.status, .active)
        XCTAssertNil(restored.session?.pauseReason)
    }

    // MARK: 12 — Missed runs are not backfilled

    func testMissedRunsDuringPauseAreNotBackfilled() throws {
        var controller = TrackingSessionController()
        try controller.start(
            binding: makeBinding(),
            budget: try TrackingBudget(maxRunCount: 10, tokenBudget: 50_000)
        )
        controller.setNextTriggerBar(openTimeUTCMs: 1_111)
        controller.pause(reason: .providerRateLimit)
        // Bars close while paused.
        controller.noteMissedTriggerBar(openTimeUTCMs: 1_111)
        controller.noteMissedTriggerBar(openTimeUTCMs: 2_222)
        XCTAssertEqual(controller.session?.missedTriggerBarOpenTimesUTCMs.count, 2)
        // Still cannot schedule; no automatic catch-up of missed bars.
        XCTAssertFalse(controller.canStartRun(bindingSeriesIdentityKey: controller.session?.seriesIdentityKey))
        try controller.resume(bindingSeriesIdentityKey: controller.session?.seriesIdentityKey)
        // After resume, missed bars remain recorded but are not scheduled as next trigger.
        XCTAssertEqual(controller.session?.missedTriggerBarOpenTimesUTCMs.count, 2)
        XCTAssertNil(controller.session?.nextTriggerBarOpenTimeUTCMs)
        // User must wait for a *new* trigger bar — missed ones are evidence only.
        XCTAssertFalse(controller.session?.missedTriggerBarOpenTimesUTCMs.isEmpty ?? true)
    }

    // MARK: 13 — Reanalysis preserves old runs and Follow-up Events

    func testReanalysisPreservesArchiveEvidence() throws {
        let oldSnap = makeSnapshot(k1Open: 1_700_000_000_000)
        let newSnap = makeSnapshot(k1Open: 1_700_000_900_000)
        let parent = makeRun(snapshot: oldSnap, model: "model-a", id: AnalysisRunID("parent-run-id-0001"))
        let parentSV = strategy(model: "model-a")

        var archive = AnalysisRunArchive()
        let followUp = try RunRelationshipService.makeFollowUpEventOnSourceSnapshot(
            sourceRunID: parent.id,
            sourceSnapshot: oldSnap,
            turnNumber: 1,
            userText: "解释止损",
            assistantText: "结构低点"
        )
        archive.append(AnalysisRunArchive.Entry(
            run: parent,
            strategyVersion: parentSV,
            link: nil,
            followUpEvents: [followUp],
            stage1Diagnosis: nil,
            stage2Decision: nil,
            recordURL: nil
        ))

        let made = try RunRelationshipService.makeReanalysisRun(
            parent: parent,
            parentStrategy: parentSV,
            newSnapshot: newSnap,
            childStrategy: parentSV
        )
        archive.append(AnalysisRunArchive.Entry(
            run: made.run,
            strategyVersion: parentSV,
            link: made.link,
            followUpEvents: [],
            stage1Diagnosis: nil,
            stage2Decision: nil,
            recordURL: nil
        ))

        XCTAssertEqual(archive.count, 2)
        XCTAssertEqual(archive.allFollowUpEvents.count, 1)
        XCTAssertEqual(archive.entry(for: parent.id)?.followUpEvents.count, 1)
        XCTAssertEqual(archive.entry(for: made.run.id)?.link?.kind, .reanalysis)
        // Parent follow-up still present after reanalysis archive append.
        XCTAssertEqual(archive.allFollowUpEvents.first?.userText, "解释止损")
    }

    func testRunArchiveSurvivesRestartWithLinksFollowUpsAndComparisonInputs() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("financeagent-run-archive-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let archiveURL = directory.appendingPathComponent("archive.json")
        let traceURL = directory.appendingPathComponent("trace.json")

        let snapshot = makeSnapshot()
        let parent = makeRun(
            snapshot: snapshot,
            model: "model-a",
            id: AnalysisRunID("persisted-parent")
        )
        let parentStrategy = strategy(model: "model-a")
        let childStrategy = strategy(model: "model-b")
        let made = try RunRelationshipService.makeAlternativeModelRun(
            parent: parent,
            parentStrategy: parentStrategy,
            childStrategy: childStrategy,
            runID: AnalysisRunID("persisted-child")
        )
        let followUp = try RunRelationshipService.makeFollowUpEventOnSourceSnapshot(
            sourceRunID: parent.id,
            sourceSnapshot: snapshot,
            turnNumber: 1,
            userText: "重启后仍需保留",
            assistantText: "已保留"
        )
        let stage1: JSONValue = .object(["direction": .string("bullish")])
        let stage2: JSONValue = .object([
            "decision": .object(["order_type": .string("不下单")]),
        ])

        var archive = AnalysisRunArchive()
        archive.append(AnalysisRunArchive.Entry(
            run: parent,
            strategyVersion: parentStrategy,
            link: nil,
            followUpEvents: [followUp],
            stage1Diagnosis: stage1,
            stage2Decision: stage2,
            recordURL: traceURL
        ))
        archive.append(AnalysisRunArchive.Entry(
            run: made.run,
            strategyVersion: childStrategy,
            link: made.link,
            followUpEvents: [],
            stage1Diagnosis: stage1,
            stage2Decision: stage2,
            recordURL: traceURL
        ))

        AnalysisRunArchiveStore.save(archive, to: archiveURL)
        let restored = AnalysisRunArchiveStore.load(from: archiveURL)

        XCTAssertEqual(restored.count, 2)
        XCTAssertEqual(restored.allFollowUpEvents, [followUp])
        XCTAssertEqual(restored.entry(for: made.run.id)?.link, made.link)
        XCTAssertEqual(restored.entry(for: parent.id)?.stage1Diagnosis, stage1)
        XCTAssertEqual(restored.entry(for: parent.id)?.stage2Decision, stage2)
        XCTAssertEqual(restored.entry(for: parent.id)?.recordURL, traceURL)

        let views = restored.entries.map {
            ModelComparisonService.runView(
                run: $0.run,
                strategyVersion: $0.strategyVersion,
                stage1: $0.stage1Diagnosis,
                stage2: $0.stage2Decision
            )
        }
        XCTAssertNoThrow(try ModelComparisonService.compare(runs: views))
    }

    // MARK: FreeChatSession grounding (old-snapshot follow-up path)

    func testFreeChatSessionFrozenSnapshotIdentity() async throws {
        let snap = makeSnapshot()
        let runID = AnalysisRunID("freechat-run")
        let record: JSONValue = .object([
            "meta": .object([
                "run_id": .string(runID.value),
                "symbol": .string("BTCUSDT"),
                "timeframe": .string("15m"),
                "bar_count": .number(40),
                "decision_stance": .string("balanced"),
                "model": .string("fake-model"),
                "ai_provider": .object(["model": .string("fake-model")]),
            ]),
            "stage1_diagnosis": .object([:]),
            "stage2_decision": .object([
                "decision": .object([
                    "order_type": .string("不下单"),
                    "reasoning": .string("test"),
                ]),
            ]),
        ])
        var settings = AppSettings()
        settings.provider.apiKey = "sk-test"
        settings.provider.model = "fake-model"
        settings.provider.baseURL = "https://example.test/v1"

        let session = FreeChatSession(
            record: record,
            sourceSnapshot: snap,
            settings: settings,
            sourceRunID: runID
        )
        let identity = await session.frozenSnapshotIdentity
        XCTAssertTrue(identity.matches(AnalysisSnapshotIdentity(snapshot: snap)))
        let frozen = await session.frozenSnapshot
        XCTAssertEqual(frozen.k1OpenTimeUTCMs, snap.k1OpenTimeUTCMs)
        XCTAssertEqual(frozen.closedBars.count, snap.closedBars.count)
        // Fingerprint must match original — bars not replaced.
        XCTAssertEqual(
            AnalysisSnapshotIdentity(snapshot: frozen).barsFingerprint,
            AnalysisSnapshotIdentity(snapshot: snap).barsFingerprint
        )
    }

    // MARK: Budget invalid inputs

    func testTrackingBudgetRejectsNonPositiveLimits() {
        XCTAssertThrowsError(try TrackingBudget(maxRunCount: 0, tokenBudget: 100))
        XCTAssertThrowsError(try TrackingBudget(maxRunCount: 1, tokenBudget: 0))
    }

    // MARK: Strategy Version identity

    func testStrategyVersionDiffersByModel() {
        let a = strategy(model: "a")
        let b = strategy(model: "b")
        XCTAssertNotEqual(a.identityKey, b.identityKey)
        XCTAssertEqual(a.identityKey, strategy(model: "a").identityKey)
    }

    // MARK: 14 — TrackingSessionController.observe pause policy (ticket 08)

    private func healthyObservation(for binding: ConfirmedSeriesBinding) -> TrackingObservation {
        TrackingObservation(
            activeSeriesIdentityKey: binding.marketSeries.identityKey,
            isRateLimitPaused: false,
            bindingFaultMessage: nil,
            hasConfirmedBinding: true
        )
    }

    private func startActiveController(
        maxRuns: Int = 10,
        tokenBudget: Int = 50_000
    ) throws -> (TrackingSessionController, ConfirmedSeriesBinding) {
        var controller = TrackingSessionController()
        let binding = makeBinding()
        try controller.start(
            binding: binding,
            budget: try TrackingBudget(maxRunCount: maxRuns, tokenBudget: tokenBudget)
        )
        return (controller, binding)
    }

    func testObserveRateLimitPausesActiveSessionWithEffect() throws {
        var (controller, binding) = try startActiveController()
        controller.setNextTriggerBar(openTimeUTCMs: 9_001)

        let effect = controller.observe(
            TrackingObservation(
                activeSeriesIdentityKey: binding.marketSeries.identityKey,
                isRateLimitPaused: true,
                bindingFaultMessage: nil,
                hasConfirmedBinding: true
            )
        )

        XCTAssertTrue(effect.didPause)
        XCTAssertEqual(effect.pauseReason, .providerRateLimit)
        XCTAssertTrue(effect.shouldCancelPendingWait)
        XCTAssertTrue(effect.shouldPersistSession)
        XCTAssertFalse(effect.keepAnalysisFlag)
        XCTAssertFalse(effect.statusLine.isEmpty)
        XCTAssertEqual(controller.session?.status, .paused)
        XCTAssertEqual(controller.session?.pauseReason, .providerRateLimit)
        XCTAssertEqual(controller.session?.missedTriggerBarOpenTimesUTCMs, [9_001])
        XCTAssertNil(controller.session?.nextTriggerBarOpenTimeUTCMs)
        XCTAssertFalse(effect.keepAnalysisFlag)
        XCTAssertEqual(effect.keepAnalysisFlag, controller.session?.status == .active)
    }

    func testObserveBindingFaultPausesActiveSession() throws {
        var (controller, binding) = try startActiveController()

        let effect = controller.observe(
            TrackingObservation(
                activeSeriesIdentityKey: binding.marketSeries.identityKey,
                isRateLimitPaused: false,
                bindingFaultMessage: "Series Binding 凭据失效",
                hasConfirmedBinding: true
            )
        )

        XCTAssertTrue(effect.didPause)
        XCTAssertEqual(effect.pauseReason, .bindingFault)
        XCTAssertTrue(effect.shouldCancelPendingWait)
        XCTAssertTrue(effect.shouldPersistSession)
        XCTAssertFalse(effect.keepAnalysisFlag)
        XCTAssertEqual(controller.session?.status, .paused)
        XCTAssertEqual(controller.session?.pauseReason, .bindingFault)
    }

    func testObserveBindingIdentityMismatchPausesAndRecordsMissedTrigger() throws {
        var (controller, _) = try startActiveController()
        controller.setNextTriggerBar(openTimeUTCMs: 7_777)

        let effect = controller.observe(
            TrackingObservation(
                activeSeriesIdentityKey: "different-series-identity",
                isRateLimitPaused: false,
                bindingFaultMessage: nil,
                hasConfirmedBinding: true
            )
        )

        XCTAssertTrue(effect.didPause)
        XCTAssertEqual(effect.pauseReason, .bindingFault)
        XCTAssertEqual(controller.session?.missedTriggerBarOpenTimesUTCMs, [7_777])
        XCTAssertNil(controller.session?.nextTriggerBarOpenTimeUTCMs)
        // Resume must not re-run the missed bar.
        try controller.resume(bindingSeriesIdentityKey: controller.session?.seriesIdentityKey)
        XCTAssertEqual(controller.session?.status, .active)
        XCTAssertEqual(controller.session?.missedTriggerBarOpenTimesUTCMs, [7_777])
        XCTAssertNil(controller.session?.nextTriggerBarOpenTimeUTCMs)
        XCTAssertFalse(controller.session?.missedTriggerBarOpenTimesUTCMs.isEmpty ?? true)
    }

    func testObservePausedSessionIsIdempotentNoRepeatMissOrPersist() throws {
        var (controller, binding) = try startActiveController()
        controller.setNextTriggerBar(openTimeUTCMs: 5_555)

        let first = controller.observe(
            TrackingObservation(
                activeSeriesIdentityKey: binding.marketSeries.identityKey,
                isRateLimitPaused: true,
                bindingFaultMessage: nil,
                hasConfirmedBinding: true
            )
        )
        XCTAssertTrue(first.didPause)
        XCTAssertTrue(first.shouldPersistSession)
        XCTAssertEqual(controller.session?.missedTriggerBarOpenTimesUTCMs.count, 1)
        let missedAfterFirst = controller.session?.missedTriggerBarOpenTimesUTCMs

        let second = controller.observe(
            TrackingObservation(
                activeSeriesIdentityKey: binding.marketSeries.identityKey,
                isRateLimitPaused: true,
                bindingFaultMessage: nil,
                hasConfirmedBinding: true
            )
        )
        XCTAssertFalse(second.didPause)
        XCTAssertFalse(second.shouldPersistSession)
        XCTAssertFalse(second.shouldCancelPendingWait)
        XCTAssertEqual(controller.session?.missedTriggerBarOpenTimesUTCMs, missedAfterFirst)
        XCTAssertEqual(second.keepAnalysisFlag, false)
    }

    func testObserveFaultClearDoesNotAutoResumeOnlyExplicitResumeWorks() throws {
        var (controller, binding) = try startActiveController()
        _ = controller.observe(
            TrackingObservation(
                activeSeriesIdentityKey: binding.marketSeries.identityKey,
                isRateLimitPaused: true,
                bindingFaultMessage: nil,
                hasConfirmedBinding: true
            )
        )
        XCTAssertEqual(controller.session?.status, .paused)

        // Healthy observation must not resume (ADR-0033).
        let cleared = controller.observe(healthyObservation(for: binding))
        XCTAssertFalse(cleared.didPause)
        XCTAssertFalse(cleared.shouldPersistSession)
        XCTAssertEqual(controller.session?.status, .paused)
        XCTAssertEqual(controller.session?.pauseReason, .providerRateLimit)
        XCTAssertFalse(controller.canStartRun(bindingSeriesIdentityKey: binding.marketSeries.identityKey))

        let resumeEffect = try controller.resume(bindingSeriesIdentityKey: binding.marketSeries.identityKey)
        XCTAssertEqual(controller.session?.status, .active)
        XCTAssertTrue(resumeEffect.keepAnalysisFlag)
        XCTAssertTrue(resumeEffect.shouldPersistSession)
        XCTAssertNil(resumeEffect.pauseReason)
    }

    func testObserveHealthyActiveSessionProducesNoEffect() throws {
        var (controller, binding) = try startActiveController()
        controller.setNextTriggerBar(openTimeUTCMs: 3_333)

        let effect = controller.observe(healthyObservation(for: binding))
        XCTAssertFalse(effect.didPause)
        XCTAssertNil(effect.pauseReason)
        XCTAssertFalse(effect.shouldCancelPendingWait)
        XCTAssertFalse(effect.shouldPersistSession)
        XCTAssertTrue(effect.keepAnalysisFlag)
        XCTAssertEqual(controller.session?.status, .active)
        XCTAssertEqual(controller.session?.nextTriggerBarOpenTimeUTCMs, 3_333)
    }

    func testObserveWithoutSessionProducesNoEffect() {
        var controller = TrackingSessionController()
        let effect = controller.observe(
            TrackingObservation(
                activeSeriesIdentityKey: "any",
                isRateLimitPaused: true,
                bindingFaultMessage: "fault",
                hasConfirmedBinding: false
            )
        )
        XCTAssertFalse(effect.didPause)
        XCTAssertFalse(effect.shouldPersistSession)
        XCTAssertFalse(effect.shouldCancelPendingWait)
        XCTAssertFalse(effect.keepAnalysisFlag)
        XCTAssertNil(controller.session)
    }

    func testBudgetExhaustionAndRateLimitEffectsShareShape() throws {
        // Rate-limit observe path.
        var (rateController, binding) = try startActiveController()
        rateController.setNextTriggerBar(openTimeUTCMs: 1_000)
        let rateEffect = rateController.observe(
            TrackingObservation(
                activeSeriesIdentityKey: binding.marketSeries.identityKey,
                isRateLimitPaused: true,
                bindingFaultMessage: nil,
                hasConfirmedBinding: true
            )
        )

        // Budget exhaustion path via recordCompletedRun.
        var (budgetController, _) = try startActiveController(maxRuns: 1, tokenBudget: 1_000_000)
        budgetController.setNextTriggerBar(openTimeUTCMs: 2_000)
        let usage = AIUsage(promptTokens: 10, cachedPromptTokens: 0, completionTokens: 5, totalTokens: 15)
        let budgetEffect = budgetController.recordCompletedRun(usage: usage, validationFailed: false)

        XCTAssertTrue(rateEffect.didPause)
        XCTAssertTrue(budgetEffect.didPause)
        XCTAssertEqual(rateEffect.pauseReason, .providerRateLimit)
        XCTAssertEqual(budgetEffect.pauseReason, .budgetExhaustedRuns)
        // Same shape: cancel wait, persist, toggle off, non-empty status.
        XCTAssertEqual(rateEffect.shouldCancelPendingWait, budgetEffect.shouldCancelPendingWait)
        XCTAssertEqual(rateEffect.shouldPersistSession, budgetEffect.shouldPersistSession)
        XCTAssertEqual(rateEffect.keepAnalysisFlag, budgetEffect.keepAnalysisFlag)
        XCTAssertTrue(rateEffect.shouldCancelPendingWait)
        XCTAssertTrue(rateEffect.shouldPersistSession)
        XCTAssertFalse(rateEffect.keepAnalysisFlag)
        XCTAssertFalse(rateEffect.statusLine.isEmpty)
        XCTAssertFalse(budgetEffect.statusLine.isEmpty)
        // Both recorded the pending trigger bar as missed and cleared next trigger.
        XCTAssertEqual(rateController.session?.missedTriggerBarOpenTimesUTCMs, [1_000])
        XCTAssertEqual(budgetController.session?.missedTriggerBarOpenTimesUTCMs, [2_000])
    }

    func testObservePriorityBindingMismatchOverRateLimitAndFault() throws {
        var (controller, _) = try startActiveController()
        // Mismatch wins even when rate-limit and fault are also present.
        let effect = controller.observe(
            TrackingObservation(
                activeSeriesIdentityKey: "other-key",
                isRateLimitPaused: true,
                bindingFaultMessage: "also broken",
                hasConfirmedBinding: true
            )
        )
        XCTAssertEqual(effect.pauseReason, .bindingFault)

        var (rateWins, binding) = try startActiveController()
        let rateEffect = rateWins.observe(
            TrackingObservation(
                activeSeriesIdentityKey: binding.marketSeries.identityKey,
                isRateLimitPaused: true,
                bindingFaultMessage: "also broken",
                hasConfirmedBinding: true
            )
        )
        XCTAssertEqual(rateEffect.pauseReason, .providerRateLimit)
    }

    func testKeepAnalysisFlagMirrorsRunnableStateOnly() throws {
        var (controller, binding) = try startActiveController()
        let activeEffect = controller.observe(healthyObservation(for: binding))
        XCTAssertTrue(activeEffect.keepAnalysisFlag)
        XCTAssertEqual(activeEffect.keepAnalysisFlag, controller.session?.status == .active)

        let pauseEffect = controller.observe(
            TrackingObservation(
                activeSeriesIdentityKey: binding.marketSeries.identityKey,
                isRateLimitPaused: true,
                bindingFaultMessage: nil,
                hasConfirmedBinding: true
            )
        )
        XCTAssertFalse(pauseEffect.keepAnalysisFlag)
        XCTAssertEqual(pauseEffect.keepAnalysisFlag, controller.session?.status == .active)

        let resumeEffect = try controller.resume(bindingSeriesIdentityKey: binding.marketSeries.identityKey)
        XCTAssertTrue(resumeEffect.keepAnalysisFlag)
        XCTAssertEqual(resumeEffect.keepAnalysisFlag, controller.session?.status == .active)
    }
}
