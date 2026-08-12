import XCTest
@testable import FinanceAgentCore

private final class ReplayAdapterQueue: @unchecked Sendable {
    private let lock = NSLock()
    private var adapters: [any MarketDataSource]

    init(_ adapters: [any MarketDataSource]) {
        self.adapters = adapters
    }

    func next() throws -> any MarketDataSource {
        lock.lock(); defer { lock.unlock() }
        guard !adapters.isEmpty else {
            throw MarketDataProviderRegistryError.unknownProvider("replay-test-exhausted")
        }
        return adapters.removeFirst()
    }
}

/// Formal market-data coordination seam tests.
/// Asserts user-observable coordination state with an offline fake provider (no network, no API keys).
final class MarketDataCoordinatorTests: XCTestCase {

    private func makeFakeDescriptor(
        id: String = "fake-provider",
        tier: ProviderTrustTier = .official
    ) -> MarketDataProviderDescriptor {
        MarketDataProviderDescriptor(
            id: id,
            displayName: "Fake Provider",
            trustTier: tier,
            limitationSummary: "测试用假提供方，不访问网络"
        )
    }

    private func makeCoordinator(
        adapter: FakeMarketDataSource,
        descriptor: MarketDataProviderDescriptor? = nil,
        clock: ControllableMarketClock = ControllableMarketClock(),
        calendar: any TradingCalendarProviding = UnknownTradingCalendar(),
        bindings: InMemorySeriesBindingStore = InMemorySeriesBindingStore()
    ) -> MarketDataCoordinator {
        let desc = descriptor ?? makeFakeDescriptor()
        let registry = FixedMarketDataProviderRegistry(descriptor: desc, adapter: adapter)
        return MarketDataCoordinator(
            registry: registry,
            clock: clock,
            calendar: calendar,
            bindings: bindings,
            preferredProviderID: desc.id
        )
    }

    // MARK: - Connect → subscribe → fetch → unsubscribe

    func testConnectSubscribeFetchUnsubscribeFlowUpdatesObservableState() async throws {
        let bars = FakeMarketDataSource.sampleBars(count: 25, formingHead: true)
        let fake = FakeMarketDataSource(bars: bars)
        let coordinator = makeCoordinator(adapter: fake)

        // Before connect
        var snap = await coordinator.coordinationSnapshot()
        XCTAssertEqual(snap.connection, .disconnected)
        XCTAssertFalse(snap.isConnected)
        XCTAssertFalse(snap.isSubscribed)
        XCTAssertTrue(snap.latestBars.isEmpty)
        XCTAssertNil(snap.lastError)

        // Connect
        try await coordinator.connect()
        snap = await coordinator.coordinationSnapshot()
        XCTAssertEqual(snap.connection, .connected)
        XCTAssertTrue(snap.isConnected)
        XCTAssertEqual(snap.activeProviderID, "fake-provider")
        XCTAssertEqual(snap.activeProviderTrustTier, .official)
        XCTAssertNil(snap.lastError)
        // Counts are internal to the fake; prefer observable coordinator state above.
        // Still verify the adapter was exercised once (await outside XCTAssert autoclosure).
        let connectCalls = await fake.connectCallCount
        XCTAssertEqual(connectCalls, 1)

        // Subscribe
        await coordinator.setExchange("OANDA")
        await coordinator.subscribe(symbol: "XAUUSD", timeframe: "15m")
        snap = await coordinator.coordinationSnapshot()
        XCTAssertTrue(snap.isSubscribed)
        XCTAssertEqual(snap.activeSubscription?.symbolAlias, "XAUUSD")
        XCTAssertEqual(snap.activeSubscription?.symbol, "XAUUSD")
        XCTAssertEqual(snap.activeSubscription?.timeframe, "15m")
        XCTAssertEqual(snap.activeSubscription?.exchange, "OANDA")
        XCTAssertEqual(snap.activeSubscription?.providerID, "fake-provider")
        XCTAssertEqual(snap.activeSubscription?.providerTrustTier, .official)
        XCTAssertEqual(snap.activeMarketSeries?.instrument.sourceSymbol, "XAUUSD")
        XCTAssertEqual(snap.activeMarketSeries?.session.ianaTimeZone.isEmpty, false)
        let subscribeCalls = await fake.subscribeCallCount
        XCTAssertEqual(subscribeCalls, 1)

        // Fetch
        let fetched = try await coordinator.latestSnapshot(20)
        XCTAssertEqual(fetched.count, 20)
        XCTAssertEqual(fetched.first?.tsOpen, bars.first?.tsOpen)
        snap = await coordinator.coordinationSnapshot()
        XCTAssertEqual(snap.latestBars.count, 20)
        XCTAssertNil(snap.lastError)
        let fetchCalls = await fake.latestSnapshotCallCount
        XCTAssertEqual(fetchCalls, 1)

        // Unsubscribe / cancel subscription
        await coordinator.unsubscribe()
        snap = await coordinator.coordinationSnapshot()
        XCTAssertFalse(snap.isSubscribed)
        XCTAssertNil(snap.activeSubscription)
        XCTAssertTrue(snap.latestBars.isEmpty)
        let unsubscribeCalls = await fake.unsubscribeCallCount
        XCTAssertEqual(unsubscribeCalls, 1)

        // Disconnect
        await coordinator.disconnect()
        snap = await coordinator.coordinationSnapshot()
        XCTAssertEqual(snap.connection, .disconnected)
        XCTAssertFalse(snap.isConnected)
        XCTAssertNil(snap.activeProviderID)
        let disconnectCalls = await fake.disconnectCallCount
        XCTAssertEqual(disconnectCalls, 1)
    }

