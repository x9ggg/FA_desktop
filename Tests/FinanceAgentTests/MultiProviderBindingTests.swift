import XCTest
@testable import FinanceAgentCore

/// Ticket 03: multi-provider selection, binding, credentials, rate-limit, no failover.
final class MultiProviderBindingTests: XCTestCase {

    private func officialDesc(id: String, name: String) -> MarketDataProviderDescriptor {
        MarketDataProviderDescriptor(
            id: id,
            displayName: name,
            trustTier: .official,
            limitationSummary: "official test"
        )
    }

    private func unofficialDesc(id: String, name: String) -> MarketDataProviderDescriptor {
        MarketDataProviderDescriptor(
            id: id,
            displayName: name,
            trustTier: .unofficial,
            limitationSummary: "unofficial test — interruption risk"
        )
    }

    // MARK: - Candidate ordering (Official first, no score)

    func testCandidateSearchSortsOfficialBeforeUnofficialWithoutAutoBind() async throws {
        let official = FakeMarketDataSource(providerID: "off-a", trustTier: .official)
        let unofficial = FakeMarketDataSource(providerID: "unoff-b", trustTier: .unofficial)
        await official.setDiscoveryCandidates([
            ProviderCandidateSummary(
                id: "off-a|X|AAA|15m",
                providerID: "off-a",
                providerDisplayName: "Official A",
                providerTrustTier: .official,
                limitationSummary: "official test",
                displayLabel: "AAA",
                exchangeOrVenue: "X",
                sourceSymbol: "AAA",
                timeframe: "15m",
                intervalKind: .native,
                derivationSourceTimeframe: nil,
                latestClosedBarTimeUTC: nil,
                delaySeconds: nil,
                continuity: .unknown,
                requiresCredential: false,
                requiresPaidAccess: false,
                ianaTimeZone: "UTC",
                sessionKey: "unknown",
                priceAdjustmentPolicy: .rawAsTraded,
                note: nil
            ),
        ])
        await unofficial.setDiscoveryCandidates([
            ProviderCandidateSummary(
                id: "unoff-b|Y|AAA|15m",
                providerID: "unoff-b",
                providerDisplayName: "Unofficial B",
                providerTrustTier: .unofficial,
                limitationSummary: "unofficial test",
                displayLabel: "AAA",
                exchangeOrVenue: "Y",
                sourceSymbol: "AAA",
                timeframe: "15m",
                intervalKind: .native,
                derivationSourceTimeframe: nil,
                latestClosedBarTimeUTC: nil,
                delaySeconds: nil,
                continuity: .unknown,
                requiresCredential: false,
                requiresPaidAccess: false,
                ianaTimeZone: "UTC",
                sessionKey: "unknown",
                priceAdjustmentPolicy: .rawAsTraded,
                note: nil
            ),
        ])

        let registry = FixedMarketDataProviderRegistry(adapters: [
            (officialDesc(id: "off-a", name: "Official A"), official),
            (unofficialDesc(id: "unoff-b", name: "Unofficial B"), unofficial),
        ])
        let coordinator = MarketDataCoordinator(
            registry: registry,
            preferredProviderID: "off-a"
        )

        let found = await coordinator.searchCandidates(query: "AAA", timeframe: "15m")
        XCTAssertEqual(found.count, 2)
        XCTAssertEqual(found[0].providerTrustTier, .official)
        XCTAssertEqual(found[1].providerTrustTier, .unofficial)

        let snap = await coordinator.coordinationSnapshot()
        XCTAssertEqual(snap.candidateSummaries.count, 2)
        XCTAssertNil(snap.confirmedBinding, "search must not auto-bind")
        XCTAssertFalse(snap.hasConfirmedBindingForActiveSeries)
        XCTAssertFalse(snap.canSubmitAnalysis)
    }

    // MARK: - Confirm binding + persistence

