import XCTest
@testable import FinanceAgentCore

final class PromptAndFeatureCaliberTests: XCTestCase {

    // MARK: - FA_desktop#17: Geometry table truncates to 40 rows after full-window computation

    func testPromptAssemblerTruncatesGeometryTableTo40RowsWhileKeepingFullKlineTable() throws {
        let fullFrame = makeFrame(count: 120) { index, bar in
            // Make K41 an oversized range so K40 is classified as `inside` only when
            // multi-bar geometry features are computed on the full 120-bar window first.
            if index == 39 { // seq 40
                bar.high = 105.0
                bar.low = 95.0
                bar.open = 96.0
                bar.close = 104.0
            } else if index == 40 { // seq 41 (previous bar to K40)
                bar.high = 120.0
                bar.low = 80.0
                bar.open = 90.0
                bar.close = 110.0
            }
        }
        let truncated40OnlyFrame = KlineFrame(
            symbol: fullFrame.symbol,
            timeframe: fullFrame.timeframe,
            bars: Array(fullFrame.bars.prefix(40)),
            indicators: computeIndicators(bars: Array(fullFrame.bars.prefix(40))),
            snapshotTsLocalMs: fullFrame.snapshotTsLocalMs
        )

        // Pre- truncating the bars before computing geometry would misclassify K40 as trend_bull;
        // computing on the full frame and then taking 40 rows preserves K40 = inside.
        XCTAssertEqual(KlineFeatures.computeKlineGeometryFeatures(truncated40OnlyFrame).last?.barType, "trend_bull")
        XCTAssertEqual(KlineFeatures.computeKlineGeometryFeatures(fullFrame, limit: 40).last?.barType, "inside")

        let expectedTable = KlineFeatures.renderKlineFeatureTable(fullFrame, limit: 40)
        XCTAssertTrue(expectedTable.contains("（几何特征：最近 40 根已收盘 K 线；"))
        XCTAssertTrue(expectedTable.contains("\n40   | inside"))
        XCTAssertFalse(expectedTable.contains("\n41   |"))

        let assembler = PromptAssembler()
        var settings = AppSettings()
        settings.provider.baseURL = ProviderKind.openai.defaultBaseURL
        settings.provider.model = ProviderKind.openai.defaultModel

        let stage1 = assembler.buildStage1(frame: fullFrame, settings: settings)
        let stage1User = try XCTUnwrap(stage1.last?.content)
        XCTAssertTrue(stage1User.contains(expectedTable))
        XCTAssertTrue(stage1User.contains("\n120  | "), "Kline data table must still carry the full 120-bar window")

        let stage2 = assembler.buildStage2(
            stage1Messages: stage1,
            stage1JSON: .object(["gate_result": .string("proceed")]),
            frame: fullFrame,
            strategyFiles: [],
            settings: settings
        )
        let stage2User = try XCTUnwrap(stage2.last?.content)
        XCTAssertTrue(stage2User.contains(expectedTable))
        XCTAssertTrue(stage2User.contains("\n120  | "), "Standalone Stage 2 Kline data table must remain untruncated")
    }

    func testGeometryTableHeaderReportsActualBarCountWhenWindowIsShorterThanLimit() {
        let shortFrame = makeFrame(count: 25)
        let rendered = KlineFeatures.renderKlineFeatureTable(shortFrame, limit: MarketFeatures.defaultLookback)
        XCTAssertTrue(rendered.contains("（几何特征：最近 25 根已收盘 K 线；"), rendered)
    }

    // MARK: - FA_desktop#18: Pullback metrics anchor on newest pivot (index 0, <=)

