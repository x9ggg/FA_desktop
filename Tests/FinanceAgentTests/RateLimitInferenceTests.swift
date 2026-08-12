import XCTest
@testable import FinanceAgentCore

/// ADR-0055: infer Provider Rate-Limit Pause from transport signals + local fixed backoff.
final class RateLimitInferenceTests: XCTestCase {

    // MARK: - Named constants

    func testBackoffLadderAndEmptyThresholdAreNamedConstants() {
        XCTAssertEqual(ProviderRateLimitPolicy.consecutiveEmptyResponseThreshold, 3)
        XCTAssertEqual(ProviderRateLimitPolicy.localBackoffLadderSeconds, [60, 300, 900])
        XCTAssertEqual(ProviderRateLimitPolicy.localBackoffSeconds(forStrike: 1), 60)
        XCTAssertEqual(ProviderRateLimitPolicy.localBackoffSeconds(forStrike: 2), 300)
        XCTAssertEqual(ProviderRateLimitPolicy.localBackoffSeconds(forStrike: 3), 900)
        XCTAssertEqual(ProviderRateLimitPolicy.localBackoffSeconds(forStrike: 4), 900)
        XCTAssertEqual(ProviderRateLimitPolicy.localBackoffSeconds(forStrike: 0), 60)
    }

    // MARK: - Immediate signal classification

    func testHTTP429TriggersInferredRateLimit() throws {
        let signal = TransportRateLimitClassifier.detectImmediate(statusCode: 429, data: Data())
        XCTAssertEqual(signal, .httpStatus(429))
        XCTAssertTrue(signal!.inferredReasonZh.contains("推断限流"))
        XCTAssertTrue(signal!.inferredReasonZh.contains("429"))
    }

    func testHTTP403TriggersInferredRateLimit() throws {
        let signal = TransportRateLimitClassifier.detectImmediate(statusCode: 403, data: Data())
        XCTAssertEqual(signal, .httpStatus(403))
        XCTAssertTrue(signal!.inferredReasonZh.contains("403"))
    }

    func testPlainTextTooManyRequestsTriggersInferredRateLimit() {
        let body = Data("Too Many Requests".utf8)
        let signal = TransportRateLimitClassifier.detectImmediate(statusCode: 200, data: body)
        XCTAssertEqual(signal, .plainTextTooManyRequests)
        XCTAssertTrue(signal!.inferredReasonZh.contains("Too Many Requests"))
    }

    func testRedirectScriptTriggersInferredRateLimit() {
        let body = Data("location.href=\"https://finance.sina.com.cn/\";".utf8)
        let signal = TransportRateLimitClassifier.detectImmediate(statusCode: 200, data: body)
        XCTAssertEqual(signal, .redirectScript)
        XCTAssertTrue(signal!.inferredReasonZh.contains("跳转脚本"))
    }

    func testNormalJSONIsNotRateLimitSignal() {
        let body = Data("{\"rc\":0,\"data\":{}}".utf8)
        XCTAssertNil(TransportRateLimitClassifier.detectImmediate(statusCode: 200, data: body))
        XCTAssertFalse(TransportRateLimitClassifier.isEmptyResponseBody(body))
    }

    // MARK: - Empty response ledger (shared counter, no silent retry)

    func testConsecutiveEmptyResponsesReachThresholdThenRateLimit() throws {
        let ledger = TransportRateLimitLedger()
        let threshold = ProviderRateLimitPolicy.consecutiveEmptyResponseThreshold
        XCTAssertGreaterThanOrEqual(threshold, 2)

        for i in 1..<threshold {
            try ledger.evaluate(statusCode: 200, data: Data())
            XCTAssertEqual(ledger.consecutiveEmptyResponses, i, "empty #\(i) must accumulate on the shared counter")
        }

        XCTAssertThrowsError(try ledger.evaluate(statusCode: 200, data: Data())) { err in
            guard let e = err as? DataSourceError, case .rateLimited(let reason, let seconds) = e else {
                return XCTFail("expected rateLimited, got \(err)")
            }
            XCTAssertTrue(reason.contains("推断限流"), reason)
            XCTAssertTrue(reason.contains("空响应"), reason)
            XCTAssertEqual(seconds, ProviderRateLimitPolicy.localBackoffSeconds(forStrike: 1))
        }
        // Counter resets after classification so the next streak starts clean.
        XCTAssertEqual(ledger.consecutiveEmptyResponses, 0)
    }

