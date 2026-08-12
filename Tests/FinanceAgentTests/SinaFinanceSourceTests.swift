import XCTest
@testable import FinanceAgentCore

/// Ticket 12: Sina Finance is retracted to A-share only. Sina's kline endpoint
/// (`cn/api/jsonp_v2.php/x/CN_MarketDataService.getKLineData`) is A-share-specific — probed
/// 2026-08-10, every HK/US symbol form returned `x(null)` and no alternate HK/US minute-line
/// endpoint exists. There is no `SinaMarket` enum any more: one market, one descriptor.
final class SinaFinanceSourceTests: XCTestCase {
    private func httpOK(_ body: Data, url: String = "https://fixture.local") -> (Data, HTTPURLResponse) {
        let response = HTTPURLResponse(
            url: URL(string: url)!,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/javascript"]
        )!
        return (body, response)
    }

    private func jsonp(
        _ rows: [[String: String]],
        prefix: String = ""
    ) -> Data {
        let body = try! JSONSerialization.data(withJSONObject: rows)
        return Data("\(prefix)x(\(String(data: body, encoding: .utf8)!))".utf8)
    }

    private func row(
        _ day: String,
        open: String = "100",
        high: String = "101",
        low: String = "99",
        close: String = "100.5"
    ) -> [String: String] {
        [
            "day": day,
            "open": open,
            "high": high,
            "low": low,
            "close": close,
            "volume": "1000",
            "amount": "100000",
        ]
    }

    func testDescriptorIsIntradayRawOnlyAndRegistryBuildsIt() async throws {
        let registry = DefaultMarketDataProviderRegistry(
            transport: FixtureHTTPTransport(statusCode: 200, body: Data("x([])".utf8))
        )
        let source = SinaFinanceSource()
        XCTAssertEqual(source.supportedTimeframes(), ["5m", "15m", "30m", "1h"])
        XCTAssertNoThrow(try registry.makeAdapter(providerID: MarketDataProviderID.sinaAShare))
        let descriptor = try XCTUnwrap(InitialProviderPortfolio.descriptor(id: MarketDataProviderID.sinaAShare))
        XCTAssertEqual(descriptor.trustTier, .unofficial)
        XCTAssertTrue(descriptor.limitationSummary.contains("无复权"))
        XCTAssertTrue(descriptor.limitationSummary.contains("日内"))

        let native = try XCTUnwrap(source.listSymbols().first)
        let discovered = try await source.discoverCandidates(query: native, timeframe: "5m")
        let candidate = try XCTUnwrap(discovered.first)
        XCTAssertEqual(candidate.sessionKey, "cn_a_share")
        XCTAssertEqual(candidate.ianaTimeZone, "Asia/Shanghai")
        XCTAssertEqual(candidate.priceAdjustmentPolicy, .rawAsTraded)
        XCTAssertEqual(
            candidate.priceAdjustmentPolicy,
            defaultPriceAdjustmentPolicy(timeframe: "5m", assetClass: .equity)
        )
        XCTAssertEqual(defaultPriceAdjustmentPolicy(timeframe: "1d", assetClass: .equity), .forwardAdjusted)

        let dailyCandidates = try await source.discoverCandidates(query: native, timeframe: "1d")
        XCTAssertTrue(dailyCandidates.isEmpty)
    }

    // Retracted combinations (ticket 12): HK/US symbols cannot be normalized by the A-share-only
    // adapter, so both discovery and fetch must be rejected before any HTTP call — no zombie
    // candidate can ever surface for a market Sina cannot serve.
    func testHongKongAndUSSymbolsAreRejectedBeforeHTTP() async throws {
        let transport = FixtureHTTPTransport { request in
            XCTFail("Sina must never call HTTP for a market it does not support: \(request.url?.absoluteString ?? "")")
            return self.httpOK(Data("x([])".utf8), url: request.url?.absoluteString ?? "https://fixture.local")
        }
        for hkOrUSSymbol in ["rt_hk00700", "hk00700", "gb_aapl", "usAAPL", "AAPL"] {
            let discovered = try await SinaFinanceSource(transport: transport)
                .discoverCandidates(query: hkOrUSSymbol, timeframe: "5m")
            XCTAssertTrue(discovered.isEmpty, "\(hkOrUSSymbol) must not produce a Sina candidate")

            let source = SinaFinanceSource(transport: transport)
            await source.subscribe(symbol: hkOrUSSymbol, timeframe: "5m")
            do {
                _ = try await source.latestSnapshot(5)
                XCTFail("\(hkOrUSSymbol) must be rejected before HTTP, not silently fetched")
            } catch let error as DataSourceError {
                XCTAssertTrue(error.message.contains("无法识别标的"), error.message)
            }
        }
        XCTAssertEqual(transport.requestCount, 0)
    }

    func testJSONPParsesBarsNewestFirstAndUsesUTCIdentity() async throws {
        let transport = FixtureHTTPTransport { request in
            self.httpOK(
                self.jsonp([
                    self.row("2026-08-07 10:05:00", close: "100.7"),
                    self.row("2026-08-07 10:00:00", close: "100.1"),
                ], prefix: "/*<script>var marker=1;</script>*/\n"),
                url: request.url?.absoluteString ?? "https://fixture.local"
            )
        }
        let source = SinaFinanceSource(transport: transport)
        await source.subscribe(symbol: "sh600519", timeframe: "5m")
        let bars = try await source.latestSnapshot(10)
        XCTAssertEqual(bars.count, 2)
        XCTAssertEqual(bars[0].close, 100.7, accuracy: 0.001)
        XCTAssertGreaterThan(bars[0].tsOpen, bars[1].tsOpen)
        XCTAssertEqual(bars[0].tsOpen, 1_786_068_300_000, accuracy: 0.1)
    }