    func testPullbackMetricsAnchorOnNewestPivotInsteadOfOldestWindowEdge() throws {
        // Construct a 40-bar newest-first series where:
        // - Oldest pivot at K35 (index 34) is a deep low at 70.0
        // - Intermediate high pivot at K20 (index 19) is 110.0
        // - Newest pivot at K6 (index 5) is a recent swing high at 130.0
        // - Latest closed bar K1 (index 0) closes at 124.0
        let frame = makeFrame(count: 40) { index, bar in
            let seq = index + 1
            let price: Double
            switch seq {
            case 1...5:
                // Pullback from K6 (130) down to K1 (124): monotonically rising as seq approaches 6
                // so K1..K5 has no local high, and K1 is a boundary low only if lower than K2 — keep K2 slightly lower or monotonic.
                price = 124.0 + Double(seq - 1) * 1.0 // K1=124 (boundary low! Wait: keep K1 > K2 so K1 is NOT a low pivot!)
            case 6:
                price = 130.0 // Local high pivot at K6 (neighbors K5=128, K7=125)
            case 7...34:
                // Monotonic descent from K6 (130) down toward K35 (70) so no intermediate pivots exist
                price = 125.0 - Double(seq - 7) * 1.8
            case 35:
                price = 70.0 // Local low pivot at K35 (neighbors K34=76.4, K36=75)
            default:
                price = 75.0 + Double(seq - 36) * 2.0 // Rises into older bars K36..K40
            }
            bar.open = price
            bar.close = price
            bar.high = price + 1.0
            bar.low = price - 1.0
        }
        // Adjust K1 & K2 so K1..K5 descend smoothly from K6 without creating a boundary low at K1 or K2:
        // K6=(129..131), K5=(127..129), K4=(126..128), K3=(125..127), K2=(123..126), K1=(123..125, close=124).
        // Because K1.low == K2.low (123.0) and K1.high < K2.high < K3.high < ... < K6.high,
        // neither K1 nor K2..K5 is a local high or low pivot; K6 is the newest pivot.
        var bars = frame.bars
        bars[1].high = 126.0
        bars[1].low = 123.0
        bars[0].high = 125.0
        bars[0].low = 123.0
        bars[0].open = 124.0
        bars[0].close = 124.0
        let adjusted = KlineFrame(
            symbol: frame.symbol,
            timeframe: frame.timeframe,
            bars: bars,
            indicators: computeIndicators(bars: bars),
            snapshotTsLocalMs: frame.snapshotTsLocalMs
        )

        let features = MarketFeatures.computeSimpleMarketFeatures(adjusted)
        let firstHigh = try XCTUnwrap(features.swings.first { $0.kind == "high" })
        XCTAssertEqual(firstHigh.seq, 6, "Newest high pivot must be K6")
        XCTAssertEqual(features.swings.first?.seq, 6, "Newest overall pivot must be K6, not K1 or K35")

        let atr = try XCTUnwrap(adjusted.indicators.atr14.first)
        let expectedDepth = ((firstHigh.price - 124.0) / atr * 1000).rounded() / 1000
        XCTAssertEqual(features.pullbackBars, 5, "Pullback from K6 to K1 lasts 5 bars (seq - 1), not oldest-pivot bars")
        XCTAssertEqual(try XCTUnwrap(features.pullbackDepthAtr), expectedDepth, accuracy: 1e-6)
    }

    // MARK: - Helpers

    private func makeFrame(
        count: Int,
        mutate: ((Int, inout KlineBar) -> Void)? = nil
    ) -> KlineFrame {
        let bars: [KlineBar] = (0..<count).map { index in
            let base = 100.0 + Double(count - index) * 0.2
            var bar = KlineBar(
                seq: index + 1,
                tsOpen: Double(1_700_000_000 - index * 86_400) * 1_000,
                open: base - 0.3,
                high: base + 0.6,
                low: base - 0.6,
                close: base + 0.3,
                volume: 1_000,
                closed: true
            )
            mutate?(index, &bar)
            return bar
        }
        return KlineFrame(
            symbol: "TEST",
            timeframe: "1D",
            bars: bars,
            indicators: computeIndicators(bars: bars),
            snapshotTsLocalMs: 1_700_000_000_000
        )
    }
}