    func testLedgerDoesNotReissueHTTPAndImmediateSignalClearsEmptyStreak() throws {
        let ledger = TransportRateLimitLedger()
        try ledger.evaluate(statusCode: 200, data: Data())
        XCTAssertEqual(ledger.consecutiveEmptyResponses, 1)

        XCTAssertThrowsError(try ledger.evaluate(statusCode: 429, data: Data())) { err in
            guard let e = err as? DataSourceError else { return XCTFail("\(err)") }
            XCTAssertTrue(e.isRateLimited)
            XCTAssertTrue(e.message.contains("推断限流"))
        }
        XCTAssertEqual(ledger.consecutiveEmptyResponses, 0)
    }

    func testUsableResponseResetsEmptyCounterWithoutSilentRetry() throws {
        let ledger = TransportRateLimitLedger()
        try ledger.evaluate(statusCode: 200, data: Data())
        try ledger.evaluate(statusCode: 200, data: Data())
        XCTAssertEqual(ledger.consecutiveEmptyResponses, 2)
        ledger.noteUsableResponse()
        XCTAssertEqual(ledger.consecutiveEmptyResponses, 0)
        // Next empty starts a fresh streak (shared counter; not a parallel retry budget).
        try ledger.evaluate(statusCode: 200, data: Data())
        XCTAssertEqual(ledger.consecutiveEmptyResponses, 1)
    }

    // MARK: - Eastmoney adapter uses transport classification

    func testEastmoneyThrowIfHTTPErrorMaps429And403AsInferred() throws {
        let url = URL(string: "https://fixture.local/kline")!
        let r429 = HTTPURLResponse(url: url, statusCode: 429, httpVersion: nil, headerFields: nil)!
        XCTAssertThrowsError(try EastmoneySource.throwIfHTTPError(r429, data: Data())) { err in
            guard let e = err as? DataSourceError, case .rateLimited(let reason, _) = e else {
                return XCTFail("\(err)")
            }
            XCTAssertTrue(reason.contains("推断限流"))
            XCTAssertTrue(reason.contains("429"))
        }

        let r403 = HTTPURLResponse(url: url, statusCode: 403, httpVersion: nil, headerFields: nil)!
        XCTAssertThrowsError(try EastmoneySource.throwIfHTTPError(r403, data: Data())) { err in
            guard let e = err as? DataSourceError, case .rateLimited(let reason, _) = e else {
                return XCTFail("\(err)")
            }
            XCTAssertTrue(reason.contains("403"))
        }
    }

    func testEastmoneyLatestSnapshotPausesOnInferredSignalsViaTransport() async throws {
        let cases: [(Int, Data, String)] = [
            (429, Data(), "429"),
            (403, Data(), "403"),
            (200, Data("Too Many Requests".utf8), "Too Many Requests"),
            (200, Data("location.href=\"https://example.com\";".utf8), "跳转脚本"),
        ]
        for (status, body, needle) in cases {
            let transport = FixtureHTTPTransport(statusCode: status, body: body)
            let source = EastmoneySource(market: .aShare, transport: transport)
            await source.subscribe(symbol: "1.600519", timeframe: "1d")
            do {
                _ = try await source.latestSnapshot(5)
                XCTFail("expected rate limit for \(needle)")
            } catch let error as DataSourceError {
                XCTAssertTrue(error.isRateLimited, "\(needle): \(error)")
                XCTAssertTrue(error.message.contains("推断限流"), "\(needle): \(error.message)")
                XCTAssertTrue(error.message.contains(needle) || error.message.contains("跳转"), error.message)
            }
        }
    }