    func testGBKQuotesAndRefererInjectionUseSharedTransportPolicy() async throws {
        let quoteText = "hq_str_sh600519=\"贵州茅台,1300,1299,1301\";"
        let gbk = quoteText.data(using: MarketResponseTextDecoding.gbk18030)!
        let transport = FixtureHTTPTransport { request in
            return self.httpOK(gbk, url: request.url?.absoluteString ?? "https://fixture.local")
        }
        let source = SinaFinanceSource(transport: transport)
        let quotes = try await source.fetchQuotes(symbols: ["sh600519"])
        XCTAssertTrue(quotes["sh600519"]?.contains("贵州茅台") == true)
        XCTAssertEqual(
            transport.lastRequest?.value(forHTTPHeaderField: "Referer"),
            MarketHTTPRequestPolicy.sinaReferer
        )
    }

    func testLatestSnapshotRejectsDailyBeforeHTTPAndDetectsRedirectPayload() async throws {
        let transport = FixtureHTTPTransport { request in
            XCTFail("unsupported daily request must not reach HTTP: \(request.url?.absoluteString ?? "")")
            return self.httpOK(
                Data("x([])".utf8),
                url: request.url?.absoluteString ?? "https://fixture.local"
            )
        }
        let source = SinaFinanceSource(transport: transport)
        await source.subscribe(symbol: "sh600519", timeframe: "1d")
        do {
            _ = try await source.latestSnapshot(5)
            XCTFail("daily must be rejected before HTTP")
        } catch let error as DataSourceError {
            XCTAssertTrue(error.message.contains("无复权") || error.message.contains("日内"))
        }
        XCTAssertEqual(transport.requestCount, 0)
        transport.setHandler { request in
            self.httpOK(
                Data("/*<script>location.href='//sina.com';</script>*/x([])".utf8),
                url: request.url?.absoluteString ?? "https://fixture.local"
            )
        }
        await source.subscribe(symbol: "sh600519", timeframe: "5m")
        do {
            _ = try await source.latestSnapshot(5)
            XCTFail("redirect script must be surfaced as a provider error")
        } catch let error as DataSourceError {
            XCTAssertTrue(error.isRateLimited)
        }
    }

    func testMissingRefererRedirectIsVisibleThroughHTTPTransport() async throws {
        let transport = FixtureHTTPTransport { request in
            XCTAssertEqual(
                request.value(forHTTPHeaderField: "Referer"),
                MarketHTTPRequestPolicy.sinaReferer
            )
            return self.httpOK(
                Data("/*<script>location.href='//sina.com';</script>*/".utf8),
                url: request.url?.absoluteString ?? "https://fixture.local"
            )
        }
        let source = SinaFinanceSource(transport: transport)
        await source.subscribe(symbol: "sh600519", timeframe: "5m")
        do {
            _ = try await source.latestSnapshot(5)
            XCTFail("redirect response must not become an empty or successful snapshot")
        } catch let error as DataSourceError {
            XCTAssertTrue(error.isRateLimited)
            XCTAssertTrue(error.message.contains("跳转") || error.message.contains("限流"))
        }
        XCTAssertEqual(transport.requestCount, 1)
    }

    func testEmptyAndMalformedJSONPResponsesFailWithoutEmptySnapshots() async throws {
        let bodies = [
            Data(),
            Data("x({\"unexpected\":true})".utf8),
        ]
        for body in bodies {
            let transport = FixtureHTTPTransport { request in
                self.httpOK(body, url: request.url?.absoluteString ?? "https://fixture.local")
            }
            let source = SinaFinanceSource(transport: transport)
            await source.subscribe(symbol: "sh600519", timeframe: "5m")
            do {
                _ = try await source.latestSnapshot(5)
                XCTFail("invalid response must not produce bars")
            } catch let error as DataSourceError {
                XCTAssertFalse(error.message.isEmpty)
            }
            XCTAssertEqual(transport.requestCount, 1)
        }
    }

    func testCandidateFromExplicitCrossProviderSymbolCarriesSinaFacts() async throws {
        let source = SinaFinanceSource()
        let candidates = try await source.discoverCandidates(query: "0.000001", timeframe: "15m")
        let candidate = try XCTUnwrap(candidates.first)
        XCTAssertEqual(candidate.providerID, MarketDataProviderID.sinaAShare)
        XCTAssertEqual(candidate.sourceSymbol, "sz000001")
        XCTAssertEqual(candidate.sessionKey, "cn_a_share")
        XCTAssertEqual(candidate.ianaTimeZone, "Asia/Shanghai")
        XCTAssertEqual(candidate.priceAdjustmentPolicy, .rawAsTraded)
        let dailyCandidates = try await source.discoverCandidates(query: "0.000001", timeframe: "1d")
        XCTAssertTrue(dailyCandidates.isEmpty)
    }
}