    // MARK: - Connection failure is observable

    func testConnectFailureSurfacesErrorStateWithoutNetwork() async {
        let fake = FakeMarketDataSource()
        await fake.setConnectError("模拟连接拒绝")
        let coordinator = makeCoordinator(adapter: fake)

        do {
            try await coordinator.connect()
            XCTFail("expected connect to throw")
        } catch {
            // expected
        }

        let snap = await coordinator.coordinationSnapshot()
        if case .failed(let message) = snap.connection {
            XCTAssertTrue(message.contains("模拟连接拒绝"), message)
        } else {
            XCTFail("expected failed connection state, got \(snap.connection)")
        }
        XCTAssertEqual(snap.lastError, "模拟连接拒绝")
        XCTAssertFalse(snap.isConnected)
    }

    // MARK: - Fetch failure is observable; subscription remains

    func testFetchFailureRecordsObservableError() async throws {
        let fake = FakeMarketDataSource()
        let coordinator = makeCoordinator(adapter: fake)
        try await coordinator.connect()
        await coordinator.subscribe(symbol: "EURUSD", timeframe: "1h")
        await fake.setFetchError("模拟限流")

        do {
            _ = try await coordinator.latestSnapshot(10)
            XCTFail("expected fetch to throw")
        } catch {
            // expected
        }

        let snap = await coordinator.coordinationSnapshot()
        XCTAssertEqual(snap.lastError, "模拟限流")
        XCTAssertTrue(snap.isSubscribed)
        XCTAssertEqual(snap.statusMessage, "取数失败")
    }

    // MARK: - Dependency injection seams

    func testInjectableClockCalendarAndBindingStore() async throws {
        let fake = FakeMarketDataSource()
        let clock = ControllableMarketClock(now: Date(timeIntervalSince1970: 1_600_000_000))
        let bindings = InMemorySeriesBindingStore()
        bindings.save(
            StoredSeriesBinding(
                alias: "黄金",
                timeframe: "15m",
                providerID: "fake-provider",
                providerTrustTier: .official,
                exchange: "OANDA",
                sourceSymbol: "XAUUSD"
            )
        )
        let coordinator = makeCoordinator(
            adapter: fake,
            clock: clock,
            calendar: UnknownTradingCalendar(),
            bindings: bindings
        )

        let now = await coordinator.currentTime()
        XCTAssertEqual(now.timeIntervalSince1970, 1_600_000_000, accuracy: 0.001)
        let calendarKnown = await coordinator.isCalendarKnown(forExchange: "OANDA")
        XCTAssertFalse(calendarKnown)

        let loaded = await coordinator.loadStoredBinding(alias: "黄金", timeframe: "15m")
        XCTAssertEqual(loaded?.sourceSymbol, "XAUUSD")
        XCTAssertEqual(loaded?.providerID, "fake-provider")
        XCTAssertEqual(loaded?.providerTrustTier, .official)

        // Catalog is visible without connecting
        let catalog = await coordinator.providerCatalog()
        XCTAssertEqual(catalog.count, 1)
        XCTAssertEqual(catalog[0].id, "fake-provider")
        XCTAssertEqual(catalog[0].trustTier, .official)
        XCTAssertFalse(catalog[0].requiresCredential)
    }

