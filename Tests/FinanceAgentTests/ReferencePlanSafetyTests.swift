import XCTest
@testable import FinanceAgentCore

/// Ticket 05 — Reference Trading Plan contract, program safety, retries, expiry, Trader Plan.
final class ReferencePlanSafetyTests: XCTestCase {

    // MARK: - Fixtures

    private func makeBars(count: Int = 40) -> [KlineBar] {
        let step: Double = 900_000
        let end: Double = 1_700_000_000_000
        return (0..<count).map { i in
            let base = 100.0 + Double(i) * 0.1
            return KlineBar(
                seq: i + 1,
                tsOpen: end - Double(i) * step,
                open: base,
                high: base + 1,
                low: base - 1,
                close: base + 0.3,
                volume: 100,
                closed: true
            )
        }
    }

    private func makeFrame() -> KlineFrame {
        buildAnalysisFrame(
            barsRaw: makeBars(),
            n: 20,
            symbol: "BTCUSDT",
            timeframe: "15m"
        )!
    }

    private func makeSnapshot(k1Open: Double = 1_700_000_000_000) -> AnalysisSnapshot {
        var bars = makeBars()
        // Ensure newest closed bar open time matches k1Open for expiry tests.
        if var first = bars.first {
            first = KlineBar(
                seq: first.seq, tsOpen: k1Open, open: first.open, high: first.high,
                low: first.low, close: first.close, volume: first.volume, closed: true
            )
            bars[0] = first
        }
        let series = makeMarketSeries(
            providerID: "fake-provider",
            exchangeOrVenue: "BINANCE",
            sourceSymbol: "BTCUSDT",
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

    private func baseDecision(
        orderType: String,
        direction: String? = "做多",
        entry: Double? = 100,
        stop: Double? = 99,
        tp1: Double? = 102,
        tp2: Double? = 103,
        extra: [String: JSONValue] = [:]
    ) -> [String: JSONValue] {
        var d: [String: JSONValue] = [
            "order_type": .string(orderType),
            "order_direction": direction.map { .string($0) } ?? .null,
            "entry_price": entry.map { .number($0) } ?? .null,
            "stop_loss_price": stop.map { .number($0) } ?? .null,
            "take_profit_price": tp1.map { .number($0) } ?? .null,
            "take_profit_price_2": tp2.map { .number($0) } ?? .null,
            "reasoning": .string("fixture"),
            "diagnosis_confidence": .number(70),
            "diagnosis_confidence_reasoning": .string("ok"),
            "trade_confidence": .number(65),
            "trade_confidence_reasoning": .string("structure"),
            "key_factors": .array([.string("range")]),
            "watch_points": .array([.string("breakout")]),
            "risk_assessment": .string("medium"),
        ]
        for (k, v) in extra { d[k] = v }
        return d
    }

    private func stage2Object(
        decision: [String: JSONValue],
        terminalOutcome: String = "trade"
    ) -> JSONValue {
        .object([
            "decision": .object(decision),
            "diagnosis_summary": .object([
                "cycle_position": .string("trading_range"),
                "direction": .string("bullish"),
                "key_signals": .array([]),
            ]),
            "decision_trace": .array([
                .object([
                    "node_id": .string("10.3"),
                    "answer": .string(terminalOutcome == "trade" ? "是" : "否"),
                    "reason": .string("fixture"),
                ]),
            ]),
            "terminal": .object([
                "node_id": .string("11.2"),
                "outcome": .string(terminalOutcome),
                "label": .string("fixture"),
            ]),
            "next_bar_prediction": .object([
                "direction": .null, "probabilities": .null,
                "reasoning": .string("n/a"), "unpredictable": .bool(true),
            ]),
            "next_cycle_prediction": .object([
                "cycle": .null, "direction": .null, "probabilities": .null,
                "reasoning": .string("n/a"), "unpredictable": .bool(true),
            ]),
        ])
    }

    private func stage1JSON(gateResult: String = "proceed") -> String {
        """
        {
          "cycle_position": "trading_range",
          "direction": "neutral",
          "diagnosis_confidence": 55,
          "market_phase": "ranging",
          "detected_patterns": ["trading_range"],
          "key_signals": ["range_high_test"],
          "htf_context": "higher timeframe neutral",
          "entry_setup": "none",
          "strategy_files_needed": [],
          "bar_by_bar_summary": [
            {"bar":"K5","bar_type":"doji","role":"context","context_effect":"neutral"},
            {"bar":"K4","bar_type":"trend","role":"context","context_effect":"bullish"},
            {"bar":"K3","bar_type":"trend","role":"context","context_effect":"bearish"},
            {"bar":"K2","bar_type":"doji","role":"confirmation","context_effect":"neutral"},
            {"bar":"K1","bar_type":"trend","role":"signal","context_effect":"bullish"}
          ],
          "gate_trace": [],
          "gate_result": "\(gateResult)"
        }
        """
    }

    private func stage2JSONString(from value: JSONValue) -> String {
        value.serialized()
    }

    private func makeSettings(retryMax: Int = 2) -> AppSettings {
        var s = AppSettings()
        s.provider.apiKey = "sk-test-secret"
        s.provider.model = "fake-model"
        s.provider.baseURL = "https://example.test/v1"
        s.general.enableNextBarPrediction = false
        s.validation.retryEnabled = true
        s.validation.retryMax = retryMax
        s.validation.retryMaxSemantic = 1
        s.validation.retryStage2 = true
        return s
    }

    // MARK: - Allowed / prohibited plan types

    func testLimitPlanSurvivesSafetyGate() {
        let raw = stage2Object(decision: baseDecision(orderType: "限价单"))
        let result = ProgramSafetyGate.apply(stage2: raw)
        XCTAssertTrue(result.hasReferencePlan)
        XCTAssertNil(result.noPlanSource)
        XCTAssertEqual(result.stage2["decision"]["order_type"].stringValue, "限价单")
        XCTAssertEqual(result.stage2["decision"]["order_direction"].stringValue, "做多")
        XCTAssertEqual(result.stage2["decision"]["entry_price"].doubleValue, 100)
        XCTAssertEqual(result.stage2["decision"]["stop_loss_price"].doubleValue, 99)
        XCTAssertEqual(result.stage2["decision"]["take_profit_price"].doubleValue, 102)
    }

    func testBreakoutPlanSurvivesSafetyGate() {
        let raw = stage2Object(decision: baseDecision(orderType: "突破单", direction: "做空", entry: 99, stop: 101, tp1: 97, tp2: 96))
        let result = ProgramSafetyGate.apply(stage2: raw)
        XCTAssertTrue(result.hasReferencePlan)
        XCTAssertEqual(result.stage2["decision"]["order_type"].stringValue, "突破单")
    }

    func testNoOrderIsModelResultNoPlan() {
        let raw = stage2Object(
            decision: baseDecision(orderType: "不下单", direction: nil, entry: nil, stop: nil, tp1: nil, tp2: nil),
            terminalOutcome: "wait"
        )
        let result = ProgramSafetyGate.apply(stage2: raw)
        XCTAssertFalse(result.hasReferencePlan)
        XCTAssertEqual(result.noPlanSource, .modelResult)
    }

    func testMarketOrderBecomesImmediateOpportunityNotice() {
        let raw = stage2Object(decision: baseDecision(orderType: "市价单"))
        let result = ProgramSafetyGate.apply(stage2: raw, modelOrderTypeBeforeNormalize: "市价单")
        XCTAssertFalse(result.hasReferencePlan)
        XCTAssertEqual(result.noPlanSource, .immediateOpportunity)
        XCTAssertNotNil(result.immediateNotice)
        XCTAssertEqual(result.stage2["decision"]["order_type"].stringValue, "不下单")
        XCTAssertTrue(result.stage2["decision"]["entry_price"].isNull)
        XCTAssertEqual(
            result.stage2["immediate_opportunity_notice"]["is_reference_trading_plan"].boolValue,
            false
        )
        XCTAssertEqual(
            result.stage2["immediate_opportunity_notice"]["replayable"].boolValue,
            false
        )
    }

    func testPositionSizingFieldsCleared() {
        let raw = stage2Object(decision: baseDecision(
            orderType: "限价单",
            extra: [
                "lots": .number(2),
                "quantity": .number(100),
                "position_size": .string("1%"),
                "estimated_win_rate": .number(55),
                "estimated_win_rate_reasoning": .string("guess"),
            ]
        ))
        let result = ProgramSafetyGate.apply(stage2: raw)
        let d = result.stage2["decision"]
        XCTAssertNil(d["lots"].doubleValue)
        XCTAssertNil(d["quantity"].doubleValue)
        XCTAssertNil(d["position_size"].stringValue)
        XCTAssertNil(d["estimated_win_rate"].doubleValue)
        XCTAssertTrue(result.hasReferencePlan)
        XCTAssertTrue(result.overrides.contains { $0.kind == "clear_prohibited_fields" })
    }

    func testBadGeometryProducesAnalysisConflictWithoutReversingDirection() {
        // Long plan with inverted prices — program vetoes, does not flip to short.
        let raw = stage2Object(decision: baseDecision(
            orderType: "限价单",
            direction: "做多",
            entry: 100,
            stop: 101, // wrong side
            tp1: 102
        ))
        let result = ProgramSafetyGate.apply(stage2: raw)
        XCTAssertFalse(result.hasReferencePlan)
        XCTAssertEqual(result.noPlanSource, .analysisConflict)
        XCTAssertNotNil(result.analysisConflict)
        XCTAssertEqual(result.stage2["decision"]["order_type"].stringValue, "不下单")
        // Must not invent reverse short plan
        XCTAssertNotEqual(result.stage2["decision"]["order_direction"].stringValue, "做空")
        XCTAssertTrue(result.stage2["decision"]["order_direction"].isNull)
    }

    func testProgramDoesNotInventReplacementPlan() {
        let raw = stage2Object(decision: baseDecision(orderType: "市价单", direction: "做空"))
        let result = ProgramSafetyGate.apply(stage2: raw)
        XCTAssertFalse(result.hasReferencePlan)
        // No synthetic limit/breakout invented
        let ot = result.stage2["decision"]["order_type"].stringValue
        XCTAssertEqual(ot, "不下单")
    }

    // MARK: - Confidence is not a hard gate

    func testModelConfidenceDoesNotGatePlanInDisplay() {
        let stage2 = stage2Object(decision: baseDecision(orderType: "限价单", extra: [
            "trade_confidence": .number(10), // very low
        ]))
        var outcome = AnalysisOutcome()
        outcome.stage1 = .object(["gate_result": .string("proceed")])
        outcome.stage2 = ProgramSafetyGate.apply(stage2: stage2).stage2
        outcome.hasReferenceTradingPlan = true
        outcome.terminalStatus = .succeeded
        // Even with a high configured threshold, the plan must remain.
        let display = AnalysisDisplay(outcome: outcome, confidenceThreshold: 90)
        XCTAssertTrue(display.hasOrder)
        XCTAssertEqual(display.orderType, "限价单")
        XCTAssertFalse(display.forcedNoOrder)
        XCTAssertEqual(display.tradeConfidence, 10)
        XCTAssertTrue(display.modelConfidenceDisclaimer.contains("未校准"))
    }

    func testEstimatedWinRateAbsentFromDisplay() {
        let stage2 = stage2Object(decision: baseDecision(orderType: "限价单", extra: [
            "estimated_win_rate": .number(80),
        ]))
        let safety = ProgramSafetyGate.apply(stage2: stage2)
        var outcome = AnalysisOutcome()
        outcome.stage2 = safety.stage2
        outcome.hasReferenceTradingPlan = safety.hasReferencePlan
        let display = AnalysisDisplay(outcome: outcome)
        // No estimatedWinRate property / copy path — risk text must not claim win rate.
        XCTAssertFalse(display.riskRewardText.contains("胜率"))
        XCTAssertNil(safety.stage2["decision"]["estimated_win_rate"].doubleValue)
    }

    // MARK: - Forecast conflict does not veto plan (ADR-0029)

    func testForecastConflictDoesNotForceNoPlan() {
        let frame = makeFrame()
        var obj = stage2Object(decision: baseDecision(orderType: "限价单", direction: "做多")).objectValue!
        obj["next_cycle_prediction"] = .object([
            "direction": .string("bearish"),
            "cycle": .string("broad_channel"),
            "probabilities": .object(["broad_channel": .number(40), "trading_range": .number(30),
                                       "spike": .number(5), "micro_channel": .number(5),
                                       "tight_channel": .number(5), "normal_channel": .number(5),
                                       "trending_tr": .number(5), "extreme_tr": .number(5)]),
            "unpredictable": .bool(false),
            "reasoning": .string("bearish cycle"),
            "features_used": .array([.string("stage1_diagnosis")]),
        ])
        let normalized = Stage2Normalizer.normalizeStage2(
            .object(obj), frame: frame, stage1: .object([:]), enableNextBarPrediction: false
        )
        XCTAssertEqual(normalized["decision"]["order_type"].stringValue, "限价单")
        XCTAssertNotNil(normalized["forecast_conflict"].objectValue)
        let safety = ProgramSafetyGate.apply(stage2: normalized)
        XCTAssertTrue(safety.hasReferencePlan)
    }

    // MARK: - Stage-One short circuit

    func testStageOneSafetyVetoShortCircuitsStageTwo() async throws {
        let llm = ScriptedLLMClient(replies: [
            .init(content: stage1JSON(gateResult: "wait")),
        ])
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("fa-plan-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let orch = TwoStageOrchestrator(client: llm, traceDirectory: dir)
        let outcome = await orch.submit(
            snapshot: makeSnapshot(),
            settings: makeSettings(),
            cancel: CancelToken(),
            callbacks: StreamCallbacks()
        )
        XCTAssertEqual(outcome.terminalStatus, .succeeded)
        XCTAssertTrue(outcome.gateShortcircuited)
        XCTAssertEqual(outcome.noPlanSource, .programGate)
        XCTAssertFalse(outcome.hasReferenceTradingPlan)
        XCTAssertEqual(llm.callCount, 1, "Stage Two model must not be called")
        XCTAssertEqual(outcome.stage2?["no_plan_source"].stringValue, "program_gate")
        XCTAssertEqual(outcome.stage2?["decision"]["order_type"].stringValue, "不下单")
    }

    // MARK: - Contract retries capped at 2

    func testContractRetryCappedAtTwo() async throws {
        // First attempt invalid; each retry still invalid → at most 1 + 2 = 3 model calls for stage1.
        let bad = "not-json"
        let llm = ScriptedLLMClient(replies: [
            .init(content: bad),
            .init(content: bad),
            .init(content: bad),
            .init(content: bad), // must not be consumed
        ])
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("fa-retry-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        var settings = makeSettings(retryMax: 99) // configured high; product caps at 2
        settings.validation.retryEnabled = true
        let orch = TwoStageOrchestrator(client: llm, traceDirectory: dir)
        let outcome = await orch.submit(
            snapshot: makeSnapshot(),
            settings: settings,
            cancel: CancelToken(),
            callbacks: StreamCallbacks()
        )
        XCTAssertEqual(outcome.terminalStatus, .failed)
        XCTAssertEqual(outcome.noPlanSource, nil) // stage1 fail before stage2
        XCTAssertNil(outcome.stage2)
        XCTAssertEqual(llm.callCount, 3, "initial + 2 retries only")
        XCTAssertEqual(ProgramSafetyGate.cappedRetryMax(99), 2)
        XCTAssertEqual(ProgramSafetyGate.cappedRetryMax(1), 1)
    }

    func testTerminalValidationFailureKeepsPartialTraceWithoutPlan() async throws {
        var settings = makeSettings()
        settings.validation.retryEnabled = false
        let llm = ScriptedLLMClient(replies: [.init(content: "still not json")])
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("fa-fail-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let orch = TwoStageOrchestrator(client: llm, traceDirectory: dir)
        let outcome = await orch.submit(
            snapshot: makeSnapshot(),
            settings: settings,
            cancel: CancelToken(),
            callbacks: StreamCallbacks()
        )
        XCTAssertEqual(outcome.terminalStatus, .failed)
        XCTAssertNil(outcome.stage2)
        XCTAssertFalse(outcome.hasReferenceTradingPlan)
        let url = try XCTUnwrap(outcome.recordURL)
        let text = try String(contentsOf: url, encoding: .utf8)
        let doc = try JSONValue.parse(text)
        XCTAssertEqual(doc["run"]["terminal_status"].stringValue, "failed")
        XCTAssertNotNil(doc["stages"]["stage1"]["attempts"].arrayValue)
    }

    // MARK: - Validator rejects sizing; accepts plan without estimated win rate

    func testValidatorAcceptsPlanWithoutEstimatedWinRate() {
        let frame = makeFrame()
        let stage2 = stage2Object(decision: baseDecision(orderType: "限价单"))
        let result = Validator.validate(
            stage: .stage2,
            rawText: stage2.serialized(),
            frame: frame,
            stage1: .object(["direction": .string("bullish")]),
            enableNextBarPrediction: false
        )
        guard case .ok(let json) = result else {
            XCTFail("expected ok, got \(result)")
            return
        }
        XCTAssertEqual(json["decision"]["order_type"].stringValue, "限价单")
    }

    func testValidatorAllowsOptionalTP2() {
        let frame = makeFrame()
        var d = baseDecision(orderType: "限价单")
        d["take_profit_price_2"] = .null
        let result = Validator.validate(
            stage: .stage2,
            rawText: stage2Object(decision: d).serialized(),
            frame: frame,
            stage1: .object([:]),
            enableNextBarPrediction: false
        )
        if case .failure(let f) = result {
            XCTFail("TP2 optional should pass: \(f.message)")
        }
    }

    // MARK: - Plan expiry lifecycle helper

    func testPlanLifecycleMarkExpired() {
        var outcome = AnalysisOutcome()
        outcome.stage2 = ProgramSafetyGate.apply(
            stage2: stage2Object(decision: baseDecision(orderType: "限价单"))
        ).stage2
        outcome.hasReferenceTradingPlan = true
        var display = AnalysisDisplay(outcome: outcome)
        XCTAssertEqual(display.planLifecycle, .current)
        XCTAssertTrue(display.hasOrder)
        display.markExpired()
        XCTAssertEqual(display.planLifecycle, .expired)
        XCTAssertFalse(display.hasOrder, "expired plan is not current")
    }

    // MARK: - Trader Plan differences; reference immutable

    func testTraderPlanModificationPreservesReferenceAndRecordsDiffs() {
        let runID = AnalysisRunID("cccccccc-3333-3333-3333-333333333333")
        let ref = (orderType: "限价单", direction: "做多", entry: 100.0 as Double?, stop: 99.0 as Double?, tp1: 102.0 as Double?, tp2: 103.0 as Double?)
        let mod = (orderType: "限价单", direction: "做多", entry: 100.5 as Double?, stop: 99.0 as Double?, tp1: 102.0 as Double?, tp2: nil as Double?)
        let trader = PlanAdoption.modifyAsTraderPlan(runID: runID, reference: ref, modified: mod)
        XCTAssertEqual(trader.adoption, .modifiedAsTraderPlan)
        XCTAssertEqual(trader.sourceRunID, runID)
        XCTAssertTrue(trader.differences.contains { $0.contains("entry") })
        XCTAssertTrue(trader.differences.contains { $0.contains("tp2") })
        XCTAssertEqual(trader.entry, 100.5)
        // Reference tuple unchanged (value type)
        XCTAssertEqual(ref.entry, 100)
        XCTAssertFalse(trader.asJSON()["implies_execution"].boolValue ?? true)
        XCTAssertFalse(trader.asJSON()["records_actual_trade"].boolValue ?? true)
    }

    func testPlanAdoptionAcceptIsNotExecution() {
        let plan = PlanAdoption.acceptUnchanged(
            runID: AnalysisRunID(),
            orderType: "突破单",
            direction: "做空",
            entry: 50,
            stop: 52,
            tp1: 48,
            tp2: 46
        )
        XCTAssertEqual(plan.adoption, .acceptedUnchanged)
        XCTAssertTrue(plan.differences.isEmpty)
        XCTAssertFalse(plan.asJSON()["implies_execution"].boolValue ?? true)
    }

    func testRejectCreatesTraderPlanWithoutActualTrade() {
        let plan = PlanAdoption.reject(runID: AnalysisRunID())
        XCTAssertEqual(plan.adoption, .rejected)
        XCTAssertEqual(plan.orderType, "不下单")
        XCTAssertFalse(plan.asJSON()["records_actual_trade"].boolValue ?? true)
    }

    // MARK: - Direction conflict helper

    func testConflictIfWouldReverse() {
        let c = ProgramSafetyGate.conflictIfWouldReverse(
            modelDirection: "做多",
            programPreferredDirection: "做空",
            modelOrderType: "限价单"
        )
        XCTAssertNotNil(c)
        XCTAssertTrue(c!.programAction.contains("no-plan"))
        XCTAssertNil(ProgramSafetyGate.conflictIfWouldReverse(
            modelDirection: "做多",
            programPreferredDirection: "做多",
            modelOrderType: "限价单"
        ))
    }

    // MARK: - Typed ReferenceTradingPlan (ticket 04 expand)

    func testTypedLimitPlanFieldsMatchJSON() throws {
        let raw = stage2Object(decision: baseDecision(
            orderType: "限价单", direction: "做多", entry: 100, stop: 99, tp1: 102, tp2: 103
        ))
        let result = ProgramSafetyGate.apply(stage2: raw)
        let plan = try XCTUnwrap(result.referencePlan)
        XCTAssertTrue(result.hasReferencePlan)
        XCTAssertEqual(plan.orderType, .limit)
        XCTAssertEqual(plan.direction, .long)
        XCTAssertEqual(plan.entry, 100)
        XCTAssertEqual(plan.stop, 99)
        XCTAssertEqual(plan.takeProfit1, 102)
        XCTAssertEqual(plan.takeProfit2, 103)
        XCTAssertEqual(result.stage2["decision"]["order_type"].stringValue, plan.orderType.rawValue)
        XCTAssertEqual(result.stage2["decision"]["order_direction"].stringValue, plan.direction.rawValue)
        XCTAssertEqual(result.stage2["decision"]["entry_price"].doubleValue, plan.entry)
        XCTAssertEqual(result.stage2["decision"]["stop_loss_price"].doubleValue, plan.stop)
        XCTAssertEqual(result.stage2["decision"]["take_profit_price"].doubleValue, plan.takeProfit1)
        XCTAssertEqual(result.stage2["decision"]["take_profit_price_2"].doubleValue, plan.takeProfit2)
    }

    func testTypedBreakoutPlanFieldsMatchJSON() throws {
        let raw = stage2Object(decision: baseDecision(
            orderType: "突破单", direction: "做空", entry: 99, stop: 101, tp1: 97, tp2: 96
        ))
        let result = ProgramSafetyGate.apply(stage2: raw)
        let plan = try XCTUnwrap(result.referencePlan)
        XCTAssertTrue(result.hasReferencePlan)
        XCTAssertEqual(plan.orderType, .breakout)
        XCTAssertEqual(plan.direction, .short)
        XCTAssertEqual(plan.entry, 99)
        XCTAssertEqual(plan.stop, 101)
        XCTAssertEqual(plan.takeProfit1, 97)
        XCTAssertEqual(plan.takeProfit2, 96)
    }

    func testTypedPlanNilWhenMarketOrderBecomesImmediateNotice() {
        let raw = stage2Object(decision: baseDecision(orderType: "市价单"))
        let result = ProgramSafetyGate.apply(stage2: raw, modelOrderTypeBeforeNormalize: "市价单")
        XCTAssertNil(result.referencePlan)
        XCTAssertFalse(result.hasReferencePlan)
        XCTAssertNotNil(result.immediateNotice)
        XCTAssertEqual(result.noPlanSource, .immediateOpportunity)
    }

    func testTypedPlanNilMissingStopRecordsRejectReason() {
        // Missing stop → geometry veto; typed plan absent and hasReferencePlan stays false.
        let raw = stage2Object(decision: baseDecision(
            orderType: "限价单", direction: "做多", entry: 100, stop: nil, tp1: 102, tp2: nil
        ))
        let result = ProgramSafetyGate.apply(stage2: raw)
        XCTAssertNil(result.referencePlan)
        XCTAssertFalse(result.hasReferencePlan)
        XCTAssertEqual(result.noPlanSource, .analysisConflict)
        XCTAssertTrue(result.overrides.contains { $0.kind == "analysis_conflict_geometry" })
        XCTAssertTrue(result.overrides.contains { $0.detail.contains("entry/stop/TP1") })

        // Direct parse also fails diagnostically without inventing a stop.
        let decision = baseDecision(orderType: "限价单", stop: nil)
        let parsed = ReferenceTradingPlan.parse(from: decision)
        XCTAssertNil(parsed.plan)
        XCTAssertTrue(parsed.rejectReason?.contains("stop_loss_price") == true)
    }

    func testTypedPlanNilMissingTP1RecordsRejectReason() {
        let raw = stage2Object(decision: baseDecision(
            orderType: "限价单", direction: "做多", entry: 100, stop: 99, tp1: nil, tp2: nil
        ))
        let result = ProgramSafetyGate.apply(stage2: raw)
        XCTAssertNil(result.referencePlan)
        XCTAssertFalse(result.hasReferencePlan)
        XCTAssertEqual(result.noPlanSource, .analysisConflict)
        XCTAssertTrue(result.overrides.contains { $0.kind == "analysis_conflict_geometry" })

        let decision = baseDecision(orderType: "限价单", tp1: nil)
        let parsed = ReferenceTradingPlan.parse(from: decision)
        XCTAssertNil(parsed.plan)
        XCTAssertTrue(parsed.rejectReason?.contains("take_profit_price") == true)
        XCTAssertTrue(parsed.rejectReason?.contains("不推导") == true)
    }

    func testTypedPlanNilIllegalDirectionDoesNotDefault() {
        // Geometry vetoes illegal direction; no default direction invented.
        let raw = stage2Object(decision: baseDecision(
            orderType: "限价单", direction: "sideways", entry: 100, stop: 99, tp1: 102
        ))
        let result = ProgramSafetyGate.apply(stage2: raw)
        XCTAssertNil(result.referencePlan)
        XCTAssertFalse(result.hasReferencePlan)
        XCTAssertEqual(result.noPlanSource, .analysisConflict)
        XCTAssertTrue(result.overrides.contains {
            $0.kind == "analysis_conflict_geometry" && $0.detail.contains("order_direction")
        })

        let parsed = ReferenceTradingPlan.parse(from: baseDecision(orderType: "限价单", direction: "sideways"))
        XCTAssertNil(parsed.plan)
        XCTAssertTrue(parsed.rejectReason?.contains("非法 order_direction") == true)
        XCTAssertTrue(parsed.rejectReason?.contains("不退化为默认") == true)
    }

    func testTypedPlanNilWhenGeometryVetoedHasReferencePlanFalse() {
        let raw = stage2Object(decision: baseDecision(
            orderType: "限价单", direction: "做多", entry: 100, stop: 101, tp1: 102
        ))
        let result = ProgramSafetyGate.apply(stage2: raw)
        XCTAssertNil(result.referencePlan)
        XCTAssertFalse(result.hasReferencePlan)
        XCTAssertEqual(result.noPlanSource, .analysisConflict)
        XCTAssertNotNil(result.analysisConflict)
    }

    func testPositionSizingClearedBeforeTyping() {
        let raw = stage2Object(decision: baseDecision(
            orderType: "限价单",
            extra: [
                "lots": .number(2),
                "quantity": .number(100),
                "estimated_win_rate": .number(55),
            ]
        ))
        let result = ProgramSafetyGate.apply(stage2: raw)
        XCTAssertNotNil(result.referencePlan)
        XCTAssertTrue(result.hasReferencePlan)
        XCTAssertTrue(result.overrides.contains { $0.kind == "clear_prohibited_fields" })
        // Prohibited keys remain absent on JSON (typed plan has no sizing fields).
        XCTAssertNil(result.stage2["decision"]["lots"].doubleValue)
        XCTAssertNil(result.stage2["decision"]["quantity"].doubleValue)
        XCTAssertNil(result.stage2["decision"]["estimated_win_rate"].doubleValue)
        XCTAssertEqual(result.referencePlan?.entry, 100)
    }

    func testOptionalTP2MissingYieldsNilTakeProfit2() throws {
        var d = baseDecision(orderType: "限价单")
        d["take_profit_price_2"] = .null
        let result = ProgramSafetyGate.apply(stage2: stage2Object(decision: d))
        let plan = try XCTUnwrap(result.referencePlan)
        XCTAssertNil(plan.takeProfit2)
        XCTAssertTrue(result.stage2["decision"]["take_profit_price_2"].isNull)
    }

    func testMarketOrderNotExpressibleInTypedPlan() {
        let parsed = ReferenceTradingPlan.parse(from: baseDecision(orderType: "市价单"))
        XCTAssertNil(parsed.plan)
        XCTAssertTrue(parsed.rejectReason?.contains("市价单") == true)
        // No ReferenceOrderType.market case — only limit/breakout/noOrder exist.
        XCTAssertNil(ReferenceOrderType(rawValue: "市价单"))
    }

    func testOrchestratorTransmitsReferencePlanOnOutcome() async throws {
        let stage2 = stage2Object(decision: baseDecision(orderType: "限价单", entry: 100, stop: 99, tp1: 102, tp2: 104))
        let llm = ScriptedLLMClient(replies: [
            .init(content: stage1JSON(gateResult: "proceed")),
            .init(content: stage2.serialized()),
        ])
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("fa-typed-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let orch = TwoStageOrchestrator(client: llm, traceDirectory: dir)
        let outcome = await orch.submit(
            snapshot: makeSnapshot(),
            settings: makeSettings(),
            cancel: CancelToken(),
            callbacks: StreamCallbacks()
        )
        XCTAssertEqual(outcome.terminalStatus, .succeeded)
        let plan = try XCTUnwrap(outcome.referencePlan)
        XCTAssertTrue(outcome.hasReferenceTradingPlan)
        XCTAssertEqual(plan.orderType, .limit)
        XCTAssertEqual(plan.entry, 100)
        XCTAssertEqual(plan.stop, 99)
        XCTAssertEqual(plan.takeProfit1, 102)
        XCTAssertEqual(plan.takeProfit2, 104)
        // Analysis Trace still holds full stage2 JSON (typed value is derived, not a substitute).
        XCTAssertEqual(outcome.stage2?["decision"]["order_type"].stringValue, "限价单")
        let url = try XCTUnwrap(outcome.recordURL)
        let text = try String(contentsOf: url, encoding: .utf8)
        let doc = try JSONValue.parse(text)
        XCTAssertEqual(doc["stages"]["stage2"]["normalized_output"]["decision"]["order_type"].stringValue, "限价单")
    }

    // MARK: - Full stage2 success path with limit plan

    func testOrchestratorLimitPlanSuccessAppliesSafety() async throws {
        let stage2 = stage2Object(decision: baseDecision(orderType: "限价单"))
        let llm = ScriptedLLMClient(replies: [
            .init(content: stage1JSON(gateResult: "proceed")),
            .init(content: stage2.serialized()),
        ])
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("fa-limit-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let orch = TwoStageOrchestrator(client: llm, traceDirectory: dir)
        let outcome = await orch.submit(
            snapshot: makeSnapshot(),
            settings: makeSettings(),
            cancel: CancelToken(),
            callbacks: StreamCallbacks()
        )
        XCTAssertEqual(outcome.terminalStatus, .succeeded)
        XCTAssertTrue(outcome.hasReferenceTradingPlan)
        XCTAssertNil(outcome.noPlanSource)
        XCTAssertEqual(outcome.stage2?["decision"]["order_type"].stringValue, "限价单")
        // estimated_win_rate must not remain
        XCTAssertNil(outcome.stage2?["decision"]["estimated_win_rate"].doubleValue)
    }

    func testOrchestratorMarketOrderYieldsImmediateNotice() async throws {
        let stage2 = stage2Object(decision: baseDecision(orderType: "市价单"))
        let llm = ScriptedLLMClient(replies: [
            .init(content: stage1JSON(gateResult: "proceed")),
            .init(content: stage2.serialized()),
        ])
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("fa-mkt-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let orch = TwoStageOrchestrator(client: llm, traceDirectory: dir)
        let outcome = await orch.submit(
            snapshot: makeSnapshot(),
            settings: makeSettings(),
            cancel: CancelToken(),
            callbacks: StreamCallbacks()
        )
        XCTAssertEqual(outcome.terminalStatus, .succeeded)
        XCTAssertFalse(outcome.hasReferenceTradingPlan)
        XCTAssertEqual(outcome.noPlanSource, .immediateOpportunity)
        XCTAssertNotNil(outcome.immediateOpportunityNotice)
        let display = AnalysisDisplay(outcome: outcome)
        XCTAssertFalse(display.hasOrder)
        XCTAssertNotNil(display.immediateNotice)
    }

    // MARK: - No actual trades vocabulary in product types

    func testProductBoundaryFlagsOnTraderPlanJSON() {
        let plan = PlanAdoption.acceptUnchanged(
            runID: AnalysisRunID(), orderType: "限价单", direction: "做多",
            entry: 1, stop: 0.5, tp1: 2, tp2: nil
        )
        let json = plan.asJSON()
        XCTAssertEqual(json["implies_execution"].boolValue, false)
        XCTAssertEqual(json["records_actual_trade"].boolValue, false)
    }
}