    func testEastmoneyConsecutiveEmptyBodiesTriggerRateLimitOnceThresholdHit() async throws {
        let transport = FixtureHTTPTransport(statusCode: 200, body: Data())
        let source = EastmoneySource(market: .aShare, transport: transport)
        await source.subscribe(symbol: "1.600519", timeframe: "1d")

        let threshold = ProviderRateLimitPolicy.consecutiveEmptyResponseThreshold
        for i in 1..<threshold {
            do {
                _ = try await source.latestSnapshot(5)
                XCTFail("empty body #\(i) should fail (parse or under-threshold), not succeed")
            } catch let error as DataSourceError {
                XCTAssertFalse(error.isRateLimited, "under-threshold empty must not yet be rateLimited: #\(i)")
            }
        }
        do {
            _ = try await source.latestSnapshot(5)
            XCTFail("expected rate limit at threshold")
        } catch let error as DataSourceError {
            XCTAssertTrue(error.isRateLimited)
            XCTAssertTrue(error.message.contains("空响应"))
        }
    }

    // MARK: - Coordinator ladder + no switch + no backfill

    private func makeCoordinator(
        fake: FakeMarketDataSource,
        clock: ControllableMarketClock
    ) -> MarketDataCoordinator {
        MarketDataCoordinator(
            registry: FixedMarketDataProviderRegistry(
                descriptor: MarketDataProviderDescriptor(
                    id: "off-a",
                    displayName: "A",
                    trustTier: .official,
                    limitationSummary: "test"
                ),
                adapter: fake
            ),
            clock: clock,
            preferredProviderID: "off-a"
        )
    }

    func testInferredSignalsMapToIsRateLimitPausedAndDisplayInferredWait() async throws {
        let fake = FakeMarketDataSource(providerID: "off-a", trustTier: .official)
        let clock = ControllableMarketClock(now: Date(timeIntervalSince1970: 1_700_000_000))
        let coordinator = makeCoordinator(fake: fake, clock: clock)
        try await coordinator.connect()
        await coordinator.subscribe(symbol: "XAUUSD", timeframe: "15m")

        await fake.setRateLimitError(reason: "推断限流：HTTP 429", retryAfterSeconds: nil)
        do {
            _ = try await coordinator.latestSnapshot(10)
            XCTFail("expected rate limit")
        } catch let error as DataSourceError {
            XCTAssertTrue(error.isRateLimited)
        }

        let snap = await coordinator.coordinationSnapshot()
        XCTAssertTrue(snap.isRateLimitPaused)
        XCTAssertNotNil(snap.rateLimitPause)
        XCTAssertTrue(snap.rateLimitPause!.isInferred)
        XCTAssertEqual(snap.rateLimitPause!.localBackoffSeconds, 60)
        let line = snap.rateLimitPause!.displayLine(at: clock.now)
        XCTAssertTrue(line.contains("推断限流"), line)
        XCTAssertTrue(line.contains("本地退避剩余"), line)
        XCTAssertFalse(snap.canSubmitAnalysis)
        XCTAssertEqual(snap.activeProviderID, "off-a")
    }

    func testBackoffLadderAdvancesOnSuccessiveInferredPauses() async throws {
        let fake = FakeMarketDataSource(providerID: "off-a", trustTier: .official)
        let clock = ControllableMarketClock(now: Date(timeIntervalSince1970: 1_700_000_000))
        let coordinator = makeCoordinator(fake: fake, clock: clock)
        try await coordinator.connect()
        await coordinator.subscribe(symbol: "XAUUSD", timeframe: "15m")

        let expected: [TimeInterval] = [60, 300, 900]
        for (index, wait) in expected.enumerated() {
            await fake.setRateLimitError(reason: "推断限流：HTTP 429", retryAfterSeconds: nil)
            do {
                _ = try await coordinator.latestSnapshot(5)
                XCTFail("strike \(index + 1) expected rate limit")
            } catch let error as DataSourceError {
                XCTAssertTrue(error.isRateLimited)
            }
            var snap = await coordinator.coordinationSnapshot()
            XCTAssertEqual(snap.rateLimitPause?.localBackoffSeconds, wait, "strike \(index + 1)")
            XCTAssertEqual(snap.activeProviderID, "off-a", "must not switch provider during rate limit")

            // Elapse wait; recovery clears pause but does not backfill analysis.
            clock.advance(by: wait + 1)
            let recovered = await coordinator.clearRateLimitPauseIfRecovered()
            XCTAssertTrue(recovered)
            snap = await coordinator.coordinationSnapshot()
            XCTAssertNil(snap.rateLimitPause)
            XCTAssertEqual(snap.statusMessage.contains("不会自动补做"), true, snap.statusMessage)
            XCTAssertEqual(snap.activeProviderID, "off-a")
        }
    }

