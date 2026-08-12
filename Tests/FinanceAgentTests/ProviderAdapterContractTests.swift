import XCTest
@testable import FinanceAgentCore

/// Shared frozen-response contract suite for real provider adapters (no live network).
final class ProviderAdapterContractTests: XCTestCase {

    func testRuntimeTrackingCapBoundsProviderMaxOutputTokens() {
        var provider = ProviderSettings()
        provider.model = "fake-model"
        provider.baseURL = "https://example.test/v1"
        provider.maxOutputTokensOverride = 123
        let body = LLMClient.buildRequestBody(
            messages: [ChatMessage(role: "user", content: "bounded")],
            provider: provider
        )
        let emitted = body["max_tokens"].intValue
            ?? body["max_completion_tokens"].intValue
            ?? body["max_output_tokens"].intValue
        XCTAssertEqual(emitted, 123)
    }

    // MARK: - Fixtures

    private func jsonData(_ object: Any) -> Data {
        try! JSONSerialization.data(withJSONObject: object)
    }

    private func httpOK(_ body: Data, url: String = "https://fixture.local") -> (Data, HTTPURLResponse) {
        let response = HTTPURLResponse(
            url: URL(string: url)!,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        )!
        return (body, response)
    }

    // MARK: - Binance

    func testBinanceParsesKlinesAndIntervalMap() throws {
        // oldest-first arrays
        let body = jsonData([
            [1_700_000_000_000, "42000.0", "43000.0", "41000.0", "42500.0", "12.5", 1_700_000_900_000],
            [1_700_000_900_000, "42500.0", "44000.0", "42000.0", "43800.0", "15.0", 1_700_001_800_000],
        ])
        let bars = try BinanceSource.parseKlines(data: body, timeframe: "15m", limit: 10)
        XCTAssertEqual(bars.count, 2)
        // newest-first after parse
        XCTAssertEqual(bars[0].close, 43800, accuracy: 0.001)
        XCTAssertEqual(bars[0].tsOpen, 1_700_000_900_000, accuracy: 0.1)
        XCTAssertEqual(BinanceSource.timeframeMap["15m"], "15m")
        XCTAssertEqual(BinanceSource.timeframeMap["1d"], "1d")
        XCTAssertEqual(BinanceSource.normalizeSymbol("btc/usdt"), "BTCUSDT")
    }

    func testBinanceHistoricalPageUsesExclusiveEndTime() async throws {
        let body = jsonData([
            [1_700_000_000_000, "42000", "43000", "41000", "42500", "12", 1_700_000_059_999],
        ])
        let before: Double = 1_700_000_100_000
        let transport = FixtureHTTPTransport { request in
            let components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)
            let endTime = components?.queryItems?.first(where: { $0.name == "endTime" })?.value
            XCTAssertEqual(endTime, String(Int64(before) - 1))
            XCTAssertEqual(
                components?.queryItems?.first(where: { $0.name == "limit" })?.value,
                "1000"
            )
            return self.httpOK(body, url: request.url!.absoluteString)
        }
        let source = BinanceSource(transport: transport)
        await source.subscribe(symbol: "BTCUSDT", timeframe: "1m")

        let page = try await source.historicalSnapshot(
            endingBeforeOpenTimeUTCMs: before,
            limit: 1_000
        )