    // MARK: - Candidates field exists and starts empty (discovery is a later ticket)

    func testCandidatesStartEmptyAndConnectionDoesNotAutoBind() async throws {
        let fake = FakeMarketDataSource()
        let coordinator = makeCoordinator(adapter: fake)
        try await coordinator.connect()

        let snap = await coordinator.coordinationSnapshot()
        XCTAssertTrue(snap.candidates.isEmpty, "connect must not invent candidates")
        XCTAssertFalse(snap.isSubscribed, "connect must not invent an active subscription")
        XCTAssertFalse(snap.hasConfirmedBindingForActiveSeries)
        XCTAssertFalse(snap.canSubmitAnalysis)
    }

    // MARK: - Production registry: Official-first portfolio, TradingView remains Unofficial

    func testDefaultRegistryListsInitialPortfolioWithTradingViewUnofficial() async {
        let registry = DefaultMarketDataProviderRegistry()
        let catalog = registry.catalog()
        // Official first (Binance), then Unofficial (Eastmoney, Tencent, Sina, TradingView). ADR-0054.
        // Sina HK/US and Tencent HK intraday are retracted (ticket 12): Sina's kline endpoint
        // is A-share-only, and Tencent HK/US intraday endpoints both error on real requests.
        XCTAssertEqual(catalog.count, 9)
        XCTAssertEqual(catalog.map(\.id), [
            MarketDataProviderID.binance,
            MarketDataProviderID.eastmoneyAShare,
            MarketDataProviderID.eastmoneyHongKong,
            MarketDataProviderID.eastmoneyUS,
            MarketDataProviderID.tencentAShare,
            MarketDataProviderID.tencentHongKong,
            MarketDataProviderID.tencentUS,
            MarketDataProviderID.sinaAShare,
            MarketDataProviderID.tradingViewCompat,
        ])
        // Official providers sort before Unofficial (no composite score).
        XCTAssertEqual(catalog.first?.trustTier, .official)
        XCTAssertEqual(catalog.first?.id, MarketDataProviderID.binance)
        XCTAssertFalse(catalog.first?.requiresCredential ?? true)
        for id in [
            MarketDataProviderID.eastmoneyAShare,
            MarketDataProviderID.eastmoneyHongKong,
            MarketDataProviderID.eastmoneyUS,
            MarketDataProviderID.tencentAShare,
            MarketDataProviderID.tencentHongKong,
            MarketDataProviderID.tencentUS,
            MarketDataProviderID.sinaAShare,
        ] {
            let em = try! XCTUnwrap(catalog.first { $0.id == id })
            XCTAssertEqual(em.trustTier, .unofficial)
            XCTAssertTrue(em.limitationSummary.contains("非官方"))
            XCTAssertFalse(em.requiresCredential)
        }
        for id in [MarketDataProviderID.tencentHongKong, MarketDataProviderID.tencentUS] {
            let tencent = try! XCTUnwrap(catalog.first { $0.id == id })
            XCTAssertTrue(
                tencent.limitationSummary.contains("仅日线")
                    || tencent.limitationSummary.contains("无日内")
            )
        }
        let sina = try! XCTUnwrap(catalog.first { $0.id == MarketDataProviderID.sinaAShare })
        XCTAssertEqual(sina.trustTier, .unofficial)
        XCTAssertTrue(sina.limitationSummary.contains("无复权"))
        XCTAssertFalse(sina.requiresCredential)
        let tv = try! XCTUnwrap(catalog.first { $0.id == MarketDataProviderID.tradingViewCompat })
        XCTAssertEqual(tv.trustTier, .unofficial)
        XCTAssertFalse(tv.limitationSummary.isEmpty)
        XCTAssertFalse(tv.requiresCredential)

        let coordinator = MarketDataCoordinator(registry: registry)
        let visible = await coordinator.providerCatalog()
        XCTAssertEqual(visible.first?.trustTier, .official)
        XCTAssertEqual(visible.last?.id, MarketDataProviderID.tradingViewCompat)
        XCTAssertEqual(visible.last?.trustTier, .unofficial)
    }

    // MARK: - MarketDataSource contract still usable through coordinator

