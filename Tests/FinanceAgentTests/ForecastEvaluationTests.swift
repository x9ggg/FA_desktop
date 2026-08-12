import XCTest
@testable import FinanceAgentCore

/// Ticket 07 — Forecast Evaluation, Observed Bar Direction, Market Cycle classifier,
/// accuracy cohorts, Forecast Conflict non-intervention, vocabulary separation.
final class ForecastEvaluationTests: XCTestCase {

    // MARK: - Fixtures

    private let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)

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
        open: Double,
        high: Double,
        low: Double,
        close: Double,
        tsOpen: Double = 1_700_000_000_000,
        seq: Int = 1,
        closed: Bool = true
    ) -> KlineBar {
        KlineBar(
            seq: seq, tsOpen: tsOpen, open: open, high: high, low: low,
            close: close, volume: 100, closed: closed
        )
    }

    private func makeFrame() -> KlineFrame {
        let step: Double = 900_000
        let end: Double = 1_700_000_000_000
        let bars: [KlineBar] = (0..<40).map { i in
            let base = 100.0 + Double(i) * 0.1
            return KlineBar(
                seq: i + 1, tsOpen: end - Double(i) * step,
                open: base, high: base + 1, low: base - 1, close: base + 0.3,
                volume: 100, closed: true
            )
        }
        return buildAnalysisFrame(barsRaw: bars, n: 20, symbol: "BTCUSDT", timeframe: "15m")!
    }

    private func baseDecision(
        orderType: String = "限价单",
        direction: String = "做多"
    ) -> [String: JSONValue] {
        [
            "order_type": .string(orderType),
            "order_direction": .string(direction),
            "entry_price": .number(100),
            "stop_loss_price": .number(99),
            "take_profit_price": .number(102),
            "take_profit_price_2": .number(103),
            "reasoning": .string("fixture"),
            "diagnosis_confidence": .number(70),
            "diagnosis_confidence_reasoning": .string("ok"),
            "trade_confidence": .number(65),
            "trade_confidence_reasoning": .string("structure"),
            "key_factors": .array([.string("range")]),
            "watch_points": .array([.string("breakout")]),
            "risk_assessment": .string("medium"),
        ]
    }

    private func stage2Object(decision: [String: JSONValue]) -> [String: JSONValue] {
        [
            "decision": .object(decision),
            "diagnosis_summary": .object([
                "cycle_position": .string("trading_range"),
                "direction": .string("bullish"),
                "key_signals": .array([]),
            ]),
            "decision_trace": .array([
                .object([
                    "node_id": .string("10.3"),
                    "answer": .string("是"),
                    "reason": .string("fixture"),
                ]),
            ]),
            "terminal": .object([
                "node_id": .string("11.2"),
                "outcome": .string("trade"),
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
        ]
    }

    // MARK: 1–2 — Model Forecast Probability uncalibrated; does not govern plan

    func testModelForecastProbabilityLabeledUncalibratedOnNormalize() {
        var obj = stage2Object(decision: baseDecision())
        obj["next_bar_prediction"] = .object([
            "direction": .string("bullish"),
            "probabilities": .object([
                "bullish": .number(50), "bearish": .number(30), "neutral": .number(20),
            ]),
            "reasoning": .string("fixture reasoning for next bar prediction long enough"),
            "unpredictable": .bool(false),
            "features_used": .array([.string("stage1_diagnosis")]),
        ])
        obj["next_cycle_prediction"] = .object([
            "direction": .string("bullish"),
            "cycle": .string("broad_channel"),
            "probabilities": .object([
                "spike": .number(5), "micro_channel": .number(5), "tight_channel": .number(5),
                "normal_channel": .number(10), "broad_channel": .number(40),
                "trending_tr": .number(10), "trading_range": .number(15), "extreme_tr": .number(10),
            ]),
            "unpredictable": .bool(false),
            "reasoning": .string("cycle fixture"),
            "features_used": .array([.string("stage1_diagnosis")]),
        ])
        let normalized = Stage2Normalizer.normalizeStage2(
            .object(obj), frame: makeFrame(), stage1: .object([:]), enableNextBarPrediction: true
        )
        XCTAssertEqual(
            normalized["next_bar_prediction"]["probability_kind"].stringValue,
            ForecastMetricVocabulary.modelForecastProbability
        )
        XCTAssertEqual(normalized["next_bar_prediction"]["probability_calibrated"].boolValue, false)
        XCTAssertEqual(
            normalized["next_cycle_prediction"]["probability_kind"].stringValue,
            ForecastMetricVocabulary.modelForecastProbability
        )
        XCTAssertEqual(normalized["next_cycle_prediction"]["probability_calibrated"].boolValue, false)
        // Percentages preserved (still present as numbers).
        XCTAssertEqual(normalized["next_bar_prediction"]["probabilities"]["bullish"].intValue, 50)
    }

    func testModelForecastProbabilityDoesNotRewritePlan() {
        var obj = stage2Object(decision: baseDecision(orderType: "限价单", direction: "做多"))
        // Strongly bearish next-bar + cycle forecasts — must not flip plan to short / no-order.
        obj["next_bar_prediction"] = .object([
            "direction": .string("bearish"),
            "probabilities": .object([
                "bullish": .number(10), "bearish": .number(80), "neutral": .number(10),
            ]),
            "reasoning": .string("bearish bar"),
            "unpredictable": .bool(false),
            "features_used": .array([.string("stage1_diagnosis")]),
        ])
        obj["next_cycle_prediction"] = .object([
            "direction": .string("bearish"),
            "cycle": .string("broad_channel"),
            "probabilities": .object([
                "spike": .number(5), "micro_channel": .number(5), "tight_channel": .number(5),
                "normal_channel": .number(10), "broad_channel": .number(40),
                "trending_tr": .number(10), "trading_range": .number(15), "extreme_tr": .number(10),
            ]),
            "unpredictable": .bool(false),
            "reasoning": .string("bearish cycle"),
            "features_used": .array([.string("stage1_diagnosis")]),
        ])
        let normalized = Stage2Normalizer.normalizeStage2(
            .object(obj), frame: makeFrame(), stage1: .object([:]), enableNextBarPrediction: true
        )
        XCTAssertEqual(normalized["decision"]["order_type"].stringValue, "限价单")
        XCTAssertEqual(normalized["decision"]["order_direction"].stringValue, "做多")
        XCTAssertEqual(normalized["decision"]["entry_price"].doubleValue, 100)
        let safety = ProgramSafetyGate.apply(stage2: normalized)
        XCTAssertTrue(safety.hasReferencePlan)
        XCTAssertNotNil(normalized["forecast_conflict"].objectValue)
        if let fc = ForecastConflict.fromJSON(normalized["forecast_conflict"]) {
            XCTAssertFalse(fc.forcesNoPlan)
            XCTAssertFalse(fc.rewritesPlan)
            XCTAssertFalse(fc.reversesPlanDirection)
            XCTAssertFalse(fc.approvesPlan)
        } else {
            XCTFail("expected ForecastConflict domain parse")
        }
    }

    // MARK: 3 / 14 — Forecast Conflict preserves both sides; no plan intervention

    func testForecastConflictPreservesPlanAndForecast() {
        var obj = stage2Object(decision: baseDecision(direction: "做多"))
        obj["next_cycle_prediction"] = .object([
            "direction": .string("bearish"),
            "cycle": .string("broad_channel"),
            "probabilities": .object([
                "spike": .number(5), "micro_channel": .number(5), "tight_channel": .number(5),
                "normal_channel": .number(10), "broad_channel": .number(40),
                "trending_tr": .number(10), "trading_range": .number(15), "extreme_tr": .number(10),
            ]),
            "unpredictable": .bool(false),
            "reasoning": .string("bearish cycle"),
            "features_used": .array([.string("stage1_diagnosis")]),
        ])
        let normalized = Stage2Normalizer.normalizeStage2(
            .object(obj), frame: makeFrame(), stage1: .object([:]), enableNextBarPrediction: false
        )
        // Plan original preserved
        XCTAssertEqual(normalized["decision"]["order_type"].stringValue, "限价单")
        XCTAssertEqual(normalized["decision"]["order_direction"].stringValue, "做多")
        // Forecast original preserved
        XCTAssertEqual(normalized["next_cycle_prediction"]["direction"].stringValue, "bearish")
        XCTAssertEqual(normalized["next_cycle_prediction"]["probabilities"]["broad_channel"].intValue, 40)
        // Conflict recorded via canonical type
        let fc = ForecastConflict.fromJSON(normalized["forecast_conflict"])
        XCTAssertNotNil(fc)
        XCTAssertEqual(fc?.planDirection, "做多")
        XCTAssertEqual(fc?.cycleForecastDirection, "bearish")
        XCTAssertFalse(fc?.forcesNoPlan ?? true)

        let safety = ProgramSafetyGate.apply(stage2: normalized)
        XCTAssertTrue(safety.hasReferencePlan, "Forecast Conflict must not force no-plan")
    }

    func testForecastConflictDetectorNeutralDoesNotConflict() {
        let conflict = ForecastConflictDetector.detect(
            planOrderType: "限价单",
            planDirection: "做多",
            cycleForecastDirection: "neutral",
            cycleUnpredictable: false
        )
        XCTAssertNil(conflict)
    }

    func testForecastConflictDetectorNoOrderSkipped() {
        let conflict = ForecastConflictDetector.detect(
            planOrderType: "不下单",
            planDirection: "做多",
            cycleForecastDirection: "bearish",
            cycleUnpredictable: false
        )
        XCTAssertNil(conflict)
    }

    // MARK: 5 — Observed Bar Direction (25% boundary + invalid range)

    func testObservedBarDirectionNeutralAtExactly25PercentBody() {
        // range = 4, body = 1 → ratio = 0.25 → neutral
        let b = bar(open: 100, high: 104, low: 100, close: 101)
        XCTAssertEqual(ObservedBarDirectionClassifier.classify(b), .neutral)
    }

    func testObservedBarDirectionBullishJustAbove25Percent() {
        // range = 4, body = 1.01 → ratio = 0.2525 → bullish
        let b = bar(open: 100, high: 104, low: 100, close: 101.01)
        XCTAssertEqual(ObservedBarDirectionClassifier.classify(b), .bullish)
    }

    func testObservedBarDirectionBearishAbove25Percent() {
        // range = 4, body = 2 → ratio = 0.5 → bearish
        let b = bar(open: 102, high: 104, low: 100, close: 100)
        XCTAssertEqual(ObservedBarDirectionClassifier.classify(b), .bearish)
    }

    func testObservedBarDirectionInvalidZeroRangeIsNeutral() {
        let b = bar(open: 100, high: 100, low: 100, close: 100)
        XCTAssertEqual(ObservedBarDirectionClassifier.classify(b), .neutral)
    }

    func testObservedBarDirectionInvalidNonFiniteIsNeutral() {
        let b = bar(open: .nan, high: 101, low: 99, close: 100)
        XCTAssertEqual(ObservedBarDirectionClassifier.classify(b), .neutral)
    }

    func testObservedBarDirectionRejectsMalformedOHLCGeometry() {
        XCTAssertEqual(
            ObservedBarDirectionClassifier.classify(
                bar(open: 100, high: 99, low: 101, close: 100.5)
            ),
            .neutral
        )
        XCTAssertEqual(
            ObservedBarDirectionClassifier.classify(
                bar(open: 105, high: 104, low: 100, close: 103)
            ),
            .neutral
        )
    }

    func testObservedBarDirectionSmallBodyNeutral() {
        // doji-like: range 10, body 1 → 10% → neutral even if close > open
        let b = bar(open: 100, high: 110, low: 100, close: 101)
        XCTAssertEqual(ObservedBarDirectionClassifier.classify(b), .neutral)
    }

    // MARK: 4 / 6 — Immutable next-bar evaluation + Brier

    func testNextBarEvaluationStoresDistributionObservedHitAndBrier() {
        let dist = NextBarProbabilityDistribution.fromPercents(bullish: 60, bearish: 30, neutral: 10)
        // Strong bullish bar: open 100, close 108, range 10 → body 80% → bullish
        let target = bar(open: 100, high: 110, low: 100, close: 108, tsOpen: 1_700_000_900_000)
        let evaluation = NextBarForecastEvaluation.create(
            id: "eval-1",
            evaluatedAtUTC: fixedDate,
            issuedDistribution: dist,
            targetBar: target,
            cohort: cohort(),
            source: .eligible(runID: "run-1")
        )
        XCTAssertEqual(evaluation.observedDirection, .bullish)
        XCTAssertTrue(evaluation.hit)
        XCTAssertEqual(evaluation.issuedDistribution.bullish, 0.6, accuracy: 1e-9)
        XCTAssertEqual(evaluation.issuedDistribution.bearish, 0.3, accuracy: 1e-9)
        XCTAssertEqual(evaluation.issuedDistribution.neutral, 0.1, accuracy: 1e-9)
        // Brier = (0.6-1)^2 + (0.3-0)^2 + (0.1-0)^2 = 0.16 + 0.09 + 0.01 = 0.26
        XCTAssertEqual(evaluation.brierScore, 0.26, accuracy: 1e-9)
        XCTAssertEqual(evaluation.asJSON()["immutable"].boolValue, true)
        XCTAssertEqual(evaluation.asJSON()["observed_bar_direction"].stringValue, "bullish")
    }

    func testNextBarEvaluationMissAndBrier() {
        let dist = NextBarProbabilityDistribution.fromPercents(bullish: 70, bearish: 20, neutral: 10)
        // Bearish target
        let target = bar(open: 110, high: 110, low: 100, close: 100)
        let evaluation = NextBarForecastEvaluation.create(
            evaluatedAtUTC: fixedDate,
            issuedDistribution: dist,
            targetBar: target,
            cohort: cohort(),
            source: .eligible(runID: "run-2")
        )
        XCTAssertEqual(evaluation.observedDirection, .bearish)
        XCTAssertFalse(evaluation.hit)
        // (0.7-0)^2 + (0.2-1)^2 + (0.1-0)^2 = 0.49 + 0.64 + 0.01 = 1.14
        XCTAssertEqual(evaluation.brierScore, 1.14, accuracy: 1e-9)
    }

    func testNextBarAutoCreateWhenTargetCloses() {
        let k1: Double = 1_700_000_000_000
        let prediction: JSONValue = .object([
            "direction": .string("bullish"),
            "probabilities": .object([
                "bullish": .number(55), "bearish": .number(25), "neutral": .number(20),
            ]),
            "unpredictable": .bool(false),
        ])
        // No bar newer than K1 yet → nil
        let onlyK1 = [bar(open: 100, high: 105, low: 99, close: 104, tsOpen: k1)]
        XCTAssertNil(
            ForecastEvaluationService.evaluateNextBarIfReady(
                prediction: prediction,
                closedBarsNewestFirst: onlyK1,
                snapshotK1OpenTimeUTCMs: k1,
                cohort: cohort(),
                source: .eligible(runID: "r"),
                evaluatedAtUTC: fixedDate
            )
        )
        // First closed bar after K1
        let after = bar(open: 100, high: 110, low: 100, close: 109, tsOpen: k1 + 900_000)
        let eval = ForecastEvaluationService.evaluateNextBarIfReady(
            prediction: prediction,
            closedBarsNewestFirst: [after, onlyK1[0]],
            snapshotK1OpenTimeUTCMs: k1,
            cohort: cohort(),
            source: .eligible(runID: "r"),
            evaluatedAtUTC: fixedDate
        )
        XCTAssertNotNil(eval)
        XCTAssertEqual(eval?.observedDirection, .bullish)
        XCTAssertTrue(eval?.hit == true)
    }

    func testUnpredictablePredictionSkipsEvaluation() {
        let prediction: JSONValue = .object([
            "direction": .null,
            "probabilities": .null,
            "unpredictable": .bool(true),
        ])
        let target = bar(open: 100, high: 110, low: 100, close: 109, tsOpen: 1_700_000_900_000)
        XCTAssertNil(
            NextBarForecastEvaluation.createFromPredictionJSON(
                prediction: prediction,
                targetBar: target,
                cohort: cohort(),
                source: .eligible(runID: "r")
            )
        )
    }

    // MARK: 7 — Market Cycle Forecast horizon fixed at 20

    func testMarketCycleHorizonIsTwentyClosedBars() {
        XCTAssertEqual(MarketCycleForecastHorizon.closedBarsAfterSnapshot, 20)
        XCTAssertFalse(MarketCycleForecastHorizon.isTargetReached(closedBarsSinceSnapshot: 19))
        XCTAssertTrue(MarketCycleForecastHorizon.isTargetReached(closedBarsSinceSnapshot: 20))
        XCTAssertTrue(MarketCycleForecastHorizon.isTargetReached(closedBarsSinceSnapshot: 21))
    }

    func testCycleEvaluationRequiresTwentyBarsAfterSnapshot() {
        let k1: Double = 1_700_000_000_000
        let step: Double = 900_000
        // Build 19 newer bars only → not ready
        var bars19: [KlineBar] = []
        for i in 0..<19 {
            let ts = k1 + Double(i + 1) * step
            bars19.append(bar(open: 100, high: 101, low: 99, close: 100.2, tsOpen: ts, seq: i + 1))
        }
        bars19.append(bar(open: 100, high: 101, low: 99, close: 100, tsOpen: k1, seq: 20))
        // newest-first
        bars19.sort { $0.tsOpen > $1.tsOpen }

        let prediction: JSONValue = .object([
            "cycle": .string("trading_range"),
            "direction": .string("neutral"),
            "probabilities": .object([
                "spike": .number(5), "micro_channel": .number(5), "tight_channel": .number(5),
                "normal_channel": .number(10), "broad_channel": .number(15),
                "trending_tr": .number(10), "trading_range": .number(40), "extreme_tr": .number(10),
            ]),
            "unpredictable": .bool(false),
        ])
        XCTAssertNil(
            ForecastEvaluationService.evaluateCycleIfReady(
                prediction: prediction,
                closedBarsNewestFirst: bars19,
                snapshotK1OpenTimeUTCMs: k1,
                cohort: cohort(),
                source: .eligible(runID: "r"),
                evaluatedAtUTC: fixedDate
            )
        )

        // Add 20th newer bar
        var bars20 = bars19
        bars20.insert(
            bar(open: 100, high: 101, low: 99, close: 100.1, tsOpen: k1 + 20 * step, seq: 0),
            at: 0
        )
        let eval = ForecastEvaluationService.evaluateCycleIfReady(
            prediction: prediction,
            closedBarsNewestFirst: bars20,
            snapshotK1OpenTimeUTCMs: k1,
            cohort: cohort(),
            source: .eligible(runID: "r"),
            evaluatedAtUTC: fixedDate
        )
        XCTAssertNotNil(eval)
        XCTAssertEqual(eval?.horizonClosedBars, 20)
        XCTAssertEqual(eval?.classifierVersion, MarketCycleClassifier.version)
    }

    func testDelayedCycleEvaluationRemainsFrozenAtExactTwentiethBar() {
        let k1: Double = 1_700_000_000_000
        let step: Double = 900_000
        let source = bar(open: 100, high: 101, low: 99, close: 100, tsOpen: k1)
        let firstTwenty = (1...20).map { i in
            let base = 100 + Double(i)
            return bar(
                open: base, high: base + 1, low: base, close: base + 0.8,
                tsOpen: k1 + Double(i) * step, seq: i
            )
        }
        // Bars 21...40 deliberately form an overlapping doji range. A buggy delayed
        // evaluation that moves the target to the latest bar will classify this window.
        let delayedExtras = (21...40).map { i in
            bar(
                open: 120, high: 125, low: 115, close: 120,
                tsOpen: k1 + Double(i) * step, seq: i
            )
        }

        let atTarget = ([source] + firstTwenty).sorted { $0.tsOpen > $1.tsOpen }
        let delayed = ([source] + firstTwenty + delayedExtras).sorted { $0.tsOpen > $1.tsOpen }
        let exact = MarketCycleClassifier.observedCycleAtHorizon(
            barsNewestFirst: atTarget,
            snapshotK1OpenTimeUTCMs: k1
        )
        let evaluatedLate = MarketCycleClassifier.observedCycleAtHorizon(
            barsNewestFirst: delayed,
            snapshotK1OpenTimeUTCMs: k1
        )

        XCTAssertNotNil(exact)
        XCTAssertEqual(evaluatedLate, exact)
        XCTAssertNotEqual(MarketCycleClassifier.classify(barsNewestFirst: delayed), exact)
    }

    func testNormalizeStampsCycleHorizonTwenty() {
        var obj = stage2Object(decision: baseDecision())
        obj["next_cycle_prediction"] = .object([
            "direction": .string("bullish"),
            "cycle": .string("trading_range"),
            "probabilities": .object([
                "spike": .number(5), "micro_channel": .number(5), "tight_channel": .number(5),
                "normal_channel": .number(10), "broad_channel": .number(15),
                "trending_tr": .number(10), "trading_range": .number(40), "extreme_tr": .number(10),
            ]),
            "unpredictable": .bool(false),
            "reasoning": .string("ok"),
            "features_used": .array([.string("stage1_diagnosis")]),
        ])
        let normalized = Stage2Normalizer.normalizeStage2(
            .object(obj), frame: makeFrame(), stage1: .object([:]), enableNextBarPrediction: false
        )
        XCTAssertEqual(
            normalized["next_cycle_prediction"]["horizon_closed_bars"].intValue,
            MarketCycleForecastHorizon.closedBarsAfterSnapshot
        )
    }

    // MARK: 8 — Versioned deterministic classifier

    func testClassifierVersionIsDeclared() {
        XCTAssertEqual(MarketCycleClassifier.version, "market-cycle-classifier-v1")
        XCTAssertFalse(MarketCycleClassifier.version.isEmpty)
    }

    func testClassifierIsDeterministic() {
        // Build a clear same-direction channel-like window
        var bars: [KlineBar] = []
        for i in 0..<20 {
            let base = 100.0 + Double(20 - i) * 0.5 // rising as we go older→newer at low index
            // newest first: i=0 is highest
            let open = base
            let close = base + 0.4
            bars.append(bar(
                open: open, high: close + 0.05, low: open - 0.05, close: close,
                tsOpen: 1_700_000_000_000 - Double(i) * 900_000, seq: i + 1
            ))
        }
        let a = MarketCycleClassifier.classify(barsNewestFirst: bars)
        let b = MarketCycleClassifier.classify(barsNewestFirst: bars)
        XCTAssertEqual(a, b)
        XCTAssertNotNil(a)
    }

    func testClassifierRejectsInsufficientBars() {
        let few = (0..<5).map { i in
            bar(open: 100, high: 101, low: 99, close: 100.5, tsOpen: Double(i), seq: i + 1)
        }
        XCTAssertNil(MarketCycleClassifier.classify(barsNewestFirst: few))
    }

    // MARK: 9 — Human Cycle Correction append-only

    func testHumanCycleCorrectionDoesNotRewriteEvaluationOrAccuracy() {
        let dist = CycleProbabilityDistribution.fromPercents([
            "spike": 5, "micro_channel": 5, "tight_channel": 5, "normal_channel": 10,
            "broad_channel": 15, "trending_tr": 10, "trading_range": 40, "extreme_tr": 10,
        ])
        let evaluation = CycleForecastEvaluation.create(
            id: "cyc-eval-1",
            evaluatedAtUTC: fixedDate,
            issuedDistribution: dist,
            observedCycle: .tradingRange,
            cohort: cohort(),
            source: .eligible(runID: "run-c")
        )
        let originalObserved = evaluation.observedCycle
        let originalHit = evaluation.hit
        let originalBrier = evaluation.brierScore

        let correction = HumanCycleCorrection.append(
            to: evaluation,
            correctedCycle: .broadChannel,
            reviewerNote: "looks like broad channel to me",
            at: fixedDate
        )
        // Evaluation fields unchanged (struct value semantics + no mutate API)
        XCTAssertEqual(evaluation.observedCycle, originalObserved)
        XCTAssertEqual(evaluation.hit, originalHit)
        XCTAssertEqual(evaluation.brierScore, originalBrier, accuracy: 1e-12)
        XCTAssertEqual(correction.originalClassifierCycle, .tradingRange)
        XCTAssertEqual(correction.correctedCycle, .broadChannel)
        XCTAssertEqual(correction.asJSON()["rewrites_evaluation"].boolValue, false)
        XCTAssertEqual(correction.asJSON()["rewrites_historical_accuracy"].boolValue, false)

        // Accuracy still uses classifier label, not human correction
        var many: [CycleForecastEvaluation] = []
        for i in 0..<20 {
            many.append(
                CycleForecastEvaluation.create(
                    id: "c-\(i)",
                    evaluatedAtUTC: fixedDate,
                    issuedDistribution: dist,
                    observedCycle: .tradingRange,
                    cohort: cohort(),
                    source: .eligible(runID: "run-\(i)")
                )
            )
        }
        let report = ForecastAccuracyAggregator.cycleAccuracy(
            evaluations: many,
            cohort: cohort(),
            humanCorrections: [correction]
        )
        XCTAssertNotNil(report)
        XCTAssertEqual(report!.hitRate, 1.0, accuracy: 1e-9)
        XCTAssertEqual(report?.classifierVersion, MarketCycleClassifier.version)
    }

    // MARK: 10 / 11 — Any-sample accuracy + metadata

    func testNextBarAccuracyShowsAnySampleSize() {
        let dist = NextBarProbabilityDistribution.fromPercents(bullish: 60, bearish: 30, neutral: 10)
        let target = bar(open: 100, high: 110, low: 100, close: 108)
        var evals: [NextBarForecastEvaluation] = []
        for i in 0..<19 {
            evals.append(
                NextBarForecastEvaluation.create(
                    id: "n-\(i)",
                    evaluatedAtUTC: fixedDate,
                    issuedDistribution: dist,
                    targetBar: target,
                    cohort: cohort(),
                    source: .eligible(runID: "r-\(i)")
                )
            )
        }
        let belowFormerThreshold = ForecastAccuracyAggregator.nextBarAccuracy(
            evaluations: evals,
            cohort: cohort()
        )
        XCTAssertNotNil(belowFormerThreshold)
        XCTAssertEqual(belowFormerThreshold?.sampleSize, 19)

        evals.append(
            NextBarForecastEvaluation.create(
                id: "n-19",
                evaluatedAtUTC: fixedDate,
                issuedDistribution: dist,
                targetBar: target,
                cohort: cohort(),
                source: .eligible(runID: "r-19")
            )
        )
        let report = ForecastAccuracyAggregator.nextBarAccuracy(evaluations: evals, cohort: cohort())
        XCTAssertNotNil(report)
        XCTAssertEqual(report?.sampleSize, 20)
        XCTAssertEqual(report?.strategyVersion, "strategy-v-test-1")
        XCTAssertTrue(report!.summaryLine.contains("n=20"))
        XCTAssertTrue(report!.summaryLine.contains("Strategy Version"))
        XCTAssertTrue(report!.summaryLine.contains("Brier"))
        XCTAssertEqual(report?.displayLabel, ForecastMetricVocabulary.nextBarForecastAccuracy)
    }

    func testNOneAccuracyReportDisclosesSampleIntervalAndLowSampleWarning() {
        let dist = NextBarProbabilityDistribution.fromPercents(bullish: 60, bearish: 30, neutral: 10)
        let target = bar(open: 100, high: 110, low: 100, close: 108)
        let evaluation = NextBarForecastEvaluation.create(
            id: "n-one",
            evaluatedAtUTC: fixedDate,
            issuedDistribution: dist,
            targetBar: target,
            cohort: cohort(),
            source: .eligible(runID: "n-one")
        )

        let report = ForecastAccuracyAggregator.nextBarAccuracy(
            evaluations: [evaluation],
            cohort: cohort()
        )
        XCTAssertNotNil(report)
        XCTAssertEqual(report?.sampleSize, 1)
        XCTAssertEqual(report!.hitRate, 1.0, accuracy: 1e-9)
        XCTAssertNotNil(report?.confidenceInterval95)
        XCTAssertNotNil(report?.lowSampleWarning)

        let policy = ForecastAccuracyDisplayPolicy.metadata(sampleSize: 1, successCount: 1)
        XCTAssertNotNil(policy.lowSampleWarning)
        XCTAssertLessThanOrEqual(policy.confidenceInterval95.lowerBound, 1.0)
        XCTAssertGreaterThanOrEqual(policy.confidenceInterval95.upperBound, 1.0)
    }

    func testCycleAccuracyShowsAnySampleSize() {
        let dist = CycleProbabilityDistribution.fromPercents([
            "spike": 5, "micro_channel": 5, "tight_channel": 5, "normal_channel": 10,
            "broad_channel": 15, "trending_tr": 10, "trading_range": 40, "extreme_tr": 10,
        ])
        let evaluation = CycleForecastEvaluation.create(
            id: "cycle-one",
            evaluatedAtUTC: fixedDate,
            issuedDistribution: dist,
            observedCycle: .tradingRange,
            cohort: cohort(),
            source: .eligible(runID: "cycle-one")
        )

        let report = ForecastAccuracyAggregator.cycleAccuracy(
            evaluations: [evaluation],
            cohort: cohort()
        )
        XCTAssertNotNil(report)
        XCTAssertEqual(report?.sampleSize, 1)
        XCTAssertNotNil(report?.confidenceInterval95)
        XCTAssertNotNil(report?.lowSampleWarning)
    }

    func testAccuracyDoesNotPoolAcrossStrategyVersions() {
        let dist = NextBarProbabilityDistribution.fromPercents(bullish: 60, bearish: 30, neutral: 10)
        let target = bar(open: 100, high: 110, low: 100, close: 108)
        var evals: [NextBarForecastEvaluation] = []
        for i in 0..<20 {
            evals.append(
                NextBarForecastEvaluation.create(
                    id: "a-\(i)",
                    evaluatedAtUTC: fixedDate,
                    issuedDistribution: dist,
                    targetBar: target,
                    cohort: cohort(strategy: "vA"),
                    source: .eligible(runID: "a-\(i)")
                )
            )
        }
        for i in 0..<20 {
            evals.append(
                NextBarForecastEvaluation.create(
                    id: "b-\(i)",
                    evaluatedAtUTC: fixedDate,
                    issuedDistribution: dist,
                    targetBar: target,
                    cohort: cohort(strategy: "vB"),
                    source: .eligible(runID: "b-\(i)")
                )
            )
        }
        let reportA = ForecastAccuracyAggregator.nextBarAccuracy(
            evaluations: evals, cohort: cohort(strategy: "vA")
        )
        XCTAssertEqual(reportA?.sampleSize, 20)
        XCTAssertEqual(reportA?.strategyVersion, "vA")
        // Asking for unknown cohort → nil
        XCTAssertNil(
            ForecastAccuracyAggregator.nextBarAccuracy(
                evaluations: evals, cohort: cohort(strategy: "vC")
            )
        )
    }

    func testCycleAccuracyIncludesClassifierVersionAndSampleSize() {
        let dist = CycleProbabilityDistribution.fromPercents([
            "spike": 5, "micro_channel": 5, "tight_channel": 5, "normal_channel": 10,
            "broad_channel": 15, "trending_tr": 10, "trading_range": 40, "extreme_tr": 10,
        ])
        var evals: [CycleForecastEvaluation] = []
        for i in 0..<20 {
            evals.append(
                CycleForecastEvaluation.create(
                    id: "cy-\(i)",
                    evaluatedAtUTC: fixedDate,
                    issuedDistribution: dist,
                    observedCycle: i < 10 ? .tradingRange : .broadChannel,
                    cohort: cohort(),
                    source: .eligible(runID: "c-\(i)")
                )
            )
        }
        let report = ForecastAccuracyAggregator.cycleAccuracy(evaluations: evals, cohort: cohort())
        XCTAssertNotNil(report)
        XCTAssertEqual(report?.sampleSize, 20)
        XCTAssertEqual(report!.hitRate, 0.5, accuracy: 1e-9)
        XCTAssertEqual(report?.classifierVersion, "market-cycle-classifier-v1")
        XCTAssertTrue(report!.summaryLine.contains("classifier market-cycle-classifier-v1"))
        XCTAssertTrue(report!.summaryLine.contains("n=20"))
        XCTAssertTrue(report!.summaryLine.contains("Brier"))
    }

    // MARK: 12 — Vocabulary separation

    func testVocabularyLabelsAreStrictlyDistinct() {
        let labels = ForecastMetricVocabulary.allPrimaryLabels
        XCTAssertEqual(Set(labels).count, labels.count, "primary labels must be unique")
        XCTAssertTrue(labels.contains(ForecastMetricVocabulary.modelForecastProbability))
        XCTAssertTrue(labels.contains(ForecastMetricVocabulary.modelConfidence))
        XCTAssertTrue(labels.contains(ForecastMetricVocabulary.nextBarForecastAccuracy))
        XCTAssertTrue(labels.contains(ForecastMetricVocabulary.cycleForecastAccuracy))
        XCTAssertTrue(labels.contains(ForecastMetricVocabulary.preliminaryReplayWinRate))

        // Qualifiers must not equate Accuracy with Confidence or Forecast Probability
        XCTAssertNotEqual(
            ForecastMetricVocabulary.modelForecastProbability,
            ForecastMetricVocabulary.modelConfidence
        )
        XCTAssertNotEqual(
            ForecastMetricVocabulary.nextBarForecastAccuracy,
            ForecastMetricVocabulary.modelForecastProbability
        )
        XCTAssertNotEqual(
            ForecastMetricVocabulary.nextBarForecastAccuracy,
            ForecastMetricVocabulary.preliminaryReplayWinRate
        )
        XCTAssertFalse(
            ForecastMetricVocabulary.accuracyQualifier.contains(ForecastMetricVocabulary.modelConfidence)
                == false && ForecastMetricVocabulary.accuracyQualifier.isEmpty
        )
    }

    func testAnalysisDisplaySeparatesConfidenceAndForecastConflict() {
        var obj = stage2Object(decision: baseDecision(direction: "做多"))
        obj["next_cycle_prediction"] = .object([
            "direction": .string("bearish"),
            "cycle": .string("broad_channel"),
            "probabilities": .object([
                "spike": .number(5), "micro_channel": .number(5), "tight_channel": .number(5),
                "normal_channel": .number(10), "broad_channel": .number(40),
                "trending_tr": .number(10), "trading_range": .number(15), "extreme_tr": .number(10),
            ]),
            "unpredictable": .bool(false),
            "reasoning": .string("bearish"),
            "features_used": .array([.string("stage1_diagnosis")]),
        ])
        let normalized = Stage2Normalizer.normalizeStage2(
            .object(obj), frame: makeFrame(), stage1: .object([:]), enableNextBarPrediction: false
        )
        let safety = ProgramSafetyGate.apply(stage2: normalized)
        var outcome = AnalysisOutcome()
        outcome.stage2 = safety.stage2
        outcome.hasReferenceTradingPlan = safety.hasReferencePlan
        let display = AnalysisDisplay(outcome: outcome)
        XCTAssertTrue(display.modelConfidenceDisclaimer.contains("模型置信度")
            || display.modelConfidenceDisclaimer.contains("Model Confidence"))
        XCTAssertTrue(display.modelForecastProbabilityDisclaimer.contains("模型预测概率")
            || display.modelForecastProbabilityDisclaimer.contains("Model Forecast Probability"))
        XCTAssertNotEqual(display.modelConfidenceDisclaimer, display.modelForecastProbabilityDisclaimer)
        XCTAssertNotNil(display.forecastConflict)
        XCTAssertFalse(display.forecastConflictNote.isEmpty)
        XCTAssertTrue(display.hasOrder || display.hasReferenceTradingPlan)
    }

    // MARK: 13 — Deleted / invalidated source excluded from accuracy

    func testDeletedOrInvalidatedSourceExcludedFromAccuracy() {
        let dist = NextBarProbabilityDistribution.fromPercents(bullish: 60, bearish: 30, neutral: 10)
        let target = bar(open: 100, high: 110, low: 100, close: 108)
        var evals: [NextBarForecastEvaluation] = []
        // 18 eligible
        for i in 0..<18 {
            evals.append(
                NextBarForecastEvaluation.create(
                    id: "e-\(i)",
                    evaluatedAtUTC: fixedDate,
                    issuedDistribution: dist,
                    targetBar: target,
                    cohort: cohort(),
                    source: .eligible(runID: "ok-\(i)")
                )
            )
        }
        // 5 deleted
        for i in 0..<5 {
            evals.append(
                NextBarForecastEvaluation.create(
                    id: "del-\(i)",
                    evaluatedAtUTC: fixedDate,
                    issuedDistribution: dist,
                    targetBar: target,
                    cohort: cohort(),
                    source: ForecastEvaluationSource(
                        analysisRunID: "del-\(i)", isDeleted: true, isInvalidated: false
                    )
                )
            )
        }
        // 5 invalidated
        for i in 0..<5 {
            evals.append(
                NextBarForecastEvaluation.create(
                    id: "inv-\(i)",
                    evaluatedAtUTC: fixedDate,
                    issuedDistribution: dist,
                    targetBar: target,
                    cohort: cohort(),
                    source: ForecastEvaluationSource(
                        analysisRunID: "inv-\(i)", isDeleted: false, isInvalidated: true
                    )
                )
            )
        }
        // Total raw = 28, eligible = 18 → deletion/invalid filtering still controls n.
        let belowFormerThreshold = ForecastAccuracyAggregator.nextBarAccuracy(
            evaluations: evals,
            cohort: cohort()
        )
        XCTAssertEqual(belowFormerThreshold?.sampleSize, 18)

        // Add 2 more eligible → 20
        for i in 18..<20 {
            evals.append(
                NextBarForecastEvaluation.create(
                    id: "e-\(i)",
                    evaluatedAtUTC: fixedDate,
                    issuedDistribution: dist,
                    targetBar: target,
                    cohort: cohort(),
                    source: .eligible(runID: "ok-\(i)")
                )
            )
        }
        let report = ForecastAccuracyAggregator.nextBarAccuracy(evaluations: evals, cohort: cohort())
        XCTAssertEqual(report?.sampleSize, 20, "deleted/invalidated must not inflate n")
    }

    // MARK: Probability score unit (proper scoring)

    func testBrierPerfectForecastIsZero() {
        let dist = NextBarProbabilityDistribution(bullish: 1, bearish: 0, neutral: 0)
        XCTAssertEqual(dist.brierScore(observed: .bullish), 0, accuracy: 1e-12)
        XCTAssertEqual(dist.brierScore(observed: .bearish), 2, accuracy: 1e-12)
    }

    func testArgmaxTieBreakBullishFirst() {
        let dist = NextBarProbabilityDistribution(bullish: 0.4, bearish: 0.4, neutral: 0.2)
        // max is 0.4 for bullish and bearish; implementation keeps first max → bullish
        XCTAssertEqual(dist.argmax, .bullish)
    }
}