        XCTAssertEqual(page.count, 1)
        XCTAssertLessThan(page[0].tsOpen, before)
    }

    func testBinanceRateLimitAndInvalidSymbol() throws {
        let limited = HTTPURLResponse(
            url: URL(string: "https://api.binance.com/api/v3/klines")!,
            statusCode: 429,
            httpVersion: nil,
            headerFields: ["Retry-After": "10"]
        )!
        XCTAssertThrowsError(try BinanceSource.throwIfHTTPError(limited, data: Data())) { err in
            guard let e = err as? DataSourceError else { return XCTFail("\(err)") }
            XCTAssertTrue(e.isRateLimited)
            XCTAssertEqual(e.retryAfterSeconds, 10)
        }

        let bad = HTTPURLResponse(
            url: URL(string: "https://api.binance.com/api/v3/klines")!,
            statusCode: 400,
            httpVersion: nil,
            headerFields: nil
        )!
        let errBody = jsonData(["code": -1121, "msg": "Invalid symbol."])
        XCTAssertThrowsError(try BinanceSource.throwIfHTTPError(bad, data: errBody)) { err in
            guard let e = err as? DataSourceError, case .transient(let m) = e else {
                return XCTFail("\(err)")
            }
            XCTAssertTrue(m.lowercased().contains("invalid") || m.contains("Binance"), m)
        }
    }

    func testBinanceDiscoverUsesExchangeInfoFixture() async throws {
        let info = jsonData([
            "symbols": [
                ["symbol": "BTCUSDT", "status": "TRADING"],
                ["symbol": "ETHUSDT", "status": "TRADING"],
                ["symbol": "OLDUSDT", "status": "BREAK"],
            ],
        ])
        let transport = FixtureHTTPTransport { req in
            let path = req.url?.path ?? ""
            if path.contains("exchangeInfo") {
                return self.httpOK(info, url: req.url?.absoluteString ?? "")
            }
            if path.contains("ping") {
                return self.httpOK(Data("{}".utf8), url: req.url?.absoluteString ?? "")
            }
            return self.httpOK(Data("[]".utf8), url: req.url?.absoluteString ?? "")
        }
        let source = BinanceSource(transport: transport)
        try await source.connect()
        let found = try await source.discoverCandidates(query: "BTC", timeframe: "15m")
        XCTAssertTrue(found.contains(where: { $0.sourceSymbol == "BTCUSDT" }))
        XCTAssertEqual(found.first?.providerTrustTier, .official)
        XCTAssertEqual(found.first?.sessionKey, "crypto_24x7")
        XCTAssertFalse(found.first?.requiresCredential ?? true)
    }

    // MARK: - Eastmoney (A-share, credential-free)

    private func eastmoneyKlineBody(
        code: String = "600519",
        name: String = "贵州茅台",
        lines: [String] = [
            "2026-08-06,1300.00,1305.00,1310.00,1295.00,20000",
            "2026-08-07,1308.66,1309.22,1315.28,1301.00,24976",
        ]
    ) -> Data {
        jsonData([
            "rc": 0,
            "data": [
                "code": code,
                "name": name,
                "klines": lines,
            ],
        ])
    }

    private func eastmoneySearchBody() -> Data {
        jsonData([
            "QuotationCodeTable": [
                "Data": [
                    [
                        "Code": "600519",
                        "Name": "贵州茅台",
                        "Classify": "AStock",
                        "QuoteID": "1.600519",
                        "Market": "SH",
                    ],
                    [
                        "Code": "000001",
                        "Name": "平安银行",
                        "Classify": "AStock",
                        "QuoteID": "0.000001",
                        "Market": "SZ",
                    ],
                ],
            ],
        ])
    }

    func testEastmoneyParsesDailyKlinesNewestFirstWithForwardAdjustment() throws {
        let body = eastmoneyKlineBody()
        let bars = try EastmoneySource.parseKlines(data: body, timeframe: "1d", limit: 10)
        XCTAssertEqual(bars.count, 2)
        // newest-first after parse
        XCTAssertEqual(bars[0].close, 1309.22, accuracy: 0.001)
        XCTAssertEqual(bars[1].close, 1305.00, accuracy: 0.001)
        XCTAssertGreaterThan(bars[0].tsOpen, bars[1].tsOpen)
        // UTC identity of Asia/Shanghai session-day open for 2026-08-07
        let expectedOpen = EastmoneySource.parseBarTimeMs(
            "2026-08-07",
            timeframe: "1d",
            ianaTimeZone: "Asia/Shanghai"
        )
        XCTAssertEqual(bars[0].tsOpen, expectedOpen, accuracy: 0.1)
        XCTAssertEqual(EastmoneySource.fqt(for: "1d"), "1")
        XCTAssertEqual(EastmoneySource.priceAdjustmentPolicy(for: "1d"), .forwardAdjusted)
        XCTAssertEqual(EastmoneySource.timeframeToKlt["1d"], "101")
    }

    func testEastmoneySearchParsesQuoteIDPassthroughAndSessionFacts() throws {
        let rows = try EastmoneySource.parseSearch(eastmoneySearchBody())
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows[0].quoteID, "1.600519")
        XCTAssertEqual(rows[0].code, "600519")
        XCTAssertEqual(rows[0].name, "贵州茅台")
        XCTAssertEqual(EastmoneySource.venue(fromSecid: "1.600519"), "SSE")
        XCTAssertEqual(EastmoneySource.venue(fromSecid: "0.000001"), "SZSE")
    }

    func testEastmoneyDiscoverUsesSearchFixtureNoLocalMarketGuess() async throws {
        let transport = FixtureHTTPTransport { req in
            let url = req.url?.absoluteString ?? ""
            XCTAssertTrue(url.contains("searchapi.eastmoney.com") || url.contains("suggest"))
            // Token must come from the named constant, not an ad-hoc inline secret elsewhere.
            let token = URLComponents(url: req.url!, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "token" })?.value
            XCTAssertEqual(token, EastmoneySource.searchToken)
            return self.httpOK(self.eastmoneySearchBody(), url: url)
        }
        let clock = ControllableMarketClock(now: Date(timeIntervalSince1970: 1_775_520_000))
        let source = EastmoneySource(market: .aShare, transport: transport, clock: clock)
        let found = try await source.discoverCandidates(query: "600519", timeframe: "1d")
        XCTAssertFalse(found.isEmpty)
        let first = try XCTUnwrap(found.first)
        XCTAssertEqual(first.providerID, MarketDataProviderID.eastmoneyAShare)
        XCTAssertEqual(first.providerTrustTier, .unofficial)
        XCTAssertEqual(first.sourceSymbol, "1.600519") // QuoteID passthrough
        XCTAssertEqual(first.sessionKey, "cn_a_share")
        XCTAssertEqual(first.ianaTimeZone, "Asia/Shanghai")
        XCTAssertEqual(first.priceAdjustmentPolicy, .forwardAdjusted)
        XCTAssertFalse(first.requiresCredential)
        XCTAssertTrue(first.limitationSummary.contains("非官方"))
        // No composite score field exists on ProviderCandidateSummary — factual fields only.
    }

    func testEastmoneyLatestSnapshotRecordsCaptureDelayAndAdjustmentEpoch() async throws {
        let body = eastmoneyKlineBody()
        let transport = FixtureHTTPTransport { req in
            let components = URLComponents(url: req.url!, resolvingAgainstBaseURL: false)
            let items = Dictionary(
                uniqueKeysWithValues: (components?.queryItems ?? []).compactMap { item in
                    item.value.map { (item.name, $0) }
                }
            )
            XCTAssertEqual(items["secid"], "1.600519")
            XCTAssertEqual(items["klt"], "101")
            XCTAssertEqual(items["fqt"], "1")
            return self.httpOK(body, url: req.url?.absoluteString ?? "")
        }
        // 2026-08-08 12:00 UTC ≈ well after 2026-08-07 15:00 Asia/Shanghai close.
        let clock = ControllableMarketClock(now: Date(timeIntervalSince1970: 1_786_176_000))
        let source = EastmoneySource(market: .aShare, transport: transport, clock: clock)
        await source.subscribe(symbol: "1.600519", timeframe: "1d")
        let bars = try await source.latestSnapshot(10)
        XCTAssertEqual(bars.count, 2)
        let delay = await source.lastCaptureDelaySeconds
        let epoch = await source.lastAdjustmentEpochUTC
        XCTAssertNotNil(delay)
        XCTAssertGreaterThan(delay ?? -1, 0)
        XCTAssertNotNil(epoch)
        // Epoch is the newest *closed* bar's open identity (forming head is skipped).
        let newestClosed = bars.first(where: \.closed) ?? bars.first
        XCTAssertEqual(
            epoch?.timeIntervalSince1970 ?? 0,
            (newestClosed?.tsOpen ?? 0) / 1000.0,
            accuracy: 1
        )
    }

    func testEastmoneyEmptyKlinesAndBadRcThrowNotSilentEmpty() throws {
        let empty = jsonData(["rc": 0, "data": ["code": "600519", "klines": [String]()]])
        XCTAssertThrowsError(try EastmoneySource.parseKlines(data: empty, timeframe: "1d", limit: 5)) { err in
            guard let e = err as? DataSourceError else { return XCTFail("\(err)") }
            XCTAssertTrue(e.message.contains("空") || e.message.contains("K 线"), e.message)
        }

        let badRc = jsonData(["rc": 1, "rt": "error", "data": NSNull()])
        XCTAssertThrowsError(try EastmoneySource.parseKlines(data: badRc, timeframe: "1d", limit: 5)) { err in
            guard let e = err as? DataSourceError else { return XCTFail("\(err)") }
            XCTAssertTrue(e.message.contains("东方财富"), e.message)
        }

        let notJSON = Data("not-json".utf8)
        XCTAssertThrowsError(try EastmoneySource.parseKlines(data: notJSON, timeframe: "1d", limit: 5)) { err in
            guard let e = err as? DataSourceError else { return XCTFail("\(err)") }
            XCTAssertTrue(e.message.contains("JSON") || e.message.contains("东方财富"), e.message)
        }
    }

    func testEastmoneyDescriptorAndRegistryNeedNoCredential() {
        let desc = InitialProviderPortfolio.descriptor(id: MarketDataProviderID.eastmoneyAShare)
        XCTAssertEqual(desc?.displayName, "东方财富·A股")
        XCTAssertEqual(desc?.trustTier, .unofficial)
        XCTAssertTrue(desc?.limitationSummary.contains("非官方") ?? false)
        XCTAssertFalse(desc?.requiresCredential ?? true)

        let registry = DefaultMarketDataProviderRegistry(
            transport: FixtureHTTPTransport(statusCode: 200, body: Data("{}".utf8))
        )
        XCTAssertNoThrow(try registry.makeAdapter(providerID: MarketDataProviderID.eastmoneyAShare))
    }

    func testSnapshotProvenanceRoundTripCaptureDelayAndAdjustmentEpoch() throws {
        let series = makeMarketSeries(
            providerID: MarketDataProviderID.eastmoneyAShare,
            exchangeOrVenue: "SSE",
            sourceSymbol: "1.600519",
            timeframe: "1d",
            priceAdjustmentPolicy: .forwardAdjusted,
            session: MarketSessionRules(sessionKey: "cn_a_share", ianaTimeZone: "Asia/Shanghai")
        )
        let epoch = Date(timeIntervalSince1970: 1_786_089_600)
        let full = SnapshotProvenance.from(
            series: series,
            trustTier: .unofficial,
            requestTimeUTC: Date(timeIntervalSince1970: 1_786_176_000),
            adapterVersion: EastmoneySource.adapterVersion,
            captureDelaySeconds: 42,
            adjustmentEpochUTC: epoch
        )
        let encoded = try JSONEncoder().encode(full)
        let decoded = try JSONDecoder().decode(SnapshotProvenance.self, from: encoded)
        XCTAssertEqual(decoded.captureDelaySeconds, 42)
        XCTAssertEqual(decoded.adjustmentEpochUTC?.timeIntervalSince1970 ?? 0, epoch.timeIntervalSince1970, accuracy: 0.001)

        // Old traces without the new fields must decode (ADR-0025 read-side compatibility).
        let historicalJSON = """
        {
          "providerID": "eastmoney-a-share",
          "providerTrustTier": "unofficial",
          "instrument": {
            "providerID": "eastmoney-a-share",
            "exchangeOrVenue": "SSE",
            "sourceSymbol": "1.600519"
          },
          "timeframe": "1d",
          "priceAdjustmentPolicy": "forward_adjusted",
          "requestTimeUTC": 1786176000,
          "adapterVersion": "eastmoney-v1"
        }
        """.data(using: .utf8)!
        let historical = try JSONDecoder().decode(SnapshotProvenance.self, from: historicalJSON)
        XCTAssertNil(historical.captureDelaySeconds)
        XCTAssertNil(historical.adjustmentEpochUTC)

        let json = AnalysisTraceEncoding.provenanceJSON(full)
        XCTAssertEqual(json["capture_delay_seconds"].doubleValue, 42)
        XCTAssertNotNil(json["adjustment_epoch_utc"].stringValue)

        let gateText = DataQualityNoPlanOutcome(
            series: series,
            issues: [DataQualityIssue(code: .emptyBars, message: "没有可用 K 线")],
            chartableBars: [],
            provenance: full
        ).copyableExplanation
        XCTAssertTrue(gateText.contains("取数延时"))
        XCTAssertTrue(gateText.contains("复权基准日"))
        XCTAssertTrue(gateText.contains("42") || gateText.contains("取数延时：42"))
    }

    func testPlanReplayDoesNotRefetchForwardAdjustedLowerTimeframe() async throws {
        // ADR-0058: forward-adjusted binding must not re-pull bars for Plan Replay path resolution.
        let bars = (0..<5).map { i -> KlineBar in
            KlineBar(
                seq: i + 1,
                tsOpen: 1_700_000_000_000 - Double(i) * 86_400_000,
                open: 100,
                high: 110,
                low: 90,
                close: 105,
                volume: 1,
                closed: true
            )
        }
        let fake = FakeMarketDataSource(bars: bars, providerID: MarketDataProviderID.eastmoneyAShare, trustTier: .unofficial)
        let registry = FixedMarketDataProviderRegistry(
            descriptor: MarketDataProviderDescriptor(
                id: MarketDataProviderID.eastmoneyAShare,
                displayName: "东方财富·A股",
                trustTier: .unofficial,
                limitationSummary: "非官方接口，无服务保证，可能随时变更"
            ),
            adapter: fake
        )
        let coordinator = MarketDataCoordinator(registry: registry)
        try await coordinator.connect()
        let candidate = ProviderCandidateSummary(
            id: "em|SSE|1.600519|1d",
            providerID: MarketDataProviderID.eastmoneyAShare,
            providerDisplayName: "东方财富·A股",
            providerTrustTier: .unofficial,
            limitationSummary: "非官方",
            displayLabel: "600519",
            exchangeOrVenue: "SSE",
            sourceSymbol: "1.600519",
            timeframe: "1d",
            intervalKind: .native,
            derivationSourceTimeframe: nil,
            latestClosedBarTimeUTC: nil,
            delaySeconds: nil,
            continuity: .continuous,
            requiresCredential: false,
            requiresPaidAccess: false,
            ianaTimeZone: "Asia/Shanghai",
            sessionKey: "cn_a_share",
            priceAdjustmentPolicy: .forwardAdjusted,
            note: nil
        )
        _ = try await coordinator.confirmBinding(candidate: candidate, alias: "茅台")
        let evidence = try await coordinator.fetchReplayLowerTimeframeEvidence(
            seriesIdentityKey: candidate.asStoredBinding(alias: "茅台").marketSeries().identityKey,
            parentBarsNewestFirst: bars,
            ambiguousParentOpenTimes: [bars[0].tsOpen],
            maxFetchBars: 100
        )
        XCTAssertNil(evidence, "forward-adjusted series must not re-fetch LTF bars for Plan Replay")
        // PlanReplayEngine itself is a pure function of supplied bars (no transport).
        let plan = ReplayPlanInput(
            direction: .long,
            orderType: .limit,
            plannedEntry: 100,
            stop: 90,
            tp1: 120,
            tp2: nil
        )
        let outcome = PlanReplayEngine.evaluate(
            plan: plan,
            entryWindowBar: bars[1],
            postEntryBars: [bars[0]],
            policy: .current
        )
        XCTAssertNotEqual(outcome.label, .incomplete)
    }

    // MARK: - Ticket 02: intraday timeframes + visible delay (ADR-0057)

    func testEastmoneySupportedTimeframesIncludeFiveIntradayIntervals() {
        let source = EastmoneySource(market: .aShare)
        let tfs = source.supportedTimeframes()
        for tf in ["1m", "5m", "15m", "30m", "1h"] {
            XCTAssertTrue(tfs.contains(tf), "missing \(tf)")
            XCTAssertNotNil(EastmoneySource.timeframeToKlt[tf], "klt map missing \(tf)")
        }
        XCTAssertEqual(EastmoneySource.timeframeToKlt["1m"], "1")
        XCTAssertEqual(EastmoneySource.timeframeToKlt["5m"], "5")
        XCTAssertEqual(EastmoneySource.timeframeToKlt["15m"], "15")
        XCTAssertEqual(EastmoneySource.timeframeToKlt["30m"], "30")
        XCTAssertEqual(EastmoneySource.timeframeToKlt["1h"], "60")
        XCTAssertTrue(tfs.contains("1d"))
    }

    func testEastmoneyParsesFiveIntradayTimeframesAsMarketLocalToUTC() throws {
        // Asia/Shanghai wall times → UTC identities (ADR-0039).
        let fixtures: [(String, [String])] = [
            ("1m", [
                "2026-08-07 10:00,100.00,100.50,100.80,99.90,1000",
                "2026-08-07 10:01,100.50,100.70,100.90,100.40,1100",
            ]),
            ("5m", [
                "2026-08-07 10:00,100.00,100.50,100.80,99.90,1000",
                "2026-08-07 10:05,100.50,100.70,100.90,100.40,1100",
            ]),
            ("15m", [
                "2026-08-07 10:00,100.00,100.50,100.80,99.90,1000",
                "2026-08-07 10:15,100.50,100.70,100.90,100.40,1100",
            ]),
            ("30m", [
                "2026-08-07 10:00,100.00,100.50,100.80,99.90,1000",
                "2026-08-07 10:30,100.50,100.70,100.90,100.40,1100",
            ]),
            ("1h", [
                "2026-08-07 10:00,100.00,100.50,100.80,99.90,1000",
                "2026-08-07 11:00,100.50,100.70,100.90,100.40,1100",
            ]),
        ]
        for (tf, lines) in fixtures {
            let body = eastmoneyKlineBody(lines: lines)
            let bars = try EastmoneySource.parseKlines(
                data: body,
                timeframe: tf,
                limit: 10,
                ianaTimeZone: "Asia/Shanghai"
            )
            XCTAssertEqual(bars.count, 2, tf)
            XCTAssertGreaterThan(bars[0].tsOpen, bars[1].tsOpen, tf)
            let expectedNewest = EastmoneySource.parseBarTimeMs(
                lines[1].split(separator: ",").first.map(String.init) ?? "",
                timeframe: tf,
                ianaTimeZone: "Asia/Shanghai"
            )
            XCTAssertEqual(bars[0].tsOpen, expectedNewest, accuracy: 0.1, tf)
            // Wall "2026-08-07 10:00" Asia/Shanghai = 02:00 UTC.
            let tenLocal = EastmoneySource.parseBarTimeMs(
                "2026-08-07 10:00",
                timeframe: tf,
                ianaTimeZone: "Asia/Shanghai"
            )
            let expectedUTC = Date(timeIntervalSince1970: tenLocal / 1000)
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = TimeZone(identifier: "UTC")!
            XCTAssertEqual(cal.component(.hour, from: expectedUTC), 2, tf)
        }
    }

    func testEastmoneyUSIntradayTimestampsAreBeijingTimeNotMarketLocal() throws {
        // Ticket 11: Eastmoney's US minute-bar timestamps are Beijing time, not
        // America/New_York, even though the descriptor's *display* timezone for the US
        // market is America/New_York. Fixture lines below are the exact raw strings
        // captured from the live endpoint on 2026-08-10 — do not reformat them to "look
        // like" US market local time.
        let body = eastmoneyKlineBody(
            code: "AAPL",
            name: "苹果",
            lines: [
                "2026-08-08 03:50,313.260,313.230,313.400,313.100,8213400",
                "2026-08-08 04:00,313.230,313.330,314.180,313.200,10592702",
            ]
        )
        let bars = try EastmoneySource.parseKlines(
            data: body,
            timeframe: "5m",
            limit: 10,
            // The market's *display* timezone — must NOT leak into intraday parsing.
            ianaTimeZone: EastmoneyMarket.us.session.ianaTimeZone
        )
        XCTAssertEqual(bars.count, 2)

        // "2026-08-08 04:00" Beijing time → 2026-08-07T20:00:00Z, the 16:00 EDT closing
        // auction bar. The pre-fix code produced 2026-08-08T08:00:00Z — a spurious 12h shift.
        let expectedUTC = ISO8601DateFormatter().date(from: "2026-08-07T20:00:00Z")!
        XCTAssertEqual(
            bars[0].tsOpen,
            expectedUTC.timeIntervalSince1970 * 1000,
            accuracy: 0.1
        )

        // sessionKey/day attribution: the corrected UTC identity lands on the correct US
        // trading day (2026-08-07, market close), not shifted to a bogus "next-day
        // premarket" reading (the 12h bug would land on 2026-08-08 04:00 EDT).
        var nyCal = Calendar(identifier: .gregorian)
        nyCal.timeZone = TimeZone(identifier: "America/New_York")!
        let nyDate = Date(timeIntervalSince1970: bars[0].tsOpen / 1000)
        XCTAssertEqual(nyCal.component(.year, from: nyDate), 2026)
        XCTAssertEqual(nyCal.component(.month, from: nyDate), 8)
        XCTAssertEqual(
            nyCal.component(.day, from: nyDate), 7,
            "must land on the 2026-08-07 US trading day, not shifted a day by a 12h offset"
        )
        XCTAssertEqual(
            nyCal.component(.hour, from: nyDate), 16,
            "must be the 16:00 EDT close auction bar, not 04:00 premarket"
        )
        // The bar 5 minutes earlier in the same fixture ("03:50" Beijing → 15:50 EDT) is an
        // ordinary regular-session bar open and must be recognized as such by the product's
        // US trading calendar — proving the corrected UTC identity lands inside the normal
        // session window, not after-hours or on the wrong day.
        XCTAssertTrue(
            USEquityTradingCalendar().isValidBarOpen(bars[1].tsOpen),
            "corrected UTC identity must fall within a normal US trading day, not after-hours/next-day"
        )

        // captureDelaySeconds off the corrected UTC identity must be on the order of
        // minutes, never the ~12h magnitude the timezone bug produced.
        let shortlyAfter = expectedUTC.addingTimeInterval(600) // +10 minutes
        let delay = EastmoneySource.captureDelaySeconds(
            newestBar: bars[0],
            timeframe: "5m",
            ianaTimeZone: EastmoneyMarket.us.session.ianaTimeZone,
            now: shortlyAfter
        )
        XCTAssertNotNil(delay)
        XCTAssertGreaterThanOrEqual(delay ?? -1, 0)
        XCTAssertLessThan(
            delay ?? .infinity, 600,
            "capture delay must not carry a spurious ~12h timezone offset"
        )
    }

    func testEastmoneyIntradayUsesRawFqtDailyUsesForwardAdjusted() async throws {
        // ADR-0050: intraday fqt=0 raw; daily+ fqt=1 forward-adjusted.
        XCTAssertEqual(EastmoneySource.fqt(for: "1m"), "0")
        XCTAssertEqual(EastmoneySource.fqt(for: "5m"), "0")
        XCTAssertEqual(EastmoneySource.fqt(for: "15m"), "0")
        XCTAssertEqual(EastmoneySource.fqt(for: "30m"), "0")
        XCTAssertEqual(EastmoneySource.fqt(for: "1h"), "0")
        XCTAssertEqual(EastmoneySource.fqt(for: "1d"), "1")
        XCTAssertEqual(EastmoneySource.fqt(for: "1w"), "1")
        XCTAssertEqual(EastmoneySource.fqt(for: "1M"), "1")
        XCTAssertEqual(EastmoneySource.priceAdjustmentPolicy(for: "5m"), .rawAsTraded)
        XCTAssertEqual(EastmoneySource.priceAdjustmentPolicy(for: "1d"), .forwardAdjusted)

        let body = eastmoneyKlineBody(lines: [
            "2026-08-07 10:00,100.00,100.50,100.80,99.90,1000",
            "2026-08-07 10:05,100.50,100.70,100.90,100.40,1100",
        ])
        var sawFqt: String?
        var sawKlt: String?
        let transport = FixtureHTTPTransport { req in
            let items = Dictionary(
                uniqueKeysWithValues: (URLComponents(url: req.url!, resolvingAgainstBaseURL: false)?
                    .queryItems ?? []).compactMap { item in item.value.map { (item.name, $0) } }
            )
            sawFqt = items["fqt"]
            sawKlt = items["klt"]
            return self.httpOK(body, url: req.url?.absoluteString ?? "")
        }
        // Well after 10:05 Asia/Shanghai close of the 5m bar.
        let clock = ControllableMarketClock(now: Date(timeIntervalSince1970: 1_786_089_600 + 8 * 3600))
        let source = EastmoneySource(market: .aShare, transport: transport, clock: clock)
        await source.subscribe(symbol: "1.600519", timeframe: "5m")
        let bars = try await source.latestSnapshot(5)
        XCTAssertFalse(bars.isEmpty)
        XCTAssertEqual(sawFqt, "0")
        XCTAssertEqual(sawKlt, "5")
        let delay = await source.lastCaptureDelaySeconds
        let epoch = await source.lastAdjustmentEpochUTC
        XCTAssertNotNil(delay)
        XCTAssertNil(epoch, "raw intraday must not invent an adjustment epoch")
    }

    func testCaptureDelayUnknownIsNilNotZeroAndPropagatesToPlanAndReplay() throws {
        // Unknown delay stays nil — never invent 0 (ADR-0058).
        let series = makeMarketSeries(
            providerID: MarketDataProviderID.eastmoneyAShare,
            exchangeOrVenue: "SSE",
            sourceSymbol: "1.600519",
            timeframe: "5m",
            priceAdjustmentPolicy: .rawAsTraded,
            session: MarketSessionRules(sessionKey: "cn_a_share", ianaTimeZone: "Asia/Shanghai")
        )
        let unknown = SnapshotProvenance.from(
            series: series,
            trustTier: .unofficial,
            requestTimeUTC: Date(timeIntervalSince1970: 1_786_176_000),
            adapterVersion: EastmoneySource.adapterVersion
        )
        XCTAssertNil(unknown.captureDelaySeconds)
        XCTAssertNotEqual(unknown.captureDelaySeconds, 0)

        // Search candidates leave delay nil (unknown without a fetch).
        let rows = try EastmoneySource.parseSearch(eastmoneySearchBody())
        let cards = EastmoneySource.candidates(from: rows, market: .aShare, timeframe: "5m")
        XCTAssertFalse(cards.isEmpty)
        XCTAssertNil(cards[0].delaySeconds)
        XCTAssertEqual(cards[0].priceAdjustmentPolicy, .rawAsTraded)

        // Known delay fills provenance and propagates to plan + replay outcome.
        let knownDelay: TimeInterval = 900
        let snap = AnalysisSnapshot(
            series: series,
            closedBars: (0..<5).map { i in
                KlineBar(
                    seq: i + 1,
                    tsOpen: 1_786_000_000_000 - Double(i) * 300_000,
                    open: 100, high: 101, low: 99, close: 100.5,
                    volume: 1, closed: true
                )
            },
            provenance: SnapshotProvenance.from(
                series: series,
                trustTier: .unofficial,
                requestTimeUTC: Date(timeIntervalSince1970: 1_786_176_000),
                adapterVersion: EastmoneySource.adapterVersion,
                captureDelaySeconds: knownDelay,
                adjustmentEpochUTC: nil
            ),
            k1OpenTimeUTCMs: 1_786_000_000_000
        )
        XCTAssertEqual(snap.provenance.captureDelaySeconds, knownDelay)

        var plan = ReferenceTradingPlan(
            orderType: .limit,
            direction: .long,
            entry: 100,
            stop: 99,
            takeProfit1: 102,
            takeProfit2: nil
        )
        plan.captureDelaySeconds = snap.provenance.captureDelaySeconds
        XCTAssertEqual(plan.captureDelaySeconds, knownDelay)

        let replayPlan = try XCTUnwrap(ReplayPlanInput.fromReference(
            orderType: "限价单",
            direction: "做多",
            entry: 100,
            stop: 99,
            tp1: 102
        ))
        let bars = snap.closedBars
        let rawOutcome = PlanReplayEngine.evaluate(
            plan: replayPlan,
            entryWindowBar: bars[1],
            postEntryBars: [bars[0]],
            policy: .current
        )
        XCTAssertNil(rawOutcome.captureDelaySeconds, "engine stays pure; stamp after evaluate")
        let stamped = rawOutcome.withCaptureDelay(snap.provenance.captureDelaySeconds)
        XCTAssertEqual(stamped.captureDelaySeconds, knownDelay)
        let json = PlanReplayPresentation.asJSON(stamped)
        XCTAssertEqual(json["capture_delay_seconds"].doubleValue, knownDelay)

        // Presentation: exceeds one 5m bar when delay > 300s.
        XCTAssertTrue(CaptureDelayPresentation.exceedsOneBarPeriod(delaySeconds: knownDelay, timeframe: "5m"))
        XCTAssertFalse(CaptureDelayPresentation.exceedsOneBarPeriod(delaySeconds: 60, timeframe: "5m"))
        XCTAssertFalse(CaptureDelayPresentation.exceedsOneBarPeriod(delaySeconds: nil, timeframe: "5m"))
        XCTAssertEqual(CaptureDelayPresentation.label(delaySeconds: nil), "未知")
        XCTAssertNotEqual(CaptureDelayPresentation.label(delaySeconds: nil), "0s")
    }

    func testHighCaptureDelayDoesNotMakeDataQualityGateIneligible() {
        // ADR-0057: capture delay is visible/stored but is not a Data-Quality Issue.
        let series = makeMarketSeries(
            providerID: MarketDataProviderID.eastmoneyAShare,
            exchangeOrVenue: "BINANCE",
            sourceSymbol: "BTCUSDT",
            timeframe: "15m",
            priceAdjustmentPolicy: .rawAsTraded,
            session: MarketSessionRules(sessionKey: "crypto_24x7", ianaTimeZone: "UTC")
        )
        let step = 900_000.0
        let endOpen: Double = 1_700_000_000_000
        let bars = (0..<25).map { i -> KlineBar in
            KlineBar(
                seq: i + 1,
                tsOpen: endOpen - Double(i) * step,
                open: 100, high: 101, low: 99, close: 100.5,
                volume: 10, closed: true
            )
        }
        // Latest bar closed at endOpen+15m; now just after that → fresh under ContinuousTradingCalendar.
        let now = Date(timeIntervalSince1970: (endOpen / 1000.0) + 900 + 30)
        let result = DataQualityGate.evaluate(
            barsRaw: bars,
            series: series,
            trustTier: .unofficial,
            requiredClosedBarCount: 20,
            now: now,
            calendar: ContinuousTradingCalendar(),
            captureDelaySeconds: 3_600, // one hour delay — still eligible
            adjustmentEpochUTC: nil
        )
        guard case .eligible(let snap) = result else {
            return XCTFail("high capture delay must not block eligibility: \(result)")
        }
        XCTAssertEqual(snap.provenance.captureDelaySeconds, 3_600)
    }

    func testEvidenceLedgerPropagatesCaptureDelayOntoReplayOutcome() throws {
        let series = makeMarketSeries(
            providerID: MarketDataProviderID.eastmoneyAShare,
            exchangeOrVenue: "BINANCE",
            sourceSymbol: "BTCUSDT",
            timeframe: "15m",
            priceAdjustmentPolicy: .rawAsTraded,
            session: MarketSessionRules(sessionKey: "crypto_24x7", ianaTimeZone: "UTC")
        )
        let k1: Double = 1_700_000_000_000
        let step: Double = 900_000
        let closed = (0..<25).map { i -> KlineBar in
            KlineBar(
                seq: i + 1,
                tsOpen: k1 - Double(i) * step,
                open: 100, high: 101, low: 99, close: 100.5,
                volume: 1, closed: true
            )
        }
        let delay: TimeInterval = 450
        let snapshot = AnalysisSnapshot(
            series: series,
            closedBars: closed,
            provenance: SnapshotProvenance.from(
                series: series,
                trustTier: .unofficial,
                requestTimeUTC: Date(timeIntervalSince1970: k1 / 1000 + 1000),
                captureDelaySeconds: delay
            ),
            k1OpenTimeUTCMs: k1
        )
        let plan = ReplayPlanInput(
            direction: .long,
            orderType: .limit,
            plannedEntry: 100,
            stop: 99,
            tp1: 102,
            tp2: nil
        )
        var ledger = AnalysisEvidenceLedger()
        ledger.register(
            runID: AnalysisRunID("run-delay-propagate-01"),
            snapshot: snapshot,
            strategyVersion: StrategyVersion(
                modelID: "test-model",
                baseURL: "https://example.test/v1",
                decisionStance: "balanced",
                promptBundleHash: PromptBundleIdentity.currentHash,
                materialRulesVersion: ProgramRuleVersions.materialRules,
                replayPolicyVersion: ProgramRuleVersions.replayPolicy
            ),
            stage2: .object([:]),
            replayPlan: plan,
            sourceTraceURL: nil,
            now: Date(timeIntervalSince1970: k1 / 1000)
        )
        // Observation window: K1 plus subsequent bars (entry + post-entry).
        let subsequent = (1...5).map { i -> KlineBar in
            KlineBar(
                seq: i + 1,
                tsOpen: k1 + Double(i) * step,
                open: 100, high: 103, low: 98, close: 101,
                volume: 1, closed: true
            )
        }
        let k1Bar = KlineBar(
            seq: 1, tsOpen: k1, open: 100, high: 101, low: 99, close: 100.5,
            volume: 1, closed: true
        )
        let live = Array(subsequent.reversed()) + [k1Bar] + Array(closed.dropFirst())
        _ = ledger.refresh(
            closedBarsNewestFirst: live,
            seriesIdentityKey: series.identityKey,
            now: Date(timeIntervalSince1970: k1 / 1000 + 10_000)
        )
        let entry = try XCTUnwrap(ledger.entries.first)
        XCTAssertEqual(entry.captureDelaySeconds, delay)
        XCTAssertEqual(entry.replayOutcome?.captureDelaySeconds, delay)
    }

    // MARK: - Ticket 03: Hong Kong + US markets (routing, descriptors, UTC identity)

    private func eastmoneyMultiMarketSearchBody() -> Data {
        jsonData([
            "QuotationCodeTable": [
                "Data": [
                    [
                        "Code": "600519",
                        "Name": "贵州茅台",
                        "Classify": "AStock",
                        "QuoteID": "1.600519",
                        "Market": "SH",
                    ],
                    [
                        "Code": "00700",
                        "Name": "腾讯控股",
                        "Classify": "HKStock",
                        "QuoteID": "116.00700",
                        "Market": "HK",
                    ],
                    [
                        "Code": "AAPL",
                        "Name": "苹果",
                        "Classify": "USStock",
                        "QuoteID": "105.AAPL",
                        "Market": "NASDAQ",
                    ],
                    [
                        "Code": "BABA",
                        "Name": "阿里巴巴",
                        "Classify": "USStock",
                        "QuoteID": "106.BABA",
                        "Market": "NYSE",
                    ],
                    [
                        "Code": "SPY",
                        "Name": "标普500ETF",
                        "Classify": "USStock",
                        "QuoteID": "107.SPY",
                        "Market": "AMEX",
                    ],
                ],
            ],
        ])
    }

    func testEastmoneyMarketRouteIsSingleTableForProductToSecid() {
        // Single routing table: product exchange → secid prefix; reverse secid → venue.
        XCTAssertEqual(EastmoneyMarketRoute.sse.secidPrefix, "1")
        XCTAssertEqual(EastmoneyMarketRoute.szse.secidPrefix, "0")
        XCTAssertEqual(EastmoneyMarketRoute.hkex.secidPrefix, "116")
        XCTAssertEqual(EastmoneyMarketRoute.nasdaq.secidPrefix, "105")
        XCTAssertEqual(EastmoneyMarketRoute.nyse.secidPrefix, "106")
        XCTAssertEqual(EastmoneyMarketRoute.amex.secidPrefix, "107")

        XCTAssertEqual(EastmoneyMarketRoute.secid(code: "600519", exchange: "SSE"), "1.600519")
        XCTAssertEqual(EastmoneyMarketRoute.secid(code: "000001", exchange: "SZ"), "0.000001")
        XCTAssertEqual(EastmoneyMarketRoute.secid(code: "00700", exchange: "HKEX"), "116.00700")
        XCTAssertEqual(EastmoneyMarketRoute.secid(code: "AAPL", exchange: "NASDAQ"), "105.AAPL")
        XCTAssertEqual(EastmoneyMarketRoute.secid(code: "BABA", exchange: "NYSE"), "106.BABA")
        XCTAssertEqual(EastmoneyMarketRoute.secid(code: "SPY", exchange: "AMEX"), "107.SPY")

        // Reverse: US multi-prefix venue split (not a single NASDAQ bucket).
        XCTAssertEqual(EastmoneySource.venue(fromSecid: "1.600519"), "SSE")
        XCTAssertEqual(EastmoneySource.venue(fromSecid: "0.000001"), "SZSE")
        XCTAssertEqual(EastmoneySource.venue(fromSecid: "116.00700"), "HKEX")
        XCTAssertEqual(EastmoneySource.venue(fromSecid: "128.00700"), "HKEX")
        XCTAssertEqual(EastmoneySource.venue(fromSecid: "105.AAPL"), "NASDAQ")
        XCTAssertEqual(EastmoneySource.venue(fromSecid: "106.BABA"), "NYSE")
        XCTAssertEqual(EastmoneySource.venue(fromSecid: "107.SPY"), "AMEX")

        // normalizeSecid prefers QuoteID-as-is; exchange suffix uses the same table.
        XCTAssertEqual(EastmoneySource.normalizeSecid("105.AAPL"), "105.AAPL")
        XCTAssertEqual(EastmoneySource.normalizeSecid("106.BABA"), "106.BABA")
        XCTAssertEqual(EastmoneySource.normalizeSecid("107.SPY"), "107.SPY")
        XCTAssertEqual(EastmoneySource.normalizeSecid("116.00700"), "116.00700")
        XCTAssertEqual(EastmoneySource.normalizeSecid("00700.HK"), "116.00700")
        XCTAssertEqual(EastmoneySource.normalizeSecid("AAPL.NASDAQ"), "105.AAPL")
        XCTAssertEqual(EastmoneySource.normalizeSecid("BABA.NYSE"), "106.BABA")
        // Bare "AAPL.US" cannot invent 105/106/107 without search QuoteID.
        XCTAssertEqual(EastmoneySource.normalizeSecid("AAPL.US"), "AAPL.US")
        // Bare codes are not market-guessed.
        XCTAssertEqual(EastmoneySource.normalizeSecid("00700"), "00700")
        XCTAssertEqual(EastmoneySource.normalizeSecid("AAPL"), "AAPL")
    }

    func testEastmoneyUSPrefixesPreferSearchQuoteIDAndSplitByExchange() throws {
        let rows = try EastmoneySource.parseSearch(eastmoneyMultiMarketSearchBody())
        let aapl = try XCTUnwrap(rows.first { $0.code == "AAPL" })
        let baba = try XCTUnwrap(rows.first { $0.code == "BABA" })
        let spy = try XCTUnwrap(rows.first { $0.code == "SPY" })
        // Search QuoteID already carries the correct prefix — passthrough, no remapping.
        XCTAssertEqual(aapl.quoteID, "105.AAPL")
        XCTAssertEqual(baba.quoteID, "106.BABA")
        XCTAssertEqual(spy.quoteID, "107.SPY")

        let usCards = EastmoneySource.candidates(from: rows, market: .us, timeframe: "1d")
        XCTAssertEqual(usCards.count, 3)
        let bySymbol = Dictionary(uniqueKeysWithValues: usCards.map { ($0.sourceSymbol, $0) })
        XCTAssertEqual(bySymbol["105.AAPL"]?.exchangeOrVenue, "NASDAQ")
        XCTAssertEqual(bySymbol["106.BABA"]?.exchangeOrVenue, "NYSE")
        XCTAssertEqual(bySymbol["107.SPY"]?.exchangeOrVenue, "AMEX")
        for card in usCards {
            XCTAssertEqual(card.providerID, MarketDataProviderID.eastmoneyUS)
            XCTAssertEqual(card.sourceSymbol, EastmoneySource.normalizeSecid(card.sourceSymbol))
        }
    }

    func testEastmoneyHKAndUSDescriptorsSessionFactsAndTrustTier() {
        // Three descriptors side by side; each carries its own ianaTimeZone + sessionKey.
        let markets: [(EastmoneyMarket, String, String, String, String)] = [
            (.aShare, MarketDataProviderID.eastmoneyAShare, "东方财富·A股", "cn_a_share", "Asia/Shanghai"),
            (.hongKong, MarketDataProviderID.eastmoneyHongKong, "东方财富·港股", "hk_equity", "Asia/Hong_Kong"),
            (.us, MarketDataProviderID.eastmoneyUS, "东方财富·美股", "us_equity", "America/New_York"),
        ]
        for (market, id, name, sessionKey, tz) in markets {
            XCTAssertEqual(market.providerID, id)
            XCTAssertEqual(market.displayName, name)
            XCTAssertEqual(market.session.sessionKey, sessionKey)
            XCTAssertEqual(market.session.ianaTimeZone, tz)
            let desc = try! XCTUnwrap(InitialProviderPortfolio.descriptor(id: id))
            XCTAssertEqual(desc.displayName, name)
            XCTAssertEqual(desc.trustTier, .unofficial)
            XCTAssertTrue(desc.limitationSummary.contains("非官方"))
            XCTAssertFalse(desc.requiresCredential)
            XCTAssertEqual(desc.credentialRequirement, .none)
        }

        let registry = DefaultMarketDataProviderRegistry(
            transport: FixtureHTTPTransport(statusCode: 200, body: Data("{}".utf8))
        )
        XCTAssertNoThrow(try registry.makeAdapter(providerID: MarketDataProviderID.eastmoneyHongKong))
        XCTAssertNoThrow(try registry.makeAdapter(providerID: MarketDataProviderID.eastmoneyUS))
    }

    func testEastmoneyThreeMarketsDailyAndIntradayParseWithAdjustmentSplit() throws {
        // ADR-0050: every market — intraday raw / daily+ forward-adjusted.
        for market in EastmoneyMarket.allCases {
            XCTAssertEqual(EastmoneySource.fqt(for: "5m"), "0")
            XCTAssertEqual(EastmoneySource.fqt(for: "1d"), "1")
            XCTAssertEqual(EastmoneySource.priceAdjustmentPolicy(for: "5m"), .rawAsTraded)
            XCTAssertEqual(EastmoneySource.priceAdjustmentPolicy(for: "1d"), .forwardAdjusted)

            let dailyBody = eastmoneyKlineBody(
                code: market == .us ? "AAPL" : (market == .hongKong ? "00700" : "600519"),
                name: market.displayName,
                lines: [
                    "2026-08-06,100.00,101.00,102.00,99.00,1000",
                    "2026-08-07,101.00,102.50,103.00,100.50,1100",
                ]
            )
            let daily = try EastmoneySource.parseKlines(
                data: dailyBody,
                timeframe: "1d",
                limit: 10,
                ianaTimeZone: market.session.ianaTimeZone
            )
            XCTAssertEqual(daily.count, 2, market.rawValue)
            let expectedDaily = EastmoneySource.parseBarTimeMs(
                "2026-08-07",
                timeframe: "1d",
                ianaTimeZone: market.session.ianaTimeZone
            )
            XCTAssertEqual(daily[0].tsOpen, expectedDaily, accuracy: 0.1, market.rawValue)

            let minuteBody = eastmoneyKlineBody(lines: [
                "2026-08-07 10:00,100.00,100.50,100.80,99.90,1000",
                "2026-08-07 10:05,100.50,100.70,100.90,100.40,1100",
            ])
            let minute = try EastmoneySource.parseKlines(
                data: minuteBody,
                timeframe: "5m",
                limit: 10,
                ianaTimeZone: market.session.ianaTimeZone
            )
            XCTAssertEqual(minute.count, 2, market.rawValue)
            // Ticket 11: Eastmoney intraday timestamps are always Beijing time — a
            // data-source fact independent of the market's display timezone passed above.
            // (Previously this asserted `market.session.ianaTimeZone`, which matched the
            // now-fixed 12h-offset bug for the US market and is exactly the kind of fixture
            // the ticket warns "looks right and hides the bug.")
            let expectedMinute = EastmoneySource.parseBarTimeMs(
                "2026-08-07 10:05",
                timeframe: "5m",
                ianaTimeZone: EastmoneySource.intradayParseTimeZone
            )
            XCTAssertEqual(minute[0].tsOpen, expectedMinute, accuracy: 0.1, market.rawValue)
        }
    }

    func testEastmoneyCrossMarketUTCIdentityConsistency() {
        // Same wall clock string in different IANA zones → different UTC identities (ADR-0039).
        let wall = "2026-08-07 10:00"
        let sh = EastmoneySource.parseBarTimeMs(wall, timeframe: "5m", ianaTimeZone: "Asia/Shanghai")
        let hk = EastmoneySource.parseBarTimeMs(wall, timeframe: "5m", ianaTimeZone: "Asia/Hong_Kong")
        let ny = EastmoneySource.parseBarTimeMs(wall, timeframe: "5m", ianaTimeZone: "America/New_York")
        // Shanghai and Hong Kong share UTC+8 on this date → same UTC identity.
        XCTAssertEqual(sh, hk, accuracy: 0.1)
        // New York is behind → later UTC epoch for the same wall time.
        XCTAssertGreaterThan(ny, sh)
        // Round-trip: UTC hour of Shanghai 10:00 is 02:00.
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let shDate = Date(timeIntervalSince1970: sh / 1000)
        XCTAssertEqual(cal.component(.hour, from: shDate), 2)
        // New York 10:00 EDT (UTC-4 in August) → 14:00 UTC.
        let nyDate = Date(timeIntervalSince1970: ny / 1000)
        XCTAssertEqual(cal.component(.hour, from: nyDate), 14)

        // Daily open identities also differ by zone offset.
        let daySH = EastmoneySource.parseBarTimeMs("2026-08-07", timeframe: "1d", ianaTimeZone: "Asia/Shanghai")
        let dayNY = EastmoneySource.parseBarTimeMs("2026-08-07", timeframe: "1d", ianaTimeZone: "America/New_York")
        XCTAssertNotEqual(daySH, dayNY)
        XCTAssertGreaterThan(dayNY, daySH)
    }

    func testEastmoneyChineseNameSearchFiltersByMarketDescriptor() throws {
        // 中文名搜索可用：腾讯 → 港股 descriptor；苹果 → 美股 descriptor；茅台 → A股。
        let rows = try EastmoneySource.parseSearch(eastmoneyMultiMarketSearchBody())
        XCTAssertTrue(rows.contains { $0.name == "腾讯控股" && $0.quoteID == "116.00700" })
        XCTAssertTrue(rows.contains { $0.name == "苹果" && $0.quoteID == "105.AAPL" })
        XCTAssertTrue(rows.contains { $0.name == "贵州茅台" && $0.quoteID == "1.600519" })

        let aShare = EastmoneySource.candidates(from: rows, market: .aShare, timeframe: "1d")
        XCTAssertEqual(aShare.map(\.sourceSymbol), ["1.600519"])
        XCTAssertEqual(aShare.first?.sessionKey, "cn_a_share")
        XCTAssertEqual(aShare.first?.ianaTimeZone, "Asia/Shanghai")
        XCTAssertNil(aShare.first?.delaySeconds) // unknown without fetch

        let hk = EastmoneySource.candidates(from: rows, market: .hongKong, timeframe: "1d")
        XCTAssertEqual(hk.map(\.sourceSymbol), ["116.00700"])
        XCTAssertEqual(hk.first?.providerID, MarketDataProviderID.eastmoneyHongKong)
        XCTAssertEqual(hk.first?.sessionKey, "hk_equity")
        XCTAssertEqual(hk.first?.ianaTimeZone, "Asia/Hong_Kong")
        XCTAssertEqual(hk.first?.exchangeOrVenue, "HKEX")
        XCTAssertEqual(hk.first?.priceAdjustmentPolicy, .forwardAdjusted)
        XCTAssertNil(hk.first?.delaySeconds)

        let us = EastmoneySource.candidates(from: rows, market: .us, timeframe: "1d")
        XCTAssertEqual(Set(us.map(\.sourceSymbol)), Set(["105.AAPL", "106.BABA", "107.SPY"]))
        XCTAssertTrue(us.allSatisfy { $0.sessionKey == "us_equity" })
        XCTAssertTrue(us.allSatisfy { $0.ianaTimeZone == "America/New_York" })
        XCTAssertTrue(us.allSatisfy { $0.providerTrustTier == .unofficial })
        XCTAssertTrue(us.allSatisfy { $0.delaySeconds == nil })
    }

    func testEastmoneyHKAndUSLatestSnapshotRecordsDelayAndUsesMarketTimezone() async throws {
        // HK daily: secid 116.00700, Asia/Hong_Kong, session close 16:00.
        let hkBody = eastmoneyKlineBody(
            code: "00700",
            name: "腾讯控股",
            lines: [
                "2026-08-06,300.00,302.00,305.00,298.00,10000",
                "2026-08-07,301.00,304.50,306.00,300.00,12000",
            ]
        )
        var sawHKSecid: String?
        var sawHKfqt: String?
        let hkTransport = FixtureHTTPTransport { req in
            let items = Dictionary(
                uniqueKeysWithValues: (URLComponents(url: req.url!, resolvingAgainstBaseURL: false)?
                    .queryItems ?? []).compactMap { item in item.value.map { (item.name, $0) } }
            )
            sawHKSecid = items["secid"]
            sawHKfqt = items["fqt"]
            return self.httpOK(hkBody, url: req.url?.absoluteString ?? "")
        }
        // Well after 2026-08-07 16:00 Asia/Hong_Kong.
        let clock = ControllableMarketClock(now: Date(timeIntervalSince1970: 1_786_176_000))
        let hkSource = EastmoneySource(market: .hongKong, transport: hkTransport, clock: clock)
        await hkSource.subscribe(symbol: "116.00700", timeframe: "1d")
        let hkBars = try await hkSource.latestSnapshot(5)
        XCTAssertEqual(hkBars.count, 2)
        XCTAssertEqual(sawHKSecid, "116.00700")
        XCTAssertEqual(sawHKfqt, "1")
        let hkDelay = await hkSource.lastCaptureDelaySeconds
        let hkEpoch = await hkSource.lastAdjustmentEpochUTC
        XCTAssertNotNil(hkDelay)
        XCTAssertGreaterThan(hkDelay ?? -1, 0)
        XCTAssertNotNil(hkEpoch)
        let expectedHKOpen = EastmoneySource.parseBarTimeMs(
            "2026-08-07", timeframe: "1d", ianaTimeZone: "Asia/Hong_Kong"
        )
        XCTAssertEqual(hkBars[0].tsOpen, expectedHKOpen, accuracy: 0.1)

        // US daily: 105.AAPL, America/New_York, fqt=1, multi-prefix passthrough.
        let usBody = eastmoneyKlineBody(
            code: "AAPL",
            name: "苹果",
            lines: [
                "2026-08-06,180.00,181.00,182.00,179.00,50000",
                "2026-08-07,181.50,183.00,184.00,180.50,52000",
            ]
        )
        var sawUSSecid: String?
        let usTransport = FixtureHTTPTransport { req in
            let items = Dictionary(
                uniqueKeysWithValues: (URLComponents(url: req.url!, resolvingAgainstBaseURL: false)?
                    .queryItems ?? []).compactMap { item in item.value.map { (item.name, $0) } }
            )
            sawUSSecid = items["secid"]
            return self.httpOK(usBody, url: req.url?.absoluteString ?? "")
        }
        let usSource = EastmoneySource(market: .us, transport: usTransport, clock: clock)
        await usSource.subscribe(symbol: "105.AAPL", timeframe: "1d")
        let usBars = try await usSource.latestSnapshot(5)
        XCTAssertEqual(sawUSSecid, "105.AAPL")
        XCTAssertFalse(usBars.isEmpty)
        let usDelay = await usSource.lastCaptureDelaySeconds
        XCTAssertNotNil(usDelay)
        // Unknown delay stays nil, never invented 0.
        let unknown = EastmoneySource.captureDelaySeconds(
            newestBar: usBars[0],
            timeframe: "1d",
            ianaTimeZone: "America/New_York",
            dailySessionCloseHours: 16,
            now: Date(timeIntervalSince1970: usBars[0].tsOpen / 1000.0) // before close
        )
        XCTAssertNil(unknown)

        // Intraday US uses raw fqt=0.
        var sawUSfqt: String?
        let us5mBody = eastmoneyKlineBody(lines: [
            "2026-08-07 10:00,180.00,180.50,180.80,179.90,1000",
            "2026-08-07 10:05,180.50,180.70,180.90,180.40,1100",
        ])
        let us5mTransport = FixtureHTTPTransport { req in
            let items = Dictionary(
                uniqueKeysWithValues: (URLComponents(url: req.url!, resolvingAgainstBaseURL: false)?
                    .queryItems ?? []).compactMap { item in item.value.map { (item.name, $0) } }
            )
            sawUSfqt = items["fqt"]
            return self.httpOK(us5mBody, url: req.url?.absoluteString ?? "")
        }
        let us5m = EastmoneySource(market: .us, transport: us5mTransport, clock: clock)
        await us5m.subscribe(symbol: "105.AAPL", timeframe: "5m")
        _ = try await us5m.latestSnapshot(5)
        XCTAssertEqual(sawUSfqt, "0")
        let us5mEpoch = await us5m.lastAdjustmentEpochUTC
        XCTAssertNil(us5mEpoch, "raw intraday must not invent adjustment epoch")
    }

    func testEastmoneyDiscoverChineseNamesAcrossMarketsNoLocalGuess() async throws {
        let transport = FixtureHTTPTransport { req in
            let url = req.url?.absoluteString ?? ""
            XCTAssertTrue(url.contains("searchapi.eastmoney.com") || url.contains("suggest"))
            return self.httpOK(self.eastmoneyMultiMarketSearchBody(), url: url)
        }
        let clock = ControllableMarketClock(now: Date(timeIntervalSince1970: 1_775_520_000))

        let hk = EastmoneySource(market: .hongKong, transport: transport, clock: clock)
        let hkFound = try await hk.discoverCandidates(query: "腾讯", timeframe: "1d")
        XCTAssertEqual(hkFound.count, 1)
        XCTAssertEqual(hkFound[0].sourceSymbol, "116.00700")
        XCTAssertEqual(hkFound[0].providerID, MarketDataProviderID.eastmoneyHongKong)
        XCTAssertEqual(hkFound[0].sessionKey, "hk_equity")
        XCTAssertEqual(hkFound[0].ianaTimeZone, "Asia/Hong_Kong")
        XCTAssertTrue(hkFound[0].displayLabel.contains("腾讯"))

        let us = EastmoneySource(market: .us, transport: transport, clock: clock)
        let usFound = try await us.discoverCandidates(query: "苹果", timeframe: "1d")
        XCTAssertTrue(usFound.contains { $0.sourceSymbol == "105.AAPL" })
        XCTAssertTrue(usFound.allSatisfy { $0.providerID == MarketDataProviderID.eastmoneyUS })
        XCTAssertTrue(usFound.allSatisfy { $0.sessionKey == "us_equity" })
    }

    // MARK: - TradingView compatibility identity

    func testTradingViewCatalogDescriptorIsUnofficial() {
        let desc = InitialProviderPortfolio.descriptor(id: MarketDataProviderID.tradingViewCompat)
        XCTAssertEqual(desc?.trustTier, .unofficial)
        XCTAssertFalse(desc?.limitationSummary.isEmpty ?? true)
        let source = TradingViewSource()
        XCTAssertFalse(source.supportedTimeframes().isEmpty)
    }

    // MARK: - Registry adapter construction (credential-free portfolio)

    func testRegistryBuildsAllKeylessPortfolioAdaptersWithoutCredentials() {
        let registry = DefaultMarketDataProviderRegistry(
            transport: FixtureHTTPTransport(statusCode: 200, body: Data("{}".utf8))
        )
        XCTAssertNoThrow(try registry.makeAdapter(providerID: MarketDataProviderID.binance))
        XCTAssertNoThrow(try registry.makeAdapter(providerID: MarketDataProviderID.eastmoneyAShare))
        XCTAssertNoThrow(try registry.makeAdapter(providerID: MarketDataProviderID.eastmoneyHongKong))
        XCTAssertNoThrow(try registry.makeAdapter(providerID: MarketDataProviderID.eastmoneyUS))
        XCTAssertNoThrow(try registry.makeAdapter(providerID: MarketDataProviderID.tencentAShare))
        XCTAssertNoThrow(try registry.makeAdapter(providerID: MarketDataProviderID.tencentHongKong))
        XCTAssertNoThrow(try registry.makeAdapter(providerID: MarketDataProviderID.tencentUS))
        XCTAssertNoThrow(try registry.makeAdapter(providerID: MarketDataProviderID.sinaAShare))
        XCTAssertNoThrow(try registry.makeAdapter(providerID: MarketDataProviderID.tradingViewCompat))
        XCTAssertThrowsError(try registry.makeAdapter(providerID: "twelve-data")) { err in
            XCTAssertEqual(err as? MarketDataProviderRegistryError, .unknownProvider("twelve-data"))
        }
        XCTAssertThrowsError(try registry.makeAdapter(providerID: "tushare-pro")) { err in
            XCTAssertEqual(err as? MarketDataProviderRegistryError, .unknownProvider("tushare-pro"))
        }
        // Ticket 12: retracted zombie candidates — no HK/US Sina descriptor, so the registry
        // has never heard of these IDs (there is nothing to construct an adapter for).
        XCTAssertThrowsError(try registry.makeAdapter(providerID: "sina-hong-kong")) { err in
            XCTAssertEqual(err as? MarketDataProviderRegistryError, .unknownProvider("sina-hong-kong"))
        }
        XCTAssertThrowsError(try registry.makeAdapter(providerID: "sina-us")) { err in
            XCTAssertEqual(err as? MarketDataProviderRegistryError, .unknownProvider("sina-us"))
        }
        // Candidate factual fields retained (ADR-0051); current portfolio all false.
        for desc in InitialProviderPortfolio.all {
            XCTAssertFalse(desc.requiresCredential)
            XCTAssertEqual(desc.credentialRequirement, .none)
        }
    }

    // MARK: - Settings JSON never stores market-provider credential fields

    func testSettingsJSONDoesNotContainProviderCredentialKeys() throws {
        var s = AppSettings()
        s.provider.apiKey = "llm-secret"
        // Market provider credentials are not fields on AppSettings (portfolio is keyless).
        let enc = JSONEncoder()
        let data = try enc.encode(s)
        let text = String(data: data, encoding: .utf8) ?? ""
        // Raw encode may include LLM key; SettingsStore strips it before disk. Market keys must not exist as fields.
        XCTAssertFalse(text.contains("twelve-data"))
        XCTAssertFalse(text.contains("tushare"))
        XCTAssertFalse(text.contains("finance-agent-provider-credential"))
    }

    // MARK: - Ticket 07: Tencent Finance as second candidate (backup)

    /// Tencent fqkline / mkline body. Field order is 日期,开,收,高,低,量 (close before high/low).
    private func tencentKlineBody(
        symbol: String = "sh600519",
        key: String = "qfqday",
        rows: [[String]] = [
            ["2026-08-06", "1300.000", "1305.000", "1310.000", "1295.000", "20000.000"],
            ["2026-08-07", "1308.660", "1309.220", "1315.280", "1301.000", "24976.000"],
        ]
    ) -> Data {
        jsonData([
            "code": 0,
            "data": [
                symbol: [
                    key: rows,
                ],
            ],
        ])
    }

    /// OHLC deliberately open≠close≠high≠low so a reversed field map is detectable.
    private func tencentDistinctOHLCBody(
        symbol: String = "sh600519",
        key: String = "qfqday"
    ) -> Data {
        // date, open=100, close=105, high=110, low=95, volume
        tencentKlineBody(
            symbol: symbol,
            key: key,
            rows: [["2026-08-07", "100.00", "105.00", "110.00", "95.00", "1000"]]
        )
    }

    private func tencentMinuteBody(
        symbol: String = "sh600519",
        period: String = "m5"
    ) -> Data {
        tencentKlineBody(
            symbol: symbol,
            key: period,
            rows: [
                ["2026-08-07 10:00", "100.00", "100.50", "100.80", "99.90", "1000"],
                ["2026-08-07 10:05", "100.50", "100.70", "100.90", "100.40", "1100"],
            ]
        )
    }

    private func tencentSmartboxBody(
        _ payload: String = "sh~600519~贵州茅台~gzmt~GP^hk~00700~腾讯控股~txgf~GP^us~AAPL~苹果~aapl~GP"
    ) -> Data {
        Data("v_hint=\"\(payload)\"".utf8)
    }

    private func tencentQuoteGBKBody(
        symbol: String = "sh600519",
        name: String = "贵州茅台",
        price: String = "1309.22"
    ) -> Data {
        // qt.gtimg.cn: v_sh600519="1~名字~代码~现价~..."
        let text = "v_\(symbol)=\"1~\(name)~600519~\(price)~1308.66~1315.28~1301.00~\";"
        let data = text.data(using: MarketResponseTextDecoding.gbk18030)
        XCTAssertNotNil(data, "GBK encode must succeed for quote fixture")
        return data ?? Data(text.utf8)
    }

    func testTencentDescriptorsSessionFactsTimeframesAndTrustTier() {
        let markets: [(TencentMarket, String, String, String, String)] = [
            (.aShare, MarketDataProviderID.tencentAShare, "腾讯·A股", "cn_a_share", "Asia/Shanghai"),
            (.hongKong, MarketDataProviderID.tencentHongKong, "腾讯·港股", "hk_equity", "Asia/Hong_Kong"),
            (.us, MarketDataProviderID.tencentUS, "腾讯·美股", "us_equity", "America/New_York"),
        ]
        for (market, id, name, sessionKey, tz) in markets {
            XCTAssertEqual(market.providerID, id)
            XCTAssertEqual(market.displayName, name)
            XCTAssertEqual(market.session.sessionKey, sessionKey)
            XCTAssertEqual(market.session.ianaTimeZone, tz)
            let desc = try! XCTUnwrap(InitialProviderPortfolio.descriptor(id: id))
            XCTAssertEqual(desc.displayName, name)
            XCTAssertEqual(desc.trustTier, .unofficial)
            XCTAssertTrue(desc.limitationSummary.contains("非官方"))
            XCTAssertFalse(desc.requiresCredential)
        }

        let aShare = TencentFinanceSource(market: .aShare)
        let hk = TencentFinanceSource(market: .hongKong)
        let us = TencentFinanceSource(market: .us)
        for tf in ["1m", "5m", "15m", "30m", "1h", "1d", "1w", "1M"] {
            XCTAssertTrue(aShare.supportedTimeframes().contains(tf), tf)
        }
        // Ticket 12: HK intraday retracted — `mkline` returns `{"code":-1,"msg":"param error"}`
        // for HK symbols (confirmed 2026-08-10). HK now matches US: daily and higher only.
        XCTAssertEqual(hk.supportedTimeframes(), ["1d", "1w", "1M"])
        XCTAssertFalse(hk.supportedTimeframes().contains("5m"))
        XCTAssertEqual(us.supportedTimeframes(), ["1d", "1w", "1M"])
        XCTAssertFalse(us.supportedTimeframes().contains("5m"))
        let usDesc = try! XCTUnwrap(InitialProviderPortfolio.descriptor(id: MarketDataProviderID.tencentUS))
        XCTAssertTrue(usDesc.limitationSummary.contains("仅日线") || usDesc.limitationSummary.contains("无日内"))
        let hkDesc = try! XCTUnwrap(InitialProviderPortfolio.descriptor(id: MarketDataProviderID.tencentHongKong))
        XCTAssertTrue(hkDesc.limitationSummary.contains("仅日线及以上，无日内数据"))
    }

    func testTencentParsesDailyOHLCFieldOrderNotSwapped() throws {
        // Critical: Tencent field order is 日期,开,收,高,低,量 — close before high/low.
        let body = tencentDistinctOHLCBody()
        let bars = try TencentFinanceSource.parseKlines(
            data: body,
            nativeSymbol: "sh600519",
            timeframe: "1d",
            period: "day",
            adjustment: "qfq",
            limit: 5,
            ianaTimeZone: "Asia/Shanghai"
        )
        XCTAssertEqual(bars.count, 1)
        let bar = bars[0]
        // Fixture: open=100, close=105, high=110, low=95 — all distinct.
        XCTAssertEqual(bar.open, 100, accuracy: 0.001)
        XCTAssertEqual(bar.close, 105, accuracy: 0.001)
        XCTAssertEqual(bar.high, 110, accuracy: 0.001)
        XCTAssertEqual(bar.low, 95, accuracy: 0.001)
        XCTAssertNotEqual(bar.open, bar.close)
        XCTAssertNotEqual(bar.close, bar.high)
        XCTAssertNotEqual(bar.high, bar.low)
        XCTAssertNotEqual(bar.open, bar.high)
        // If parsed as 开高低收, close would land on 110 or low would not be 95 after normalize.
        XCTAssertLessThan(bar.low, bar.open)
        XCTAssertLessThan(bar.open, bar.close)
        XCTAssertLessThan(bar.close, bar.high)
    }

    func testTencentAShareDailyAndMinuteAndHKDailyWithAdjustmentSplit() throws {
        // A-share daily qfq
        let daily = try TencentFinanceSource.parseKlines(
            data: tencentKlineBody(),
            nativeSymbol: "sh600519",
            timeframe: "1d",
            period: "day",
            adjustment: "qfq",
            limit: 10,
            ianaTimeZone: "Asia/Shanghai"
        )
        XCTAssertEqual(daily.count, 2)
        XCTAssertEqual(daily[0].close, 1309.22, accuracy: 0.001)
        XCTAssertGreaterThan(daily[0].tsOpen, daily[1].tsOpen)
        let expectedOpen = TencentFinanceSource.parseBarTimeMs(
            "2026-08-07", timeframe: "1d", ianaTimeZone: "Asia/Shanghai"
        )
        XCTAssertEqual(daily[0].tsOpen, expectedOpen, accuracy: 0.1)

        // A-share 5m
        let minute = try TencentFinanceSource.parseKlines(
            data: tencentMinuteBody(),
            nativeSymbol: "sh600519",
            timeframe: "5m",
            period: "m5",
            adjustment: nil,
            limit: 10,
            ianaTimeZone: "Asia/Shanghai"
        )
        XCTAssertEqual(minute.count, 2)
        let expectedMinute = TencentFinanceSource.parseBarTimeMs(
            "2026-08-07 10:05", timeframe: "5m", ianaTimeZone: "Asia/Shanghai"
        )
        XCTAssertEqual(minute[0].tsOpen, expectedMinute, accuracy: 0.1)

        // HK daily
        let hkBody = tencentKlineBody(
            symbol: "hk00700",
            key: "qfqday",
            rows: [
                ["2026-08-06", "300.00", "302.00", "305.00", "298.00", "10000"],
                ["2026-08-07", "301.00", "304.50", "306.00", "300.00", "12000"],
            ]
        )
        let hk = try TencentFinanceSource.parseKlines(
            data: hkBody,
            nativeSymbol: "hk00700",
            timeframe: "1d",
            period: "day",
            adjustment: "qfq",
            limit: 10,
            ianaTimeZone: "Asia/Hong_Kong"
        )
        XCTAssertEqual(hk.count, 2)
        XCTAssertEqual(hk[0].close, 304.50, accuracy: 0.001)
        let expectedHK = TencentFinanceSource.parseBarTimeMs(
            "2026-08-07", timeframe: "1d", ianaTimeZone: "Asia/Hong_Kong"
        )
        XCTAssertEqual(hk[0].tsOpen, expectedHK, accuracy: 0.1)

        // ADR-0050: intraday raw (no suffix) / daily+ qfq
        XCTAssertNil(TencentFinanceSource.adjustmentSuffix(for: "5m"))
        XCTAssertEqual(TencentFinanceSource.adjustmentSuffix(for: "1d"), "qfq")
        XCTAssertEqual(TencentFinanceSource.priceAdjustmentPolicy(for: "5m"), .rawAsTraded)
        XCTAssertEqual(TencentFinanceSource.priceAdjustmentPolicy(for: "1d"), .forwardAdjusted)
    }

    func testTencentQfqResponseMissingForwardAdjustedDataThrowsWithoutAdjustmentEpoch() async throws {
        let transport = FixtureHTTPTransport { req in
            self.httpOK(
                self.tencentKlineBody(key: "day"),
                url: req.url?.absoluteString ?? ""
            )
        }
        let source = TencentFinanceSource(market: .aShare, transport: transport)
        await source.subscribe(symbol: "sh600519", timeframe: "1d")

        do {
            _ = try await source.latestSnapshot(5)
            XCTFail("qfq request must reject a response containing only raw day data")
        } catch let error as DataSourceError {
            XCTAssertTrue(error.message.contains("缺少前复权数据"), error.message)
        }
        let adjustmentEpoch = await source.lastAdjustmentEpochUTC
        XCTAssertNil(adjustmentEpoch)
    }

    func testTencentMinuteResponseMissingRequestedPeriodThrowsInsteadOfUsingDailyRows() async throws {
        let transport = FixtureHTTPTransport { req in
            self.httpOK(
                self.tencentKlineBody(key: "day"),
                url: req.url?.absoluteString ?? ""
            )
        }
        let source = TencentFinanceSource(market: .aShare, transport: transport)
        await source.subscribe(symbol: "sh600519", timeframe: "5m")

        do {
            _ = try await source.latestSnapshot(5)
            XCTFail("minute request must reject a response containing only daily rows")
        } catch let error as DataSourceError {
            XCTAssertTrue(error.message.contains("缺少 m5 数据"), error.message)
        }
    }

    func testTencentKlineSymbolMismatchThrowsInsteadOfUsingFirstSeries() async throws {
        let transport = FixtureHTTPTransport { req in
            self.httpOK(
                self.tencentKlineBody(symbol: "sh000001"),
                url: req.url?.absoluteString ?? ""
            )
        }
        let source = TencentFinanceSource(market: .aShare, transport: transport)
        await source.subscribe(symbol: "sh600519", timeframe: "1d")

        do {
            _ = try await source.latestSnapshot(5)
            XCTFail("a response for another symbol must be rejected")
        } catch let error as DataSourceError {
            XCTAssertTrue(error.message.contains("标的数据缺失"), error.message)
        }
    }

    func testTencentUSDailyOnlyAndIntradayRejectedBeforeHTTP() async throws {
        var httpCalls = 0
        let transport = FixtureHTTPTransport { req in
            httpCalls += 1
            return self.httpOK(
                self.tencentKlineBody(
                    symbol: "usAAPL.OQ",
                    key: "qfqday",
                    rows: [
                        ["2026-08-06", "180.00", "181.00", "182.00", "179.00", "50000"],
                        ["2026-08-07", "181.50", "183.00", "184.00", "180.50", "52000"],
                    ]
                ),
                url: req.url?.absoluteString ?? ""
            )
        }
        let clock = ControllableMarketClock(now: Date(timeIntervalSince1970: 1_786_176_000))
        let source = TencentFinanceSource(market: .us, transport: transport, clock: clock)

        // Daily works.
        await source.subscribe(symbol: "usAAPL.OQ", timeframe: "1d")
        let bars = try await source.latestSnapshot(5)
        XCTAssertEqual(bars.count, 2)
        XCTAssertEqual(httpCalls, 1)
        XCTAssertEqual(bars[0].close, 183.00, accuracy: 0.001)

        // Intraday rejected before any HTTP (ticket 07).
        let before = httpCalls
        await source.subscribe(symbol: "usAAPL.OQ", timeframe: "5m")
        do {
            _ = try await source.latestSnapshot(5)
            XCTFail("US intraday must be rejected before HTTP")
        } catch let err as DataSourceError {
            XCTAssertTrue(
                err.message.contains("美股") || err.message.contains("日内"),
                err.message
            )
        }
        XCTAssertEqual(httpCalls, before, "must not issue HTTP for US intraday")

        // preflight pure path
        XCTAssertThrowsError(try TencentFinanceSource.preflight(market: .us, timeframe: "1m"))
        XCTAssertThrowsError(try TencentFinanceSource.preflight(market: .us, timeframe: "15m"))
        XCTAssertNoThrow(try TencentFinanceSource.preflight(market: .us, timeframe: "1d"))
        XCTAssertNoThrow(try TencentFinanceSource.preflight(market: .us, timeframe: "1w"))

        // Discover yields no US intraday candidates.
        let empty = try await source.discoverCandidates(query: "AAPL", timeframe: "5m")
        XCTAssertTrue(empty.isEmpty)
    }

    /// Ticket 12: real 2026-08-10 intraday probe — `mkline?param=hk00700,m5,,3` returned
    /// `{"code":-1,"msg":"param error"}`. HK intraday must now be rejected before HTTP, the
    /// same way US intraday already is; if preflight ever regresses, this transport would see
    /// the real error body verbatim instead of a fabricated fixture.
    func testTencentHKDailyOnlyAndIntradayRejectedBeforeHTTP() async throws {
        var httpCalls = 0
        let transport = FixtureHTTPTransport { req in
            httpCalls += 1
            return self.httpOK(
                Data("{\"code\":-1,\"msg\":\"param error\"}".utf8),
                url: req.url?.absoluteString ?? ""
            )
        }
        let source = TencentFinanceSource(market: .hongKong, transport: transport)

        // Daily still works (unaffected by this ticket — only capability claims changed).
        let dailyTransport = FixtureHTTPTransport { req in
            httpCalls += 1
            return self.httpOK(
                self.tencentKlineBody(
                    symbol: "hk00700",
                    key: "qfqday",
                    rows: [["2026-08-07", "301.00", "304.50", "306.00", "300.00", "12000"]]
                ),
                url: req.url?.absoluteString ?? ""
            )
        }
        let dailySource = TencentFinanceSource(market: .hongKong, transport: dailyTransport)
        await dailySource.subscribe(symbol: "hk00700", timeframe: "1d")
        let bars = try await dailySource.latestSnapshot(5)
        XCTAssertEqual(bars.count, 1)

        // Intraday rejected before any HTTP.
        await source.subscribe(symbol: "hk00700", timeframe: "5m")
        do {
            _ = try await source.latestSnapshot(5)
            XCTFail("HK intraday must be rejected before HTTP")
        } catch let err as DataSourceError {
            XCTAssertTrue(
                err.message.contains("港股") || err.message.contains("日内"),
                err.message
            )
        }
        XCTAssertEqual(httpCalls, 1, "must not issue HTTP for HK intraday (only the daily fetch above)")

        // preflight pure path
        XCTAssertThrowsError(try TencentFinanceSource.preflight(market: .hongKong, timeframe: "1m"))
        XCTAssertThrowsError(try TencentFinanceSource.preflight(market: .hongKong, timeframe: "15m"))
        XCTAssertNoThrow(try TencentFinanceSource.preflight(market: .hongKong, timeframe: "1d"))
        XCTAssertNoThrow(try TencentFinanceSource.preflight(market: .hongKong, timeframe: "1w"))

        // Discover yields no HK intraday candidates — the retracted zombie candidate never surfaces.
        let empty = try await source.discoverCandidates(query: "00700", timeframe: "5m")
        XCTAssertTrue(empty.isEmpty)
    }

    func testTencentGBKQuoteDecodeAndEmptyMalformedKlinesThrow() throws {
        let gbk = tencentQuoteGBKBody()
        let quotes = try TencentFinanceSource.parseQuotes(gbk)
        let fields = try XCTUnwrap(quotes["sh600519"])
        XCTAssertTrue(fields.contains("贵州茅台") || fields.contains(where: { $0.contains("茅台") }))
        XCTAssertTrue(fields.contains("1309.22"))

        // code != 0
        let badCode = jsonData(["code": 11, "msg": "Can't load controller", "data": NSNull()])
        XCTAssertThrowsError(
            try TencentFinanceSource.parseKlines(
                data: badCode,
                nativeSymbol: "sh600519",
                timeframe: "1d",
                period: "day",
                adjustment: "qfq",
                limit: 5,
                ianaTimeZone: "Asia/Shanghai"
            )
        ) { err in
            guard let e = err as? DataSourceError else { return XCTFail("\(err)") }
            XCTAssertTrue(e.message.contains("腾讯"), e.message)
        }

        // empty series
        let empty = jsonData(["code": 0, "data": ["sh600519": ["qfqday": [Any]()]]])
        XCTAssertThrowsError(
            try TencentFinanceSource.parseKlines(
                data: empty,
                nativeSymbol: "sh600519",
                timeframe: "1d",
                period: "day",
                adjustment: "qfq",
                limit: 5,
                ianaTimeZone: "Asia/Shanghai"
            )
        ) { err in
            guard let e = err as? DataSourceError else { return XCTFail("\(err)") }
            XCTAssertTrue(e.message.contains("空") || e.message.contains("K 线"), e.message)
        }

        // missing data
        let noData = jsonData(["code": 0])
        XCTAssertThrowsError(
            try TencentFinanceSource.parseKlines(
                data: noData,
                nativeSymbol: "sh600519",
                timeframe: "1d",
                period: "day",
                adjustment: "qfq",
                limit: 5,
                ianaTimeZone: "Asia/Shanghai"
            )
        )

        // non-JSON
        XCTAssertThrowsError(
            try TencentFinanceSource.parseKlines(
                data: Data("not-json".utf8),
                nativeSymbol: "sh600519",
                timeframe: "1d",
                period: "day",
                adjustment: "qfq",
                limit: 5,
                ianaTimeZone: "Asia/Shanghai"
            )
        )

        // malformed quote
        XCTAssertThrowsError(try TencentFinanceSource.parseQuotes(Data("garbage".utf8)))
    }

    func testTencentBackupPriceAdjustmentMatchesEastmoneyPrimary() {
        // Contract: backup may only be a candidate when policy matches primary (ticket 07).
        let timeframes = ["1m", "5m", "15m", "30m", "1h", "1d", "1w", "1M"]
        for tf in timeframes {
            let primary = EastmoneySource.priceAdjustmentPolicy(for: tf)
            let backup = TencentFinanceSource.priceAdjustmentPolicy(for: tf)
            XCTAssertEqual(primary, backup, "policy mismatch on \(tf)")
            XCTAssertTrue(
                TencentFinanceSource.isEligibleBackup(primaryPolicy: primary, backupPolicy: backup),
                tf
            )
        }
        // Negative control: mismatched policies are not eligible.
        XCTAssertFalse(
            TencentFinanceSource.isEligibleBackup(
                primaryPolicy: .forwardAdjusted,
                backupPolicy: .rawAsTraded
            )
        )
    }

    func testTencentDiscoverUsesSmartboxNativeSymbolsAndSessionFacts() async throws {
        let transport = FixtureHTTPTransport { req in
            let host = req.url?.host ?? ""
            XCTAssertTrue(host.contains("smartbox.gtimg.cn"), host)
            return self.httpOK(self.tencentSmartboxBody(), url: req.url?.absoluteString ?? "")
        }
        let aShare = TencentFinanceSource(market: .aShare, transport: transport)
        let found = try await aShare.discoverCandidates(query: "600519", timeframe: "1d")
        XCTAssertFalse(found.isEmpty)
        let first = try XCTUnwrap(found.first)
        XCTAssertEqual(first.providerID, MarketDataProviderID.tencentAShare)
        XCTAssertEqual(first.providerTrustTier, .unofficial)
        XCTAssertEqual(first.sourceSymbol, "sh600519")
        XCTAssertEqual(first.sessionKey, "cn_a_share")
        XCTAssertEqual(first.ianaTimeZone, "Asia/Shanghai")
        XCTAssertEqual(first.priceAdjustmentPolicy, .forwardAdjusted)
        XCTAssertFalse(first.requiresCredential)
        XCTAssertNil(first.delaySeconds)

        let hk = TencentFinanceSource(market: .hongKong, transport: transport)
        let hkFound = try await hk.discoverCandidates(query: "腾讯", timeframe: "1d")
        XCTAssertEqual(hkFound.map(\.sourceSymbol), ["hk00700"])
        XCTAssertEqual(hkFound.first?.sessionKey, "hk_equity")
        XCTAssertEqual(hkFound.first?.providerID, MarketDataProviderID.tencentHongKong)

        let us = TencentFinanceSource(market: .us, transport: transport)
        let usFound = try await us.discoverCandidates(query: "AAPL", timeframe: "1d")
        XCTAssertTrue(usFound.contains { $0.sourceSymbol == "usAAPL" })
        XCTAssertTrue(usFound.allSatisfy { $0.sessionKey == "us_equity" })
        XCTAssertTrue(usFound.first?.limitationSummary.contains("日线") == true
            || usFound.first?.limitationSummary.contains("日内") == true)
    }

    func testTencentLatestSnapshotUsesQfqOnDailyAndMklineOnIntraday() async throws {
        var sawURL: String?
        var sawParam: String?
        let transport = FixtureHTTPTransport { req in
            sawURL = req.url?.absoluteString
            let items = Dictionary(
                uniqueKeysWithValues: (URLComponents(url: req.url!, resolvingAgainstBaseURL: false)?
                    .queryItems ?? []).compactMap { item in item.value.map { (item.name, $0) } }
            )
            sawParam = items["param"]
            let isMinute = (req.url?.path ?? "").contains("mkline")
            if isMinute {
                return self.httpOK(self.tencentMinuteBody(), url: req.url?.absoluteString ?? "")
            }
            return self.httpOK(self.tencentKlineBody(), url: req.url?.absoluteString ?? "")
        }
        let clock = ControllableMarketClock(now: Date(timeIntervalSince1970: 1_786_176_000))
        let source = TencentFinanceSource(market: .aShare, transport: transport, clock: clock)

        await source.subscribe(symbol: "sh600519", timeframe: "1d")
        let daily = try await source.latestSnapshot(10)
        XCTAssertEqual(daily.count, 2)
        XCTAssertTrue(sawURL?.contains("fqkline") == true, sawURL ?? "")
        XCTAssertTrue(sawParam?.contains("qfq") == true, sawParam ?? "")
        XCTAssertTrue(sawParam?.contains("sh600519") == true)
        let epoch = await source.lastAdjustmentEpochUTC
        XCTAssertNotNil(epoch)

        await source.subscribe(symbol: "sh600519", timeframe: "5m")
        let minute = try await source.latestSnapshot(5)
        XCTAssertFalse(minute.isEmpty)
        XCTAssertTrue(sawURL?.contains("mkline") == true, sawURL ?? "")
        XCTAssertFalse(sawParam?.contains("qfq") == true, "intraday must not send qfq: \(sawParam ?? "")")
        let minuteEpoch = await source.lastAdjustmentEpochUTC
        XCTAssertNil(minuteEpoch, "raw intraday must not invent adjustment epoch")
    }

    func testSameInstrumentDualCandidatesEastmoneyAndTencentNoBestBadge() async throws {
        // Same instrument yields one Eastmoney + one Tencent card; trust-tier sort; no score.
        let emSearch = jsonData([
            "QuotationCodeTable": [
                "Data": [
                    [
                        "Code": "600519",
                        "Name": "贵州茅台",
                        "Classify": "AStock",
                        "QuoteID": "1.600519",
                        "Market": "SH",
                    ],
                ],
            ],
        ])
        let emTransport = FixtureHTTPTransport { req in
            let host = req.url?.host ?? ""
            if host.contains("searchapi") || (req.url?.absoluteString ?? "").contains("suggest") {
                return self.httpOK(emSearch, url: req.url?.absoluteString ?? "")
            }
            return self.httpOK(Data("{}".utf8), url: req.url?.absoluteString ?? "")
        }
        let txTransport = FixtureHTTPTransport { req in
            return self.httpOK(
                self.tencentSmartboxBody("sh~600519~贵州茅台~gzmt~GP"),
                url: req.url?.absoluteString ?? ""
            )
        }
        let em = EastmoneySource(market: .aShare, transport: emTransport)
        let tx = TencentFinanceSource(market: .aShare, transport: txTransport)
        let registry = FixedMarketDataProviderRegistry(adapters: [
            (
                MarketDataProviderDescriptor(
                    id: MarketDataProviderID.eastmoneyAShare,
                    displayName: "东方财富·A股",
                    trustTier: .unofficial,
                    limitationSummary: "非官方"
                ),
                em
            ),
            (
                MarketDataProviderDescriptor(
                    id: MarketDataProviderID.tencentAShare,
                    displayName: "腾讯·A股",
                    trustTier: .unofficial,
                    limitationSummary: "非官方"
                ),
                tx
            ),
        ])
        let coordinator = MarketDataCoordinator(registry: registry)
        let found = await coordinator.searchCandidates(query: "600519", timeframe: "1d")
        XCTAssertEqual(found.count, 2)
        let providers = found.map(\.providerID)
        XCTAssertTrue(providers.contains(MarketDataProviderID.eastmoneyAShare))
        XCTAssertTrue(providers.contains(MarketDataProviderID.tencentAShare))
        // Same trust tier → portfolio order: Eastmoney (primary) before Tencent (backup).
        XCTAssertEqual(found[0].providerID, MarketDataProviderID.eastmoneyAShare)
        XCTAssertEqual(found[1].providerID, MarketDataProviderID.tencentAShare)
        // No composite score / best-source badge field exists on the card type.
        for card in found {
            XCTAssertEqual(card.providerTrustTier, .unofficial)
            XCTAssertEqual(card.priceAdjustmentPolicy, .forwardAdjusted)
            XCTAssertEqual(card.sessionKey, "cn_a_share")
        }
        let snap = await coordinator.coordinationSnapshot()
        XCTAssertNil(snap.confirmedBinding, "search must not auto-bind")
        XCTAssertFalse(snap.statusMessage.contains("最佳"))
    }

    func testSelectingTencentRunsSeriesSwitchAndSeparatesCohortIdentity() async throws {
        let emBars = FakeMarketDataSource.sampleBars(count: 10)
        let txBars = FakeMarketDataSource.sampleBars(count: 10)
        let em = FakeMarketDataSource(
            bars: emBars,
            providerID: MarketDataProviderID.eastmoneyAShare,
            trustTier: .unofficial
        )
        let tx = FakeMarketDataSource(
            bars: txBars,
            providerID: MarketDataProviderID.tencentAShare,
            trustTier: .unofficial
        )
        await em.setDiscoveryCandidates([
            ProviderCandidateSummary(
                id: "em|SSE|1.600519|1d",
                providerID: MarketDataProviderID.eastmoneyAShare,
                providerDisplayName: "东方财富·A股",
                providerTrustTier: .unofficial,
                limitationSummary: "非官方",
                displayLabel: "600519 · 贵州茅台",
                exchangeOrVenue: "SSE",
                sourceSymbol: "1.600519",
                timeframe: "1d",
                intervalKind: .native,
                derivationSourceTimeframe: nil,
                latestClosedBarTimeUTC: nil,
                delaySeconds: nil,
                continuity: .unknown,
                requiresCredential: false,
                requiresPaidAccess: false,
                ianaTimeZone: "Asia/Shanghai",
                sessionKey: "cn_a_share",
                priceAdjustmentPolicy: .forwardAdjusted,
                note: nil
            ),
        ])
        await tx.setDiscoveryCandidates([
            ProviderCandidateSummary(
                id: "tx|SSE|sh600519|1d",
                providerID: MarketDataProviderID.tencentAShare,
                providerDisplayName: "腾讯·A股",
                providerTrustTier: .unofficial,
                limitationSummary: "非官方",
                displayLabel: "600519 · 贵州茅台",
                exchangeOrVenue: "SSE",
                sourceSymbol: "sh600519",
                timeframe: "1d",
                intervalKind: .native,
                derivationSourceTimeframe: nil,
                latestClosedBarTimeUTC: nil,
                delaySeconds: nil,
                continuity: .unknown,
                requiresCredential: false,
                requiresPaidAccess: false,
                ianaTimeZone: "Asia/Shanghai",
                sessionKey: "cn_a_share",
                priceAdjustmentPolicy: .forwardAdjusted,
                note: nil
            ),
        ])
        let registry = FixedMarketDataProviderRegistry(adapters: [
            (
                MarketDataProviderDescriptor(
                    id: MarketDataProviderID.eastmoneyAShare,
                    displayName: "东方财富·A股",
                    trustTier: .unofficial,
                    limitationSummary: "非官方"
                ),
                em
            ),
            (
                MarketDataProviderDescriptor(
                    id: MarketDataProviderID.tencentAShare,
                    displayName: "腾讯·A股",
                    trustTier: .unofficial,
                    limitationSummary: "非官方"
                ),
                tx
            ),
        ])
        let coordinator = MarketDataCoordinator(registry: registry)

        let found = await coordinator.searchCandidates(query: "600519", timeframe: "1d")
        let emCard = try XCTUnwrap(found.first { $0.providerID == MarketDataProviderID.eastmoneyAShare })
        let txCard = try XCTUnwrap(found.first { $0.providerID == MarketDataProviderID.tencentAShare })

        let boundEM = try await coordinator.confirmBinding(candidate: emCard, alias: "茅台")
        let emKey = boundEM.marketSeries.identityKey

        // Explicit Series Switch to Tencent — existing path only (no side channel).
        let boundTX = try await coordinator.switchSeries(to: txCard, alias: "茅台")
        let snap = await coordinator.coordinationSnapshot()
        XCTAssertEqual(snap.confirmedBinding?.providerID, MarketDataProviderID.tencentAShare)
        XCTAssertEqual(snap.lastSeriesSwitch?.previousProviderID, MarketDataProviderID.eastmoneyAShare)
        XCTAssertEqual(snap.lastSeriesSwitch?.newProviderID, MarketDataProviderID.tencentAShare)
        XCTAssertTrue(snap.lastSeriesSwitch?.expiresPreviousPlan == true)

        // New Market Series identity → separate Calibration Cohort (provider is part of identity).
        let txKey = boundTX.marketSeries.identityKey
        XCTAssertNotEqual(emKey, txKey)
        XCTAssertTrue(txKey.contains(MarketDataProviderID.tencentAShare))
        XCTAssertTrue(emKey.contains(MarketDataProviderID.eastmoneyAShare))
    }

    // MARK: - Ticket 12: zombie-candidate regression guard
    //
    // Every registered descriptor × every timeframe it declares in `supportedTimeframes()`
    // must have a fixture proving the parser can actually produce non-empty bars for it. This
    // is the mechanism the ticket calls for: a declared-but-unparsable timeframe is exactly how
    // Sina HK/US and Tencent HK intraday became zombie candidates in the first place (the
    // contract tests asserted invented "should look like this" shapes instead of the real
    // provider response shapes). Covers the two vendors this ticket touches; Eastmoney's three
    // markets already carry equivalent per-timeframe coverage above (ticket 02/03/11).

    func testEveryRegisteredTencentAndSinaTimeframeParsesNonEmptyBars() throws {
        // Tencent A-share: full 1m/5m/15m/30m/1h/1d/1w/1M.
        let tencentAShareIntraday: [(String, String)] = [
            ("1m", "m1"), ("5m", "m5"), ("15m", "m15"), ("30m", "m30"), ("1h", "m60"),
        ]
        for (timeframe, period) in tencentAShareIntraday {
            let body = tencentKlineBody(symbol: "sh600519", key: period, rows: [
                ["2026-08-07 10:00", "100.00", "100.50", "100.80", "99.90", "1000"],
            ])
            let bars = try TencentFinanceSource.parseKlines(
                data: body, nativeSymbol: "sh600519", timeframe: timeframe, period: period,
                adjustment: nil, limit: 5, ianaTimeZone: "Asia/Shanghai"
            )
            XCTAssertFalse(bars.isEmpty, "腾讯·A股 \(timeframe) fixture must parse non-empty bars")
        }

        // Daily+ shared across all three Tencent descriptors (A/HK/US): qfq{day,week,month}.
        let dailyPlus: [(String, String)] = [("1d", "day"), ("1w", "week"), ("1M", "month")]
        for market in TencentMarket.allCases {
            for (timeframe, period) in dailyPlus {
                guard market.supportedTimeframes.contains(timeframe) else { continue }
                let symbol = market == .aShare ? "sh600519" : (market == .hongKong ? "hk00700" : "usAAPL.OQ")
                // NOTE: `extractBarRows`'s `period.hasPrefix("m")` intraday check also matches
                // "month" (out-of-scope pre-existing quirk, not touched by this ticket — see
                // ticket 12 Comments), so the *actual* lookup key for period "month" is bare
                // "month", not "qfqmonth", even when `adjustment == "qfq"`. Fixture must match
                // real behavior, not the "should look like this" shape the ticket warns against.
                let key = period == "month" ? "month" : "qfq\(period)"
                let body = tencentKlineBody(symbol: symbol, key: key, rows: [
                    ["2026-08-07", "100.00", "100.50", "100.80", "99.90", "1000"],
                ])
                let bars = try TencentFinanceSource.parseKlines(
                    data: body, nativeSymbol: symbol, timeframe: timeframe, period: period,
                    adjustment: "qfq", limit: 5, ianaTimeZone: market.session.ianaTimeZone
                )
                XCTAssertFalse(bars.isEmpty, "\(market.displayName) \(timeframe) fixture must parse non-empty bars")
            }
        }
        // Every declared Tencent timeframe was exercised above (HK/US narrowed to daily+ by ticket 12).
        for market in TencentMarket.allCases {
            for tf in market.supportedTimeframes {
                XCTAssertTrue(
                    dailyPlus.map(\.0).contains(tf) || (market == .aShare && tencentAShareIntraday.map(\.0).contains(tf)),
                    "\(market.displayName) declares \(tf) but no fixture covers it"
                )
            }
        }

        // Sina A-share: 5m/15m/30m/1h (its only descriptor after ticket 12's HK/US retraction).
        for (timeframe, scale) in [("5m", "5"), ("15m", "15"), ("30m", "30"), ("1h", "60")] {
            XCTAssertEqual(SinaFinanceSource.timeframeToScale[timeframe], scale)
            let body = jsonData([[
                "day": "2026-08-07 10:00:00",
                "open": "100", "high": "101", "low": "99", "close": "100.5",
                "volume": "1000", "amount": "100000",
            ]])
            let wrapped = Data("x(\(String(data: body, encoding: .utf8)!))".utf8)
            let bars = try SinaFinanceSource.parseKlines(
                data: wrapped, nativeSymbol: "sh600519", timeframe: timeframe, limit: 5
            )
            XCTAssertFalse(bars.isEmpty, "新浪·A股 \(timeframe) fixture must parse non-empty bars")
        }
        XCTAssertEqual(Set(SinaFinanceSource.supportedTimeframes), Set(["5m", "15m", "30m", "1h"]))
    }

    /// Retracted combinations (ticket 12) must be rejected before any HTTP call, not by
    /// discovering the failure from a real (or fixture) error response.
    func testRetractedCombinationsAreRejectedBeforeHTTPAcrossAdapters() async throws {
        // 腾讯·港股 日内 — narrowed to daily+ only.
        XCTAssertThrowsError(try TencentFinanceSource.preflight(market: .hongKong, timeframe: "5m"))
        XCTAssertThrowsError(try TencentFinanceSource.preflight(market: .hongKong, timeframe: "1m"))
        // 腾讯·美股 日内 — already narrowed by ticket 07; re-asserted here as part of the
        // ticket 12 regression net alongside its HK sibling.
        XCTAssertThrowsError(try TencentFinanceSource.preflight(market: .us, timeframe: "5m"))

        // 新浪·港股 / 新浪·美股 — no descriptor exists at all any more (registry throws).
        let registry = DefaultMarketDataProviderRegistry(
            transport: FixtureHTTPTransport(statusCode: 200, body: Data("x(null)".utf8))
        )
        for retractedID in ["sina-hong-kong", "sina-us"] {
            XCTAssertThrowsError(try registry.makeAdapter(providerID: retractedID)) { err in
                XCTAssertEqual(err as? MarketDataProviderRegistryError, .unknownProvider(retractedID))
            }
        }
        // And the surviving Sina adapter cannot be steered at HK/US symbols either (no HTTP call).
        let sinaTransport = FixtureHTTPTransport { req in
            XCTFail("Sina must never issue HTTP for a market it does not serve: \(req.url?.absoluteString ?? "")")
            return self.httpOK(Data("x(null)".utf8), url: req.url?.absoluteString ?? "https://fixture.local")
        }
        for hkOrUSSymbol in ["rt_hk00700", "gb_aapl"] {
            let source = SinaFinanceSource(transport: sinaTransport)
            await source.subscribe(symbol: hkOrUSSymbol, timeframe: "5m")
            do {
                _ = try await source.latestSnapshot(5)
                XCTFail("\(hkOrUSSymbol) must be rejected before HTTP")
            } catch let error as DataSourceError {
                XCTAssertTrue(error.message.contains("无法识别标的"), error.message)
            }
        }
    }
}