    func testRecoveryDoesNotBackfillAndDoesNotSwitchProvider() async throws {
        let fake = FakeMarketDataSource(providerID: "off-a", trustTier: .official)
        let clock = ControllableMarketClock(now: Date(timeIntervalSince1970: 1_700_000_000))
        let coordinator = makeCoordinator(fake: fake, clock: clock)
        try await coordinator.connect()
        await coordinator.subscribe(symbol: "XAUUSD", timeframe: "15m")

        await fake.setRateLimitError(reason: "推断限流：响应体为跳转脚本", retryAfterSeconds: nil)
        _ = try? await coordinator.latestSnapshot(5)

        var snap = await coordinator.coordinationSnapshot()
        XCTAssertTrue(snap.isRateLimitPaused)
        let providerDuringPause = snap.activeProviderID

        clock.advance(by: 61)
        let recovered = await coordinator.clearRateLimitPauseIfRecovered()
        XCTAssertTrue(recovered)
        snap = await coordinator.coordinationSnapshot()
        XCTAssertNil(snap.rateLimitPause)
        XCTAssertEqual(snap.activeProviderID, providerDuringPause)
        XCTAssertTrue(snap.statusMessage.contains("不会自动补做"))
        // No auto analysis / no provider switch side effect on recovery.
        XCTAssertNil(snap.lastSeriesSwitch)
    }

    func testProviderReportedRateLimitStillHonorsExplicitRetryAfter() async throws {
        let fake = FakeMarketDataSource(providerID: "off-a", trustTier: .official)
        let clock = ControllableMarketClock(now: Date(timeIntervalSince1970: 1_700_000_000))
        let coordinator = makeCoordinator(fake: fake, clock: clock)
        try await coordinator.connect()
        await coordinator.subscribe(symbol: "XAUUSD", timeframe: "15m")

        await fake.setRateLimitError(reason: "配额用尽", retryAfterSeconds: 30)
        _ = try? await coordinator.latestSnapshot(5)
        let snap = await coordinator.coordinationSnapshot()
        XCTAssertFalse(snap.rateLimitPause!.isInferred)
        XCTAssertEqual(snap.rateLimitPause!.localBackoffSeconds, 30)
        XCTAssertTrue(snap.rateLimitPause!.displayLine(at: clock.now).contains("限流暂停"))
        XCTAssertFalse(snap.rateLimitPause!.displayLine(at: clock.now).hasPrefix("推断"))
    }

    func testTrackingPauseReasonStillProviderRateLimit() throws {
        var controller = TrackingSessionController()
        let binding = ConfirmedSeriesBinding(
            alias: "XAUUSD",
            timeframe: "15m",
            providerID: "off-a",
            providerTrustTier: .official,
            exchangeOrVenue: "X",
            sourceSymbol: "XAUUSD",
            session: MarketSessionRules(sessionKey: "unknown", ianaTimeZone: "UTC"),
            priceAdjustmentPolicy: .rawAsTraded,
            confirmedAtUTC: Date(timeIntervalSince1970: 1_700_000_000)
        )
        try controller.start(
            binding: binding,
            budget: try TrackingBudget(maxRunCount: 10, tokenBudget: 100_000)
        )
        XCTAssertEqual(controller.session?.status, .active)
        let effect = controller.observe(
            TrackingObservation(
                activeSeriesIdentityKey: binding.marketSeries.identityKey,
                isRateLimitPaused: true,
                bindingFaultMessage: nil,
                hasConfirmedBinding: true
            )
        )
        XCTAssertEqual(effect.pauseReason, .providerRateLimit)
        XCTAssertTrue(effect.didPause)
        XCTAssertEqual(controller.session?.pauseReason, .providerRateLimit)
    }
}