    func testConfirmBindingPersistsAndEnablesAnalysisGate() async throws {
        let fake = FakeMarketDataSource(providerID: "off-a", trustTier: .official)
        let bindings = InMemorySeriesBindingStore()
        let registry = FixedMarketDataProviderRegistry(
            descriptor: officialDesc(id: "off-a", name: "Official A"),
            adapter: fake
        )
        let coordinator = MarketDataCoordinator(
            registry: registry,
            bindings: bindings,
            preferredProviderID: "off-a"
        )

        let candidates = await coordinator.searchCandidates(query: "XAUUSD", timeframe: "15m")
        XCTAssertFalse(candidates.isEmpty)
        let candidate = candidates[0]

        let binding = try await coordinator.confirmBinding(candidate: candidate, alias: "黄金")
        XCTAssertEqual(binding.providerID, "off-a")
        XCTAssertEqual(binding.providerTrustTier, .official)
        XCTAssertEqual(binding.alias, "黄金")

        var snap = await coordinator.coordinationSnapshot()
        XCTAssertTrue(snap.hasConfirmedBindingForActiveSeries)
        XCTAssertTrue(snap.canSubmitAnalysis)
        XCTAssertEqual(snap.confirmedBinding?.sourceSymbol, candidate.sourceSymbol)
        XCTAssertEqual(snap.activeProviderTrustTier, .official)

        // Persisted by alias + timeframe
        let stored = bindings.load(alias: "黄金", timeframe: "15m")
        XCTAssertEqual(stored?.providerID, "off-a")
        XCTAssertEqual(stored?.providerTrustTier, .official)

        // Restore path surfaces provider + tier
        let restored = try await coordinator.restoreBindingIfPresent(alias: "黄金", timeframe: "15m")
        XCTAssertEqual(restored?.providerID, "off-a")
        snap = await coordinator.coordinationSnapshot()
        XCTAssertTrue(snap.hasConfirmedBindingForActiveSeries)
        XCTAssertEqual(snap.confirmedBinding?.providerTrustTier, .official)
    }

    // MARK: - Series Switch expires plan flag; no silent failover

    func testSeriesSwitchSetsExpiryFlagAndDoesNotFailoverOnFailure() async throws {
        let a = FakeMarketDataSource(providerID: "off-a", trustTier: .official)
        let b = FakeMarketDataSource(providerID: "off-b", trustTier: .official)
        let registry = FixedMarketDataProviderRegistry(adapters: [
            (officialDesc(id: "off-a", name: "A"), a),
            (officialDesc(id: "off-b", name: "B"), b),
        ])
        let coordinator = MarketDataCoordinator(registry: registry, preferredProviderID: "off-a")

        let candsA = await coordinator.searchCandidates(query: "AAA", timeframe: "15m")
        let bindA = candsA.first(where: { $0.providerID == "off-a" })!
        _ = try await coordinator.confirmBinding(candidate: bindA, alias: "AAA")

        let candsB = await coordinator.searchCandidates(query: "AAA", timeframe: "15m")
        let bindB = candsB.first(where: { $0.providerID == "off-b" })!
        _ = try await coordinator.switchSeries(to: bindB, alias: "AAA")

        let snap = await coordinator.coordinationSnapshot()
        XCTAssertEqual(snap.confirmedBinding?.providerID, "off-b")
        XCTAssertEqual(snap.lastSeriesSwitch?.previousProviderID, "off-a")
        XCTAssertEqual(snap.lastSeriesSwitch?.newProviderID, "off-b")
        XCTAssertTrue(snap.lastSeriesSwitch?.expiresPreviousPlan == true)

        // Fatal provider failure marks binding fault — does not switch back to off-a.
        await b.setFetchError(nil)
        // Simulate fatal via empty symbol after unsubscribe path: use rate limit then binding fault API.
        await coordinator.markBindingFault("模拟提供方不可用")
        let faultSnap = await coordinator.coordinationSnapshot()
        XCTAssertNotNil(faultSnap.bindingFault)
        XCTAssertEqual(faultSnap.confirmedBinding?.providerID, "off-b", "must not silent-failover to previous provider")
        XCTAssertFalse(faultSnap.canSubmitAnalysis)
    }

    // MARK: - Rate-limit pause

