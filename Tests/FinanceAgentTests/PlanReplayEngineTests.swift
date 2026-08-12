import XCTest
@testable import FinanceAgentCore

/// Ticket 08 — deterministic Plan Replay Engine (hypothetical only; no trades/account P&L).
final class PlanReplayEngineTests: XCTestCase {

    // MARK: - Fixtures

    private let stepMs: Double = 900_000 // 15m
    /// Base open time in UTC ms (must be ≥ 1e10 so KlineBar.normalized does not treat it as seconds).
    private let t0: Double = 1_700_000_000_000

    private func bar(
        openMs: Double,
        o: Double, h: Double, l: Double, c: Double
    ) -> KlineBar {
        // Do not call normalized() here: small synthetic timestamps would be mis-scaled.
        // OHLC is already well-formed in fixtures.
        KlineBar(
            seq: 1,
            tsOpen: openMs,
            open: o, high: h, low: l, close: c,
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

    private func shortLimit(
        entry: Double = 100,
        stop: Double = 101,
        tp1: Double = 98,
        tp2: Double? = 96
    ) -> ReplayPlanInput {
        ReplayPlanInput(
            direction: .short,
            orderType: .limit,
            plannedEntry: entry,
            stop: stop,
            tp1: tp1,
            tp2: tp2
        )
    }

    private func longBreakout(
        entry: Double = 100,
        stop: Double = 99,
        tp1: Double = 102,
        tp2: Double? = 104
    ) -> ReplayPlanInput {
        ReplayPlanInput(
            direction: .long,
            orderType: .breakout,
            plannedEntry: entry,
            stop: stop,
            tp1: tp1,
            tp2: tp2
        )
    }

    private func shortBreakout(
        entry: Double = 100,
        stop: Double = 101,
        tp1: Double = 98,
        tp2: Double? = 96
    ) -> ReplayPlanInput {
        ReplayPlanInput(
            direction: .short,
            orderType: .breakout,
            plannedEntry: entry,
            stop: stop,
            tp1: tp1,
            tp2: tp2
        )
    }

    /// Flat series that never hits stop/tp for long limit filled at 100.
    private func neutralBars(count: Int, startMs: Double, mid: Double = 100.5) -> [KlineBar] {
        (0..<count).map { i in
            bar(
                openMs: startMs + Double(i) * stepMs,
                o: mid, h: mid + 0.3, l: mid - 0.3, c: mid
            )
        }
    }

    // MARK: - Hypothetical labeling / product boundary

    func testOutcomeAlwaysHypotheticalNeverActualTradeOrAccountPnL() {
        let plan = longLimit()
        let entry = bar(openMs: t0, o: 100.2, h: 100.5, l: 99.5, c: 100.1) // fills limit
        let exitBar = bar(openMs: t0 + stepMs, o: 101, h: 102.5, l: 100.8, c: 102) // TP1
        let outcome = PlanReplayEngine.evaluate(
            plan: plan,
            entryWindowBar: entry,
            postEntryBars: [exitBar]
        )
        XCTAssertTrue(outcome.isHypothetical)
        XCTAssertTrue(outcome.isGross)
        XCTAssertFalse(outcome.createsActualTrade)
        XCTAssertFalse(outcome.recordsAccountPnL)
        XCTAssertTrue(outcome.primaryPnL.isGrossHypothetical)
        XCTAssertFalse(outcome.primaryPnL.isAccountPnL)
        XCTAssertTrue(outcome.hypotheticalDisclaimer.contains("假设"))
        XCTAssertFalse(outcome.hypotheticalDisclaimer.lowercased().contains("realized trade"))
    }

    func testPolicyV1HorizonIs20AndModelCannotSupplyHorizon() {
        XCTAssertEqual(ReplayPolicyVersion.v1.holdingHorizonBars, 20)
        XCTAssertEqual(ReplayPolicyVersion.current, .v1)
        let plan = longLimit()
        let fill = ReplayFill(
            fillPrice: 100, plannedEntry: 100,
            entryBarOpenTimeUTCMs: 1, filledAtOpenGap: false
        )
        let position = ReplayPosition(plan: plan, fill: fill, policyVersion: .v1)
        // Horizon always comes from policy version, never from plan/model fields.
        XCTAssertEqual(position.holdingHorizonBars, 20)
        XCTAssertEqual(position.policyVersion.holdingHorizonBars, 20)
    }

    // MARK: - Unfilled Expiry (Entry Window = next closed bar only)

    func testUnfilledLimitLongWhenLowNeverReachesEntry() {
        let plan = longLimit(entry: 100)
        let entry = bar(openMs: t0, o: 101, h: 102, l: 100.5, c: 101.2)
        let outcome = PlanReplayEngine.evaluate(
            plan: plan,
            entryWindowBar: entry,
            postEntryBars: neutralBars(count: 5, startMs: t0 + stepMs)
        )
        XCTAssertEqual(outcome.label, .unfilled)
        XCTAssertEqual(outcome.primaryPnL.state, .unfilled)
        XCTAssertNil(outcome.primaryPnL.rMultiple)
        XCTAssertNil(outcome.fill)
        XCTAssertTrue(outcome.coverageSample.isUnfilled)
        XCTAssertFalse(outcome.coverageSample.isEligible)
    }

    func testUnfilledBreakoutLongWhenHighNeverReachesEntry() {
        let plan = longBreakout(entry: 100)
        let entry = bar(openMs: t0, o: 98, h: 99.5, l: 97.5, c: 99)
        let outcome = PlanReplayEngine.evaluate(
            plan: plan,
            entryWindowBar: entry,
            postEntryBars: []
        )
        XCTAssertEqual(outcome.label, .unfilled)
    }

    func testEntryWindowIsOnlyFirstBarLaterBarsDoNotFill() {
        // Entry window bar misses; a later bar would have filled — still unfilled.
        let plan = longLimit(entry: 100)
        let miss = bar(openMs: t0, o: 101, h: 102, l: 100.5, c: 101)
        let wouldFill = bar(openMs: t0 + stepMs, o: 100.2, h: 100.5, l: 99.0, c: 99.5)
        let outcome = PlanReplayEngine.evaluate(
            plan: plan,
            subsequentClosedBars: [miss, wouldFill]
        )
        XCTAssertEqual(outcome.label, .unfilled)
        XCTAssertNil(outcome.fill)
    }

    // MARK: - Normal fills

    func testLimitLongNormalFillAtPlannedEntry() {
        let plan = longLimit(entry: 100)
        let entry = bar(openMs: t0, o: 100.5, h: 101, l: 99.8, c: 100.2)
        let fill = PlanReplayEngine.attemptFill(plan: plan, bar: entry)
        XCTAssertEqual(fill?.fillPrice, 100)
        XCTAssertEqual(fill?.plannedEntry, 100)
        XCTAssertEqual(fill?.filledAtOpenGap, false)
    }

    func testLimitShortNormalFillAtPlannedEntry() {
        let plan = shortLimit(entry: 100)
        let entry = bar(openMs: t0, o: 99.5, h: 100.2, l: 99.0, c: 99.8)
        let fill = PlanReplayEngine.attemptFill(plan: plan, bar: entry)!
        XCTAssertEqual(fill.fillPrice, 100)
        XCTAssertFalse(fill.filledAtOpenGap)
    }

    func testBreakoutLongNormalFillAtPlannedEntry() {
        let plan = longBreakout(entry: 100)
        let entry = bar(openMs: t0, o: 99.5, h: 100.5, l: 99.2, c: 100.2)
        let fill = PlanReplayEngine.attemptFill(plan: plan, bar: entry)!
        XCTAssertEqual(fill.fillPrice, 100)
        XCTAssertFalse(fill.filledAtOpenGap)
    }

    func testBreakoutShortNormalFillAtPlannedEntry() {
        let plan = shortBreakout(entry: 100)
        let entry = bar(openMs: t0, o: 100.5, h: 100.8, l: 99.5, c: 99.8)
        let fill = PlanReplayEngine.attemptFill(plan: plan, bar: entry)!
        XCTAssertEqual(fill.fillPrice, 100)
        XCTAssertFalse(fill.filledAtOpenGap)
    }

    func testEntryWindowFillAndBothExitsWithoutLTFIsAmbiguous() {
        let outcome = PlanReplayEngine.evaluate(
            plan: longLimit(),
            entryWindowBar: bar(openMs: t0, o: 100.5, h: 102.5, l: 98.5, c: 101),
            postEntryBars: []
        )
        XCTAssertEqual(outcome.label, .pathAmbiguity)
        XCTAssertEqual(outcome.fill?.fillPrice, 100)
        XCTAssertTrue(outcome.hasPathAmbiguity)
    }

    func testEntryWindowLimitFillThenStopIsResolvedOnSameBar() {
        let outcome = PlanReplayEngine.evaluate(
            plan: longLimit(),
            entryWindowBar: bar(openMs: t0, o: 100.5, h: 101, l: 98.5, c: 99),
            postEntryBars: []
        )
        XCTAssertEqual(outcome.label, .loss)
        XCTAssertEqual(outcome.exit?.reason, .stop)
        XCTAssertEqual(outcome.exit?.barsHeld, 0)
    }

    func testEntryWindowBreakoutFillThenTP1IsResolvedOnSameBar() {
        let outcome = PlanReplayEngine.evaluate(
            plan: longBreakout(),
            entryWindowBar: bar(openMs: t0, o: 99.5, h: 102.5, l: 99.2, c: 102),
            postEntryBars: []
        )
        XCTAssertEqual(outcome.label, .win)
        XCTAssertEqual(outcome.exit?.reason, .tp1)
        XCTAssertEqual(outcome.exit?.barsHeld, 0)
    }

    // MARK: - Gap-aware entry fills (ADR-0021)

    func testLimitLongFavorableGapFillsAtOpen() {
        let plan = longLimit(entry: 100)
        // Opens through limit favorably (open < entry), low also below entry.
        let entry = bar(openMs: t0, o: 99.2, h: 100.5, l: 99.0, c: 100.0)
        let fill = PlanReplayEngine.attemptFill(plan: plan, bar: entry)!
        XCTAssertEqual(fill.fillPrice, 99.2)
        XCTAssertTrue(fill.filledAtOpenGap)
    }

    func testLimitShortFavorableGapFillsAtOpen() {
        let plan = shortLimit(entry: 100)
        let entry = bar(openMs: t0, o: 100.8, h: 101.0, l: 99.5, c: 100.2)
        let fill = PlanReplayEngine.attemptFill(plan: plan, bar: entry)!
        XCTAssertEqual(fill.fillPrice, 100.8)
        XCTAssertTrue(fill.filledAtOpenGap)
    }

    func testBreakoutLongAdverseGapFillsAtOpen() {
        let plan = longBreakout(entry: 100)
        // Opens beyond trigger adversely (open > entry).
        let entry = bar(openMs: t0, o: 100.7, h: 101.2, l: 100.5, c: 101.0)
        let fill = PlanReplayEngine.attemptFill(plan: plan, bar: entry)!
        XCTAssertEqual(fill.fillPrice, 100.7)
        XCTAssertTrue(fill.filledAtOpenGap)
    }

    func testBreakoutShortAdverseGapFillsAtOpen() {
        let plan = shortBreakout(entry: 100)
        let entry = bar(openMs: t0, o: 99.3, h: 99.5, l: 98.8, c: 99.0)
        let fill = PlanReplayEngine.attemptFill(plan: plan, bar: entry)!
        XCTAssertEqual(fill.fillPrice, 99.3)
        XCTAssertTrue(fill.filledAtOpenGap)
    }

    // MARK: - Position continues after plan / entry window expiry

    func testFilledPositionContinuesIndependentlyAfterEntryWindow() {
        let plan = longLimit(entry: 100, stop: 99, tp1: 102)
        let entry = bar(openMs: t0, o: 100.2, h: 100.5, l: 99.7, c: 100.1) // fill
        // Plan expired after entry bar; TP1 hits several bars later.
        var post: [KlineBar] = neutralBars(count: 3, startMs: t0 + stepMs)
        post.append(bar(openMs: t0 + 4 * stepMs, o: 101, h: 102.5, l: 100.9, c: 102.2))
        let outcome = PlanReplayEngine.evaluate(
            plan: plan,
            entryWindowBar: entry,
            postEntryBars: post
        )
        XCTAssertEqual(outcome.label, .win)
        XCTAssertNotNil(outcome.position)
        XCTAssertEqual(outcome.exit?.barsHeld, 4)
        XCTAssertEqual(outcome.exit?.reason, .tp1)
    }

    // MARK: - TP1 full exit / Primary P&L in R

    func testTP1FullExitPrimaryPnLInRLong() {
        let plan = longLimit(entry: 100, stop: 99, tp1: 102) // 1R = 1.0
        let entry = bar(openMs: t0, o: 100.2, h: 100.5, l: 99.8, c: 100.1)
        let tp = bar(openMs: t0 + stepMs, o: 101, h: 102.2, l: 100.9, c: 102)
        let outcome = PlanReplayEngine.evaluate(
            plan: plan,
            entryWindowBar: entry,
            postEntryBars: [tp]
        )
        XCTAssertEqual(outcome.label, .win)
        XCTAssertEqual(outcome.primaryPnL.state, .profit)
        XCTAssertEqual(outcome.exit?.reason, .tp1)
        XCTAssertEqual(outcome.exit?.exitPrice, 102)
        XCTAssertEqual(outcome.primaryPnL.rMultiple!, 2.0, accuracy: 1e-9) // (102-100)/1
    }

    func testStopExitPrimaryPnLMinusOneRWhenFillAtEntry() {
        let plan = longLimit(entry: 100, stop: 99, tp1: 102)
        let entry = bar(openMs: t0, o: 100.2, h: 100.5, l: 99.8, c: 100.1)
        let stopBar = bar(openMs: t0 + stepMs, o: 100, h: 100.2, l: 98.8, c: 99.2)
        let outcome = PlanReplayEngine.evaluate(
            plan: plan,
            entryWindowBar: entry,
            postEntryBars: [stopBar]
        )
        XCTAssertEqual(outcome.label, .loss)
        XCTAssertEqual(outcome.primaryPnL.state, .loss)
        XCTAssertEqual(outcome.exit?.exitPrice, 99)
        XCTAssertEqual(outcome.primaryPnL.rMultiple!, -1.0, accuracy: 1e-9)
    }

    func testShortTP1AndStopRMultiples() {
        let plan = shortLimit(entry: 100, stop: 101, tp1: 98) // 1R = 1
        let entry = bar(openMs: t0, o: 99.8, h: 100.2, l: 99.5, c: 99.9)
        let tp = bar(openMs: t0 + stepMs, o: 99, h: 99.2, l: 97.5, c: 98)
        let win = PlanReplayEngine.evaluate(plan: plan, entryWindowBar: entry, postEntryBars: [tp])
        XCTAssertEqual(win.label, .win)
        XCTAssertEqual(win.primaryPnL.rMultiple!, 2.0, accuracy: 1e-9) // (100-98)/1

        let stopBar = bar(openMs: t0 + stepMs, o: 100.2, h: 101.5, l: 100.1, c: 101.2)
        let loss = PlanReplayEngine.evaluate(plan: plan, entryWindowBar: entry, postEntryBars: [stopBar])
        XCTAssertEqual(loss.label, .loss)
        XCTAssertEqual(loss.primaryPnL.rMultiple!, -1.0, accuracy: 1e-9)
    }

    // MARK: - Gap-aware exits (ADR-0022)

    func testStopGapExitsAtOpenMayLoseMoreThanOneR() {
        let plan = longLimit(entry: 100, stop: 99, tp1: 102)
        let entry = bar(openMs: t0, o: 100.2, h: 100.5, l: 99.8, c: 100.1)
        // Gaps through stop: open 98.5 < stop 99
        let gapStop = bar(openMs: t0 + stepMs, o: 98.5, h: 98.8, l: 98.0, c: 98.2)
        let outcome = PlanReplayEngine.evaluate(
            plan: plan,
            entryWindowBar: entry,
            postEntryBars: [gapStop]
        )
        XCTAssertEqual(outcome.label, .loss)
        XCTAssertEqual(outcome.exit?.exitPrice, 98.5)
        XCTAssertTrue(outcome.exit?.exitedAtOpenGap == true)
        // (98.5 - 100) / 1 = -1.5R < -1R
        XCTAssertEqual(outcome.primaryPnL.rMultiple!, -1.5, accuracy: 1e-9)
        XCTAssertLessThan(outcome.primaryPnL.rMultiple!, -1.0)
    }

    func testTP1GapExitsAtOpenMayGainMoreThanPlannedTP1R() {
        let plan = longLimit(entry: 100, stop: 99, tp1: 102) // planned +2R at TP1
        let entry = bar(openMs: t0, o: 100.2, h: 100.5, l: 99.8, c: 100.1)
        // Gaps through TP1: open 103 > tp1 102
        let gapTP = bar(openMs: t0 + stepMs, o: 103, h: 103.5, l: 102.8, c: 103.2)
        let outcome = PlanReplayEngine.evaluate(
            plan: plan,
            entryWindowBar: entry,
            postEntryBars: [gapTP]
        )
        XCTAssertEqual(outcome.label, .win)
        XCTAssertEqual(outcome.exit?.exitPrice, 103)
        XCTAssertTrue(outcome.exit?.exitedAtOpenGap == true)
        XCTAssertEqual(outcome.primaryPnL.rMultiple!, 3.0, accuracy: 1e-9)
        XCTAssertGreaterThan(outcome.primaryPnL.rMultiple!, 2.0)
    }

    func testShortStopGapAndTP1Gap() {
        let plan = shortLimit(entry: 100, stop: 101, tp1: 98)
        let entry = bar(openMs: t0, o: 99.8, h: 100.2, l: 99.5, c: 99.9)

        let gapStop = bar(openMs: t0 + stepMs, o: 101.5, h: 101.8, l: 101.2, c: 101.4)
        let loss = PlanReplayEngine.evaluate(plan: plan, entryWindowBar: entry, postEntryBars: [gapStop])
        XCTAssertEqual(loss.exit?.exitPrice, 101.5)
        XCTAssertEqual(loss.primaryPnL.rMultiple!, -1.5, accuracy: 1e-9)

        let gapTP = bar(openMs: t0 + stepMs, o: 97, h: 97.5, l: 96.5, c: 97.2)
        let win = PlanReplayEngine.evaluate(plan: plan, entryWindowBar: entry, postEntryBars: [gapTP])
        XCTAssertEqual(win.exit?.exitPrice, 97)
        XCTAssertEqual(win.primaryPnL.rMultiple!, 3.0, accuracy: 1e-9)
    }

    func testFavorableLimitFillImprovesStopRLossMagnitude() {
        // Fill at 99.5 via gap; stop at 99 → loss only 0.5R if stop hit at stop.
        let plan = longLimit(entry: 100, stop: 99, tp1: 102)
        let entry = bar(openMs: t0, o: 99.5, h: 100, l: 99.4, c: 99.8)
        let stopBar = bar(openMs: t0 + stepMs, o: 99.8, h: 99.9, l: 98.9, c: 99.1)
        let outcome = PlanReplayEngine.evaluate(
            plan: plan,
            entryWindowBar: entry,
            postEntryBars: [stopBar]
        )
        XCTAssertEqual(outcome.fill?.fillPrice, 99.5)
        // R still defined by planned entry: 1R = |100-99| = 1
        // PnL from fill: (99 - 99.5) / 1 = -0.5R
        XCTAssertEqual(outcome.primaryPnL.rMultiple!, -0.5, accuracy: 1e-9)
    }

    // MARK: - TP2 Extended Target Hit (does not change Primary)

    func testTP2IsExtendedTargetOnlyPrimaryUsesTP1() {
        let plan = longLimit(entry: 100, stop: 99, tp1: 102, tp2: 104)
        let entry = bar(openMs: t0, o: 100.2, h: 100.5, l: 99.8, c: 100.1)
        // Bar runs through TP1 to TP2: primary exits at TP1, extended hit recorded.
        let run = bar(openMs: t0 + stepMs, o: 101, h: 104.5, l: 100.9, c: 104)
        let outcome = PlanReplayEngine.evaluate(
            plan: plan,
            entryWindowBar: entry,
            postEntryBars: [run]
        )
        XCTAssertEqual(outcome.label, .win)
        XCTAssertEqual(outcome.exit?.reason, .tp1)
        XCTAssertEqual(outcome.exit?.exitPrice, 102) // primary still TP1 full exit
        XCTAssertEqual(outcome.primaryPnL.rMultiple!, 2.0, accuracy: 1e-9)
        XCTAssertNotNil(outcome.extendedTargetHit)
        XCTAssertEqual(outcome.extendedTargetHit?.tp2Price, 104)
    }

    func testTP2GapThroughPrimaryStillTP1OpenExitAndExtendedHit() {
        let plan = longLimit(entry: 100, stop: 99, tp1: 102, tp2: 104)
        let entry = bar(openMs: t0, o: 100.2, h: 100.5, l: 99.8, c: 100.1)
        // Gap open beyond TP2 → exit at open for TP1 rule; extended hit also true.
        let gap = bar(openMs: t0 + stepMs, o: 105, h: 105.5, l: 104.5, c: 105.2)
        let outcome = PlanReplayEngine.evaluate(
            plan: plan,
            entryWindowBar: entry,
            postEntryBars: [gap]
        )
        XCTAssertEqual(outcome.label, .win)
        XCTAssertEqual(outcome.exit?.exitPrice, 105) // gap through TP1 → open
        XCTAssertEqual(outcome.primaryPnL.rMultiple!, 5.0, accuracy: 1e-9)
        XCTAssertNotNil(outcome.extendedTargetHit)
    }

    func testStopBeforeTP2DoesNotRecordExtendedHit() {
        let plan = longLimit(entry: 100, stop: 99, tp1: 102, tp2: 104)
        let entry = bar(openMs: t0, o: 100.2, h: 100.5, l: 99.8, c: 100.1)
        let stopBar = bar(openMs: t0 + stepMs, o: 100, h: 100.5, l: 98.5, c: 99)
        let outcome = PlanReplayEngine.evaluate(
            plan: plan,
            entryWindowBar: entry,
            postEntryBars: [stopBar]
        )
        XCTAssertEqual(outcome.label, .loss)
        XCTAssertNil(outcome.extendedTargetHit)
    }

    // MARK: - Timeout (20 bars)

    func testTimeoutAfterExactly20HoldingBars() {
        let plan = longLimit(entry: 100, stop: 99, tp1: 102)
        let entry = bar(openMs: t0, o: 100.2, h: 100.5, l: 99.8, c: 100.1)
        let post = neutralBars(count: 20, startMs: t0 + stepMs, mid: 100.5)
        let outcome = PlanReplayEngine.evaluate(
            plan: plan,
            entryWindowBar: entry,
            postEntryBars: post,
            policy: .v1
        )
        XCTAssertEqual(outcome.label, .timedOut)
        XCTAssertEqual(outcome.primaryPnL.state, .timedOut)
        XCTAssertNil(outcome.primaryPnL.rMultiple)
        XCTAssertTrue(outcome.coverageSample.isTimedOut)
        XCTAssertTrue(outcome.coverageSample.isEligible)
        XCTAssertTrue(outcome.coverageSample.isPathResolved)
    }

    func testNoTimeoutBefore20BarsIsIncomplete() {
        let plan = longLimit(entry: 100, stop: 99, tp1: 102)
        let entry = bar(openMs: t0, o: 100.2, h: 100.5, l: 99.8, c: 100.1)
        let post = neutralBars(count: 19, startMs: t0 + stepMs, mid: 100.5)
        let outcome = PlanReplayEngine.evaluate(
            plan: plan,
            entryWindowBar: entry,
            postEntryBars: post
        )
        XCTAssertEqual(outcome.label, .incomplete)
        XCTAssertEqual(outcome.primaryPnL.state, .incomplete)
        XCTAssertFalse(outcome.coverageSample.isEligible)
    }

    func testHorizonIgnoresBarsBeyond20() {
        let plan = longLimit(entry: 100, stop: 99, tp1: 102)
        let entry = bar(openMs: t0, o: 100.2, h: 100.5, l: 99.8, c: 100.1)
        var post = neutralBars(count: 20, startMs: t0 + stepMs, mid: 100.5)
        // Bar 21 would hit TP1 — must not count after horizon.
        post.append(bar(openMs: t0 + 21 * stepMs, o: 101, h: 103, l: 100.9, c: 102.5))
        let outcome = PlanReplayEngine.evaluate(
            plan: plan,
            entryWindowBar: entry,
            postEntryBars: post
        )
        XCTAssertEqual(outcome.label, .timedOut)
        XCTAssertNil(outcome.exit)
    }

    // MARK: - Path resolution & Path Ambiguity

    func testSameBarStopAndTP1WithoutLTFIsPathAmbiguity() {
        let plan = longLimit(entry: 100, stop: 99, tp1: 102)
        let entry = bar(openMs: t0, o: 100.2, h: 100.5, l: 99.8, c: 100.1)
        // Same bar touches both stop and TP1.
        let wide = bar(openMs: t0 + stepMs, o: 100.5, h: 102.5, l: 98.5, c: 101)
        let outcome = PlanReplayEngine.evaluate(
            plan: plan,
            entryWindowBar: entry,
            postEntryBars: [wide],
            lowerTimeframeBarsByParentOpenMs: [:]
        )
        XCTAssertEqual(outcome.label, .pathAmbiguity)
        XCTAssertEqual(outcome.primaryPnL.state, .uncertain)
        XCTAssertNil(outcome.primaryPnL.rMultiple)
        XCTAssertTrue(outcome.hasPathAmbiguity)
        XCTAssertTrue(outcome.coverageSample.isEligible)
        XCTAssertTrue(outcome.coverageSample.isPathAmbiguous)
        XCTAssertFalse(outcome.coverageSample.isPathResolved)
        XCTAssertNil(outcome.exit)
    }

    func testLTFResolvesStopBeforeTP1() {
        let plan = longLimit(entry: 100, stop: 99, tp1: 102)
        let entry = bar(openMs: t0, o: 100.2, h: 100.5, l: 99.8, c: 100.1)
        let parentMs = t0 + stepMs
        let wide = bar(openMs: parentMs, o: 100.5, h: 102.5, l: 98.5, c: 101)
        // LTF: first dips to stop, then later would reach TP1.
        let ltf: [KlineBar] = [
            bar(openMs: parentMs, o: 100.5, h: 100.6, l: 98.8, c: 99.0), // stop first
            bar(openMs: parentMs + 60_000, o: 99.0, h: 103, l: 98.9, c: 102.5),
        ]
        let outcome = PlanReplayEngine.evaluate(
            plan: plan,
            entryWindowBar: entry,
            postEntryBars: [wide],
            lowerTimeframeBarsByParentOpenMs: [parentMs: ltf]
        )
        XCTAssertEqual(outcome.label, .loss)
        XCTAssertEqual(outcome.exit?.reason, .stop)
        XCTAssertEqual(outcome.primaryPnL.state, .loss)
        XCTAssertFalse(outcome.hasPathAmbiguity)
    }

    func testLTFResolvesTP1BeforeStop() {
        let plan = longLimit(entry: 100, stop: 99, tp1: 102)
        let entry = bar(openMs: t0, o: 100.2, h: 100.5, l: 99.8, c: 100.1)
        let parentMs = t0 + stepMs
        let wide = bar(openMs: parentMs, o: 100.5, h: 102.5, l: 98.5, c: 99)
        let ltf: [KlineBar] = [
            bar(openMs: parentMs, o: 100.5, h: 102.5, l: 100.4, c: 102.2), // TP1 first
            bar(openMs: parentMs + 60_000, o: 102.2, h: 102.3, l: 98.5, c: 99.0),
        ]
        let outcome = PlanReplayEngine.evaluate(
            plan: plan,
            entryWindowBar: entry,
            postEntryBars: [wide],
            lowerTimeframeBarsByParentOpenMs: [parentMs: ltf]
        )
        XCTAssertEqual(outcome.label, .win)
        XCTAssertEqual(outcome.exit?.reason, .tp1)
        XCTAssertEqual(outcome.exit?.exitPrice, 102)
    }

    func testLTFBarAlsoAmbiguousRemainsPathAmbiguity() {
        let plan = longLimit(entry: 100, stop: 99, tp1: 102)
        let entry = bar(openMs: t0, o: 100.2, h: 100.5, l: 99.8, c: 100.1)
        let parentMs = t0 + stepMs
        let wide = bar(openMs: parentMs, o: 100.5, h: 102.5, l: 98.5, c: 101)
        // Single LTF bar still spans both levels → unresolved.
        let ltf = [bar(openMs: parentMs, o: 100.5, h: 102.5, l: 98.5, c: 101)]
        let outcome = PlanReplayEngine.evaluate(
            plan: plan,
            entryWindowBar: entry,
            postEntryBars: [wide],
            lowerTimeframeBarsByParentOpenMs: [parentMs: ltf]
        )
        XCTAssertEqual(outcome.label, .pathAmbiguity)
        XCTAssertTrue(outcome.coverageSample.isPathAmbiguous)
    }

    // MARK: - Replay Coverage aggregation

    func testReplayCoverageIncludesAmbiguousInDenominator() {
        let plan = longLimit()
        let entryFill = bar(openMs: t0, o: 100.2, h: 100.5, l: 99.8, c: 100.1)

        let win = PlanReplayEngine.evaluate(
            plan: plan,
            entryWindowBar: entryFill,
            postEntryBars: [bar(openMs: t0 + stepMs, o: 101, h: 102.5, l: 100.9, c: 102)]
        )
        let amb = PlanReplayEngine.evaluate(
            plan: plan,
            entryWindowBar: entryFill,
            postEntryBars: [bar(openMs: t0 + stepMs, o: 100.5, h: 103, l: 98, c: 101)]
        )
        let unfilled = PlanReplayEngine.evaluate(
            plan: plan,
            entryWindowBar: bar(openMs: t0, o: 101, h: 102, l: 100.5, c: 101),
            postEntryBars: []
        )
        let coverage = ReplayCoverage.aggregate([
            win.coverageSample,
            amb.coverageSample,
            unfilled.coverageSample,
        ])
        XCTAssertEqual(coverage.eligibleCount, 2) // win + amb
        XCTAssertEqual(coverage.pathResolvedCount, 1)
        XCTAssertEqual(coverage.pathAmbiguousCount, 1)
        XCTAssertEqual(coverage.unfilledCount, 1)
        XCTAssertEqual(coverage.coverageRatio!, 0.5, accuracy: 1e-12)
    }

    // MARK: - fromReference + presentation

    func testFromReferenceParsesChinesePlanFields() {
        let plan = ReplayPlanInput.fromReference(
            orderType: "限价单",
            direction: "做多",
            entry: 100,
            stop: 99,
            tp1: 102,
            tp2: 104
        )
        XCTAssertEqual(plan?.orderType, .limit)
        XCTAssertEqual(plan?.direction, .long)
        XCTAssertEqual(plan!.oneR, 1.0, accuracy: 1e-12)
    }

    func testFromReferenceRejectsNoOrderAndMarket() {
        XCTAssertNil(ReplayPlanInput.fromReference(
            orderType: "不下单", direction: "做多", entry: 100, stop: 99, tp1: 102
        ))
        XCTAssertNil(ReplayPlanInput.fromReference(
            orderType: "市价单", direction: "做多", entry: 100, stop: 99, tp1: 102
        ))
    }

    func testPresentationJSONMarksHypotheticalAndGross() {
        let plan = longLimit()
        let entry = bar(openMs: t0, o: 100.2, h: 100.5, l: 99.8, c: 100.1)
        let tp = bar(openMs: t0 + stepMs, o: 101, h: 102.5, l: 100.9, c: 102)
        let outcome = PlanReplayEngine.evaluate(
            plan: plan, entryWindowBar: entry, postEntryBars: [tp]
        )
        let json = PlanReplayPresentation.asJSON(outcome)
        let obj = json.objectValue!
        XCTAssertEqual(obj["is_hypothetical"]?.boolValue, true)
        XCTAssertEqual(obj["is_gross"]?.boolValue, true)
        XCTAssertEqual(obj["creates_actual_trade"]?.boolValue, false)
        XCTAssertEqual(obj["records_account_pnl"]?.boolValue, false)
        XCTAssertEqual(obj["replay_policy_version"]?.stringValue, "replay-policy-v1")
        XCTAssertEqual(obj["holding_horizon_bars"]?.doubleValue, 20)
        XCTAssertEqual(obj["label"]?.stringValue, "win")
        XCTAssertNotNil(obj["disclaimer"]?.stringValue)
    }

    func testFormatRMultiple() {
        XCTAssertEqual(PlanReplayPresentation.formatRMultiple(1.5), "+1.50R")
        XCTAssertEqual(PlanReplayPresentation.formatRMultiple(-1), "-1.00R")
        XCTAssertEqual(PlanReplayPresentation.formatRMultiple(nil), "—")
    }

    // MARK: - Convenience subsequentClosedBars API

    func testSubsequentBarsConvenienceSplitsEntryWindow() {
        let plan = longLimit()
        let b0 = bar(openMs: t0, o: 100.2, h: 100.5, l: 99.8, c: 100.1)
        let b1 = bar(openMs: t0 + stepMs, o: 101, h: 102.5, l: 100.9, c: 102)
        let outcome = PlanReplayEngine.evaluate(plan: plan, subsequentClosedBars: [b0, b1])
        XCTAssertEqual(outcome.label, .win)
        XCTAssertEqual(outcome.fill?.entryBarOpenTimeUTCMs, t0)
    }

    // MARK: - Incomplete vs timeout edge

    func testEmptySubsequentBarsWithNoFillIsUnfilled() {
        let plan = longLimit()
        let outcome = PlanReplayEngine.evaluate(plan: plan, subsequentClosedBars: [])
        XCTAssertEqual(outcome.label, .unfilled)
    }

    func testFillWithZeroPostBarsIsIncompleteNotTimeout() {
        let plan = longLimit()
        let entry = bar(openMs: t0, o: 100.2, h: 100.5, l: 99.8, c: 100.1)
        let outcome = PlanReplayEngine.evaluate(
            plan: plan, entryWindowBar: entry, postEntryBars: []
        )
        XCTAssertEqual(outcome.label, .incomplete)
        XCTAssertNotNil(outcome.position)
        XCTAssertEqual(outcome.position?.holdingHorizonBars, 20)
    }
}