    func testCoordinatorSatisfiesMarketDataSourcePullContract() async throws {
        let fake = FakeMarketDataSource()
        let coordinator: any MarketDataSource = makeCoordinator(adapter: fake)

        try await coordinator.connect()
        await coordinator.subscribe(symbol: "XAUUSD", timeframe: "15m")
        let bars = try await coordinator.latestSnapshot(5)
        XCTAssertEqual(bars.count, 5)
        await coordinator.unsubscribe()
        await coordinator.disconnect()
    }

    func testReplayPathEvidenceUsesSeparateAdapterFromSameProvider() async throws {
        let t0: Double = 1_700_000_000_000
        let parentBars = [
            KlineBar(
                seq: 2, tsOpen: t0 + 900_000,
                open: 100, high: 101, low: 99, close: 100.5,
                volume: 10, closed: true
            ),
            KlineBar(
                seq: 1, tsOpen: t0,
                open: 100, high: 103, low: 98, close: 101,
                volume: 10, closed: true
            ),
        ]
        let lowerBars = (0..<15).map { index in
            KlineBar(
                seq: index + 1,
                tsOpen: t0 + Double(index) * 60_000,
                open: 100, high: 101, low: 99, close: 100.2,
                volume: 1, closed: true
            )
        }.reversed()
        let active = FakeMarketDataSource(bars: parentBars)
        let lower = FakeMarketDataSource(bars: Array(lowerBars))
        let descriptor = makeFakeDescriptor()
        let queue = ReplayAdapterQueue([active, lower])
        let registry = FixedMarketDataProviderRegistry(descriptors: [descriptor]) { id in
            guard id == descriptor.id else {
                throw MarketDataProviderRegistryError.unknownProvider(id)
            }
            return try queue.next()
        }
        let coordinator = MarketDataCoordinator(
            registry: registry,
            preferredProviderID: descriptor.id
        )
        let candidate = ProviderCandidateSummary(
            id: "fake-provider|TEST|BTCUSDT|15m",
            providerID: descriptor.id,
            providerDisplayName: descriptor.displayName,
            providerTrustTier: descriptor.trustTier,
            limitationSummary: descriptor.limitationSummary,
            displayLabel: "BTCUSDT",
            exchangeOrVenue: "TEST",
            sourceSymbol: "BTCUSDT",
            timeframe: "15m",
            intervalKind: .native,
            derivationSourceTimeframe: nil,
            latestClosedBarTimeUTC: nil,
            delaySeconds: nil,
            continuity: .continuous,
            requiresCredential: false,
            requiresPaidAccess: false,
            ianaTimeZone: "UTC",
            sessionKey: "crypto_24x7",
            priceAdjustmentPolicy: .rawAsTraded,
            note: nil
        )
        let binding = try await coordinator.confirmBinding(candidate: candidate, alias: "BTCUSDT")

        let evidence = try await coordinator.fetchReplayLowerTimeframeEvidence(
            seriesIdentityKey: binding.marketSeries.identityKey,
            parentBarsNewestFirst: parentBars,
            ambiguousParentOpenTimes: [t0]
        )

        XCTAssertEqual(evidence?.providerID, descriptor.id)
        XCTAssertEqual(evidence?.sourceTimeframe, "1m")
        XCTAssertEqual(evidence?.barsByParentOpenTimeUTCMs[t0]?.count, 15)
        let activeSubscriptions = await active.subscribeCallCount
        let lowerSubscriptions = await lower.subscribeCallCount
        let lowerDisconnects = await lower.disconnectCallCount
        XCTAssertEqual(activeSubscriptions, 1, "active chart subscription must not switch")
        XCTAssertEqual(lowerSubscriptions, 1)
        XCTAssertEqual(lowerDisconnects, 1)
        let snapshot = await coordinator.coordinationSnapshot()
        XCTAssertEqual(snapshot.activeSubscription?.timeframe, "15m")
        XCTAssertEqual(snapshot.activeProviderID, descriptor.id)
    }

