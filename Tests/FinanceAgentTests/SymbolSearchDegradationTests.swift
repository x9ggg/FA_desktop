import XCTest
@testable import FinanceAgentCore

/// Ticket 06 / ADR-0056: Provider Search Degradation is independent of market-data failover.
final class SymbolSearchDegradationTests: XCTestCase {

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

    private func httpError(
        _ status: Int,
        body: Data = Data(),
        url: String = "https://fixture.local"
    ) -> (Data, HTTPURLResponse) {
        let response = HTTPURLResponse(
            url: URL(string: url)!,
            statusCode: status,
            httpVersion: "HTTP/1.1",
            headerFields: nil
        )!
        return (body, response)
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

    /// UTF-8 stand-in of smartbox body (parser also accepts UTF-8 after GBK preference).
    private func tencentSmartboxUTF8Body(
        _ payload: String = "sh~600519~贵州茅台~gzmt~GP^sz~000001~平安银行~payh~GP"
    ) -> Data {
        Data("v_hint=\"\(payload)\"".utf8)
    }

    /// True GBK-encoded smartbox body for Chinese names.
    private func tencentSmartboxGBKBody(
        _ payload: String = "sh~600519~贵州茅台~gzmt~GP^sz~000001~平安银行~payh~GP"
    ) -> Data {
        let text = "v_hint=\"\(payload)\""
        let data = text.data(using: MarketResponseTextDecoding.gbk18030)
        XCTAssertNotNil(data, "GBK encode must succeed for fixture")
        return data ?? Data(text.utf8)
    }

    private func eastmoneyKlineBody() -> Data {
        jsonData([
            "rc": 0,
            "data": [
                "code": "600519",
                "name": "贵州茅台",
                "klines": [
                    "2026-08-06,1300.00,1305.00,1310.00,1295.00,20000",
                    "2026-08-07,1308.66,1309.22,1315.28,1301.00,24976",
                ],
            ],
        ])
    }

    // MARK: - Eastmoney parse

    func testEastmoneySuggestParseQuoteIDPassthrough() throws {
        let hits = try EastmoneySuggestSymbolSearch.parse(eastmoneySearchBody())
        XCTAssertEqual(hits.count, 2)
        XCTAssertEqual(hits[0].quoteID, "1.600519")
        XCTAssertEqual(hits[0].code, "600519")
        XCTAssertEqual(hits[0].name, "贵州茅台")
        XCTAssertEqual(hits[0].classify, "AStock")
        XCTAssertEqual(hits[1].quoteID, "0.000001")
    }

    func testEastmoneySuggestMissingTableIsFailureNotEmpty() {
        let body = jsonData(["status": "error", "message": "token invalid"])
        XCTAssertThrowsError(try EastmoneySuggestSymbolSearch.parse(body)) { err in
            guard let e = err as? DataSourceError else { return XCTFail("\(err)") }
            XCTAssertTrue(
                e.message.contains("QuotationCodeTable") || e.message.contains("token"),
                e.message
            )
        }
    }

    // MARK: - Tencent GBK + prefix map

    func testTencentSmartboxParsesGBKAndPrefixMapIsSingleTable() throws {
        let data = tencentSmartboxGBKBody()
        let hits = try TencentSmartboxSymbolSearch.parse(data)
        XCTAssertEqual(hits.count, 2)
        XCTAssertEqual(hits[0].quoteID, "1.600519")
        XCTAssertEqual(hits[0].code, "600519")
        XCTAssertEqual(hits[0].name, "贵州茅台")
        XCTAssertEqual(hits[0].classify, "AStock")
        XCTAssertEqual(hits[0].marketHint, "SSE")
        XCTAssertEqual(hits[1].quoteID, "0.000001")
        XCTAssertEqual(hits[1].marketHint, "SZSE")

        // Tencent prefixes resolve through EastmoneyMarketRoute (single secid routing table).
        XCTAssertEqual(TencentSmartboxMarketPrefix.resolve("sh")?.secidPrefix, EastmoneyMarketRoute.sse.secidPrefix)
        XCTAssertEqual(TencentSmartboxMarketPrefix.resolve("sz")?.secidPrefix, EastmoneyMarketRoute.szse.secidPrefix)
        XCTAssertEqual(TencentSmartboxMarketPrefix.resolve("hk")?.secidPrefix, EastmoneyMarketRoute.hkex.secidPrefix)
        XCTAssertEqual(TencentSmartboxMarketPrefix.resolve("us")?.secidPrefix, EastmoneyMarketRoute.nasdaq.secidPrefix)
        XCTAssertEqual(TencentSmartboxMarketPrefix.quoteID(prefix: "hk", code: "00700"), "116.00700")
        XCTAssertEqual(Set(TencentSmartboxMarketPrefix.mapping.keys), Set(["sh", "sz", "hk", "us"]))
    }

    func testTencentUSCandidatesUseMarketVenueWithoutExchangeInference() throws {
        let rows = [
            MarketSymbolSearchHit(
                code: "AAPL",
                name: "Apple",
                classify: "USStock",
                quoteID: "105.AAPL",
                marketHint: "NASDAQ"
            ),
            MarketSymbolSearchHit(
                code: "BABA",
                name: "Alibaba",
                classify: "USStock",
                quoteID: "106.BABA",
                marketHint: "NYSE"
            ),
            MarketSymbolSearchHit(
                code: "SPY",
                name: "SPDR S&P 500 ETF",
                classify: "USStock",
                quoteID: "107.SPY",
                marketHint: "AMEX"
            )
        ]

        let cards = TencentFinanceSource.candidates(from: rows, market: .us, timeframe: "1d")
        XCTAssertEqual(cards.count, 3)
        XCTAssertEqual(cards.map { $0.exchangeOrVenue }, ["US", "US", "US"])
        XCTAssertTrue(cards.allSatisfy { !$0.id.contains("NASDAQ") })

        XCTAssertEqual(
            Set(cards.map { $0.id }),
            Set([
                "\(MarketDataProviderID.tencentUS)|US|usAAPL|1d",
                "\(MarketDataProviderID.tencentUS)|US|usBABA|1d",
                "\(MarketDataProviderID.tencentUS)|US|usSPY|1d"
            ])
        )
        let card = try XCTUnwrap(cards.first)
        XCTAssertEqual(
            MarketSegmentKey.infer(sessionKey: card.sessionKey, providerID: card.providerID),
            .us
        )
    }

    func testTencentSmartboxMalformedMissingHintThrows() {
        let body = Data("not a smartbox payload".utf8)
        XCTAssertThrowsError(try TencentSmartboxSymbolSearch.parse(body)) { err in
            guard let e = err as? DataSourceError else { return XCTFail("\(err)") }
            XCTAssertTrue(e.message.contains("v_hint") || e.message.contains("畸形"), e.message)
        }
    }

    // MARK: - Degradation chain

    func testDegradesToTencentWhenEastmoneySearchFails() async throws {
        let transport = FixtureHTTPTransport { req in
            let host = req.url?.host ?? ""
            if host.contains("searchapi.eastmoney.com") {
                return self.httpError(500, body: Data("token dead".utf8), url: req.url?.absoluteString ?? "")
            }
            if host.contains("smartbox.gtimg.cn") {
                return self.httpOK(self.tencentSmartboxGBKBody(), url: req.url?.absoluteString ?? "")
            }
            return self.httpError(404, url: req.url?.absoluteString ?? "")
        }
        let search = MarketSymbolSearchFactory.eastmoneyWithTencentDegrade(transport: transport)
        let hits = try await search.searchSymbols(query: "600519", count: 20)
        XCTAssertFalse(hits.isEmpty)
        XCTAssertEqual(hits.first?.quoteID, "1.600519")
        // Both hosts were contacted: primary fail → secondary.
        let hosts = transport.requests.compactMap { $0.url?.host }
        XCTAssertTrue(hosts.contains(where: { $0.contains("searchapi.eastmoney.com") }))
        XCTAssertTrue(hosts.contains(where: { $0.contains("smartbox.gtimg.cn") }))
    }

    func testBothSearchSourcesFailSurfacesErrorNotSilentEmpty() async {
        let transport = FixtureHTTPTransport { req in
            let host = req.url?.host ?? ""
            if host.contains("searchapi.eastmoney.com") {
                return self.httpError(503, body: Data("down".utf8), url: req.url?.absoluteString ?? "")
            }
            if host.contains("smartbox.gtimg.cn") {
                return self.httpError(502, body: Data("down".utf8), url: req.url?.absoluteString ?? "")
            }
            return self.httpError(404, url: req.url?.absoluteString ?? "")
        }
        let search = MarketSymbolSearchFactory.eastmoneyWithTencentDegrade(transport: transport)
        do {
            let hits = try await search.searchSymbols(query: "600519", count: 10)
            XCTFail("expected throw, got \(hits.count) hits")
        } catch let err as DataSourceError {
            XCTAssertTrue(err.message.contains("符号搜索失败"), err.message)
            XCTAssertTrue(err.message.contains("东方财富") || err.message.contains("smartbox"), err.message)
        } catch {
            XCTFail("unexpected \(error)")
        }
    }

    func testSuccessfulEmptyPrimaryDoesNotDegrade() async throws {
        // Present QuotationCodeTable with empty Data = legitimate no matches → do not call smartbox.
        let emptySuggest = jsonData(["QuotationCodeTable": ["Data": [Any]()]])
        let transport = FixtureHTTPTransport { req in
            let host = req.url?.host ?? ""
            if host.contains("searchapi.eastmoney.com") {
                return self.httpOK(emptySuggest, url: req.url?.absoluteString ?? "")
            }
            if host.contains("smartbox.gtimg.cn") {
                XCTFail("successful empty primary must not degrade to smartbox")
                return self.httpOK(self.tencentSmartboxUTF8Body(), url: req.url?.absoluteString ?? "")
            }
            return self.httpError(404, url: req.url?.absoluteString ?? "")
        }
        let search = MarketSymbolSearchFactory.eastmoneyWithTencentDegrade(transport: transport)
        let hits = try await search.searchSymbols(query: "zzzz-no-such", count: 10)
        XCTAssertTrue(hits.isEmpty)
        let hosts = transport.requests.compactMap { $0.url?.host }
        XCTAssertFalse(hosts.contains(where: { $0.contains("smartbox.gtimg.cn") }))
    }

    // MARK: - Chinese name and code inputs

    func testChineseNameAndCodeInputsThroughBothParsers() throws {
        // Code path — Eastmoney
        let byCode = try EastmoneySuggestSymbolSearch.parse(eastmoneySearchBody())
        XCTAssertTrue(byCode.contains(where: { $0.code == "600519" }))

        // Chinese name path — Tencent smartbox GBK
        let nameBody = tencentSmartboxGBKBody("sh~600519~贵州茅台~gzmt~GP")
        let byName = try TencentSmartboxSymbolSearch.parse(nameBody)
        XCTAssertEqual(byName.first?.name, "贵州茅台")
        XCTAssertEqual(byName.first?.quoteID, "1.600519")
    }

    func testDiscoverCandidatesChineseNameViaDegradedSearch() async throws {
        let transport = FixtureHTTPTransport { req in
            let host = req.url?.host ?? ""
            if host.contains("searchapi.eastmoney.com") {
                // Malformed / token-style failure
                return self.httpOK(Data("{\"error\":1}".utf8), url: req.url?.absoluteString ?? "")
            }
            if host.contains("smartbox.gtimg.cn") {
                return self.httpOK(
                    self.tencentSmartboxGBKBody("sh~600519~贵州茅台~gzmt~GP"),
                    url: req.url?.absoluteString ?? ""
                )
            }
            return self.httpError(404, url: req.url?.absoluteString ?? "")
        }
        let source = EastmoneySource(market: .aShare, transport: transport)
        let found = try await source.discoverCandidates(query: "茅台", timeframe: "1d")
        XCTAssertFalse(found.isEmpty)
        let first = try XCTUnwrap(found.first)
        XCTAssertEqual(first.providerID, MarketDataProviderID.eastmoneyAShare)
        XCTAssertEqual(first.sourceSymbol, "1.600519")
        XCTAssertTrue(first.displayLabel.contains("600519") || first.displayLabel.contains("茅台"))
        XCTAssertEqual(first.sessionKey, "cn_a_share")
        XCTAssertEqual(first.ianaTimeZone, "Asia/Shanghai")
        XCTAssertEqual(first.priceAdjustmentPolicy, .forwardAdjusted)
    }

    // MARK: - Isomorphic cards + binding still uses original provider

    func testDegradedSearchCandidatesIsomorphicWithEastmoneyPath() throws {
        let emHits = try EastmoneySuggestSymbolSearch.parse(eastmoneySearchBody())
        let txHits = try TencentSmartboxSymbolSearch.parse(tencentSmartboxGBKBody())
        let emCards = EastmoneySource.candidates(from: emHits, market: .aShare, timeframe: "1d")
        let txCards = EastmoneySource.candidates(from: txHits, market: .aShare, timeframe: "1d")

        let emMoutai = try XCTUnwrap(emCards.first { $0.sourceSymbol == "1.600519" })
        let txMoutai = try XCTUnwrap(txCards.first { $0.sourceSymbol == "1.600519" })
        // Same Market Data Provider identity — search source does not become the provider.
        XCTAssertEqual(emMoutai.providerID, txMoutai.providerID)
        XCTAssertEqual(emMoutai.providerTrustTier, txMoutai.providerTrustTier)
        XCTAssertEqual(emMoutai.sessionKey, txMoutai.sessionKey)
        XCTAssertEqual(emMoutai.ianaTimeZone, txMoutai.ianaTimeZone)
        XCTAssertEqual(emMoutai.priceAdjustmentPolicy, txMoutai.priceAdjustmentPolicy)
        XCTAssertEqual(emMoutai.exchangeOrVenue, txMoutai.exchangeOrVenue)
        XCTAssertEqual(emMoutai.sourceSymbol, txMoutai.sourceSymbol)
        XCTAssertFalse(emMoutai.requiresCredential)
        XCTAssertFalse(txMoutai.requiresCredential)
    }

    func testAfterDegradedSearchBindingKlinesStillHitEastmoneyOnly() async throws {
        let transport = FixtureHTTPTransport { req in
            let host = req.url?.host ?? ""
            let url = req.url?.absoluteString ?? ""
            if host.contains("searchapi.eastmoney.com") {
                return self.httpError(500, body: Data("fail".utf8), url: url)
            }
            if host.contains("smartbox.gtimg.cn") {
                return self.httpOK(self.tencentSmartboxGBKBody(), url: url)
            }
            if host.contains("push2his.eastmoney.com") || url.contains("kline") {
                return self.httpOK(self.eastmoneyKlineBody(), url: url)
            }
            // Must never silently hit a Tencent kline host after binding.
            if host.contains("ifzq.gtimg.cn") || host.contains("web.ifzq.gtimg.cn") {
                XCTFail("market data must not use Tencent kline after Eastmoney binding: \(url)")
            }
            return self.httpError(404, url: url)
        }
        let clock = ControllableMarketClock(now: Date(timeIntervalSince1970: 1_786_176_000))
        let source = EastmoneySource(market: .aShare, transport: transport, clock: clock)

        let found = try await source.discoverCandidates(query: "600519", timeframe: "1d")
        let candidate = try XCTUnwrap(found.first { $0.sourceSymbol == "1.600519" })
        XCTAssertEqual(candidate.providerID, MarketDataProviderID.eastmoneyAShare)

        // Series Binding confirmation path: subscribe + kline only on Eastmoney.
        await source.subscribe(symbol: candidate.sourceSymbol, timeframe: "1d")
        let bars = try await source.latestSnapshot(10)
        XCTAssertFalse(bars.isEmpty)
        let klineHosts = transport.requests.compactMap { $0.url?.host }
            .filter { $0.contains("push2his") || $0.contains("eastmoney.com") }
        XCTAssertFalse(klineHosts.isEmpty)
        XCTAssertTrue(klineHosts.allSatisfy { $0.contains("eastmoney.com") }, "\(klineHosts)")
        XCTAssertFalse(transport.requests.contains(where: {
            ($0.url?.host ?? "").contains("ifzq.gtimg.cn")
        }))
    }

    func testCoordinatorSurfacesDualSearchFailureWhenNoCandidates() async {
        // Registry with only Eastmoney — dual search failure must not look like "未找到".
        let transport = FixtureHTTPTransport { req in
            let host = req.url?.host ?? ""
            if host.contains("searchapi.eastmoney.com") || host.contains("smartbox.gtimg.cn") {
                return self.httpError(500, body: Data("down".utf8), url: req.url?.absoluteString ?? "")
            }
            return self.httpError(404, url: req.url?.absoluteString ?? "")
        }
        // Restrict catalog to Eastmoney only so dual search failure is not masked by other providers.
        let source = EastmoneySource(market: .aShare, transport: transport)
        let fixed = FixedMarketDataProviderRegistry(
            descriptor: MarketDataProviderDescriptor(
                id: MarketDataProviderID.eastmoneyAShare,
                displayName: "东方财富·A股",
                trustTier: .unofficial,
                limitationSummary: "非官方"
            ),
            adapter: source
        )
        let coordinator = MarketDataCoordinator(registry: fixed)
        let found = await coordinator.searchCandidates(query: "600519", timeframe: "1d")
        XCTAssertTrue(found.isEmpty)
        let snap = await coordinator.coordinationSnapshot()
        let status = snap.statusMessage
        let err = snap.lastError ?? ""
        XCTAssertTrue(
            status.contains("符号搜索失败") || err.contains("符号搜索失败"),
            "status=\(status) err=\(err)"
        )
        XCTAssertFalse(status == "未找到候选行情序列")
    }
}