    func testRateLimitPauseSurfacesRecoveryAndBlocksAnalysis() async throws {
        let fake = FakeMarketDataSource(providerID: "off-a", trustTier: .official)
        let clock = ControllableMarketClock(now: Date(timeIntervalSince1970: 1_700_000_000))
        let registry = FixedMarketDataProviderRegistry(
            descriptor: officialDesc(id: "off-a", name: "A"),
            adapter: fake
        )
        let coordinator = MarketDataCoordinator(
            registry: registry,
            clock: clock,
            preferredProviderID: "off-a"
        )
        try await coordinator.connect()
        await coordinator.subscribe(symbol: "XAUUSD", timeframe: "15m")

        await fake.setRateLimitError(reason: "配额用尽", retryAfterSeconds: 30)
        do {
            _ = try await coordinator.latestSnapshot(10)
            XCTFail("expected rate limit")
        } catch let error as DataSourceError {
            XCTAssertTrue(error.isRateLimited)
        }

        var snap = await coordinator.coordinationSnapshot()
        XCTAssertNotNil(snap.rateLimitPause)
        XCTAssertTrue(snap.isRateLimitPaused)
        let paused = await coordinator.isAnalysisPausedByRateLimit()
        XCTAssertTrue(paused)
        XCTAssertTrue(snap.rateLimitPause!.displayLine.contains("配额用尽"))
        XCTAssertFalse(snap.canSubmitAnalysis)

        // Before recovery: still paused
        let stillPaused = await coordinator.clearRateLimitPauseIfRecovered()
        XCTAssertFalse(stillPaused)

        // After recovery: refresh may resume; no provider switch / no backfill flag
        clock.advance(by: 31)
        let recovered = await coordinator.clearRateLimitPauseIfRecovered()
        XCTAssertTrue(recovered)
        snap = await coordinator.coordinationSnapshot()
        XCTAssertNil(snap.rateLimitPause)
        XCTAssertEqual(snap.activeProviderID, "off-a")
    }

    // MARK: - Coordination snapshot carries no secret material

    func testCoordinationSnapshotDoesNotCarrySecretMaterial() async throws {
        let fake = FakeMarketDataSource()
        let coordinator = MarketDataCoordinator(
            registry: FixedMarketDataProviderRegistry(
                descriptor: officialDesc(id: "fake-provider", name: "Fake"),
                adapter: fake
            )
        )
        try await coordinator.connect()
        let snap = await coordinator.coordinationSnapshot()
        let mirror = String(describing: snap)
        XCTAssertFalse(mirror.contains("apiKey"))
        XCTAssertFalse(mirror.contains("api_key"))
        XCTAssertFalse(mirror.contains("token="))
        XCTAssertFalse(mirror.contains("finance-agent-provider-credential"))
    }

    // MARK: - Provider Candidate Summary factual fields

    func testProviderCandidateSummaryHasRequiredFactualFields() {
        let c = ProviderCandidateSummary(
            id: "id",
            providerID: MarketDataProviderID.binance,
            providerDisplayName: "Binance",
            providerTrustTier: .official,
            limitationSummary: "exchange-native",
            displayLabel: "BTCUSDT",
            exchangeOrVenue: "BINANCE",
            sourceSymbol: "BTCUSDT",
            timeframe: "15m",
            intervalKind: .native,
            derivationSourceTimeframe: nil,
            latestClosedBarTimeUTC: Date(timeIntervalSince1970: 1_700_000_000),
            delaySeconds: 12,
            continuity: .continuous,
            requiresCredential: false,
            requiresPaidAccess: false,
            ianaTimeZone: "UTC",
            sessionKey: "crypto_24x7",
            priceAdjustmentPolicy: .rawAsTraded,
            note: nil
        )
        XCTAssertEqual(c.providerTrustTier, .official)
        XCTAssertEqual(c.intervalKind, .native)
        XCTAssertNotNil(c.latestClosedBarTimeUTC)
        XCTAssertEqual(c.continuity, .continuous)
        XCTAssertFalse(c.requiresCredential)
    }
}