    func testReplayPathEvidenceKeepsAmbiguityWhenLowerIntervalAdjustmentDiffers() async throws {
        let t0: Double = 1_700_000_000_000
        let parentBars = [
            KlineBar(
                seq: 1, tsOpen: t0,
                open: 100, high: 103, low: 98, close: 101,
                volume: 10, closed: true
            ),
        ]
        let active = FakeMarketDataSource(bars: parentBars)
        let lower = FakeMarketDataSource(bars: parentBars)
        let descriptor = makeFakeDescriptor()
        let queue = ReplayAdapterQueue([active, lower])
        let registry = FixedMarketDataProviderRegistry(descriptors: [descriptor]) { _ in
            try queue.next()
        }
        let coordinator = MarketDataCoordinator(
            registry: registry,
            preferredProviderID: descriptor.id
        )
        let candidate = ProviderCandidateSummary(
            id: "fake-provider|NASDAQ|AAPL|1d",
            providerID: descriptor.id,
            providerDisplayName: descriptor.displayName,
            providerTrustTier: descriptor.trustTier,
            limitationSummary: descriptor.limitationSummary,
            displayLabel: "AAPL",
            exchangeOrVenue: "NASDAQ",
            sourceSymbol: "AAPL",
            timeframe: "1d",
            intervalKind: .native,
            derivationSourceTimeframe: nil,
            latestClosedBarTimeUTC: nil,
            delaySeconds: nil,
            continuity: .continuous,
            requiresCredential: false,
            requiresPaidAccess: false,
            ianaTimeZone: "America/New_York",
            sessionKey: "us_equity",
            priceAdjustmentPolicy: .forwardAdjusted,
            note: nil
        )
        let binding = try await coordinator.confirmBinding(candidate: candidate, alias: "AAPL")

        let evidence = try await coordinator.fetchReplayLowerTimeframeEvidence(
            seriesIdentityKey: binding.marketSeries.identityKey,
            parentBarsNewestFirst: parentBars,
            ambiguousParentOpenTimes: [t0]
        )

        XCTAssertNil(evidence, "raw intraday bars must not resolve a forward-adjusted plan")
        let lowerSubscribeCalls = await lower.subscribeCallCount
        let finalSnapshot = await coordinator.coordinationSnapshot()
        XCTAssertEqual(lowerSubscribeCalls, 0)
        XCTAssertEqual(finalSnapshot.activeSubscription?.timeframe, "1d")
    }

    func testHistoricalRecoveryPagesBackwardOnSameConfirmedBinding() async throws {
        let newest: Double = 1_700_000_000_000
        let bars = (0..<2_500).map { index in
            KlineBar(
                seq: index + 1,
                tsOpen: newest - Double(index) * 60_000,
                open: 100, high: 101, low: 99, close: 100.5,
                volume: 1, closed: true
            )
        }
        let fake = FakeMarketDataSource(bars: bars)
        let descriptor = makeFakeDescriptor()
        let coordinator = makeCoordinator(adapter: fake, descriptor: descriptor)
        let candidate = ProviderCandidateSummary(
            id: "fake-provider|BINANCE|BTCUSDT|1m",
            providerID: descriptor.id,
            providerDisplayName: descriptor.displayName,
            providerTrustTier: descriptor.trustTier,
            limitationSummary: descriptor.limitationSummary,
            displayLabel: "BTCUSDT",
            exchangeOrVenue: "BINANCE",
            sourceSymbol: "BTCUSDT",
            timeframe: "1m",
            intervalKind: .native,
            derivationSourceTimeframe: nil,
            latestClosedBarTimeUTC: nil,
            delaySeconds: nil,
            continuity: .continuous,
            requiresCredential: false,
            requiresPaidAccess: false,
            ianaTimeZone: "UTC",
            sessionKey: "crypto_24x7",
            priceAdjustmentPolicy: .rawAsTraded,
            note: nil
        )
        let binding = try await coordinator.confirmBinding(candidate: candidate, alias: "BTCUSDT")
        _ = try await coordinator.latestSnapshot(100)
        let required = bars[2_200].tsOpen

        let recovered = try await coordinator.historicalSnapshot(
            includingOpenTimeUTCMs: required,
            maxBars: 2_500,
            pageSize: 400
        )

        let fetchCalls = await fake.latestSnapshotCallCount
        let finalSnapshot = await coordinator.coordinationSnapshot()
        XCTAssertTrue(recovered.contains { abs($0.tsOpen - required) < 0.5 })
        XCTAssertGreaterThan(fetchCalls, 2)
        XCTAssertEqual(
            finalSnapshot.confirmedBinding?.marketSeries.identityKey,
            binding.marketSeries.identityKey
        )
    }
}
