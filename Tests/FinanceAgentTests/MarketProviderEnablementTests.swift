import XCTest
@testable import FinanceAgentCore

/// Issue #5 / PHASE2 §数据源默认值: runtime-only enablement (no compile-time flags).
final class MarketProviderEnablementTests: XCTestCase {

    // MARK: - Fresh install defaults

    func testFreshInstallEnablesOnlyOfficialProviders() {
        let settings = AppSettings()
        let enabled = settings.marketProviderEnablement
        let officialIDs = InitialProviderPortfolio.all
            .filter { $0.trustTier == .official }
            .map(\.id)
        XCTAssertFalse(officialIDs.isEmpty)
        XCTAssertEqual(Set(enabled.enabledIDs), Set(officialIDs))
        XCTAssertTrue(enabled.isEnabled(MarketDataProviderID.binance))
        for desc in InitialProviderPortfolio.all where desc.trustTier != .official {
            XCTAssertFalse(
                enabled.isEnabled(desc.id),
                "non-Official \(desc.id) must be disabled on fresh install"
            )
        }
        XCTAssertEqual(settings.general.lastDataSource, MarketDataProviderID.binance)
    }

    func testFreshInstallDefaultsMatchPortfolioOfficialFilter() {
        let defaults = MarketProviderEnablement.freshInstallDefaults
        XCTAssertEqual(defaults.enabledIDs, [MarketDataProviderID.binance])
        XCTAssertEqual(
            defaults.enabledIDs,
            InitialProviderPortfolio.all.filter { $0.trustTier == .official }.map(\.id)
        )
    }

    // MARK: - Upgrade path

    func testMissingEnablementKeyKeepsAllProvidersEnabled() throws {
        // Pre-Issue-#5 settings.json: market_providers_enabled absent.
        let json = """
        {
          "general": {
            "last_data_source": "eastmoney-a-share",
            "last_symbol": "600519"
          },
          "market_provider_order": {
            "a_share": ["eastmoney-a-share", "tencent-a-share"],
            "hong_kong": ["eastmoney-hong-kong"],
            "us": ["eastmoney-us"],
            "crypto": ["binance"]
          }
        }
        """
        let data = try XCTUnwrap(json.data(using: .utf8))
        let decoded = try JSONDecoder().decode(AppSettings.self, from: data)
        XCTAssertEqual(
            Set(decoded.marketProviderEnablement.enabledIDs),
            Set(InitialProviderPortfolio.all.map(\.id)),
            "upgrade without the key must not silently restrict existing users"
        )
        XCTAssertTrue(decoded.marketProviderEnablement.isEnabled(MarketDataProviderID.eastmoneyAShare))
        XCTAssertTrue(decoded.marketProviderEnablement.isEnabled(MarketDataProviderID.tradingViewCompat))
        // Existing last source / order preserved.
        XCTAssertEqual(decoded.general.lastDataSource, "eastmoney-a-share")
        XCTAssertEqual(decoded.marketProviderOrder.aShare.first, MarketDataProviderID.eastmoneyAShare)
    }

    func testExplicitEnablementRoundTripPreservesUserChoice() throws {
        var settings = AppSettings()
        settings.marketProviderEnablement = MarketProviderEnablement(enabledIDs: [
            MarketDataProviderID.binance,
            MarketDataProviderID.eastmoneyAShare,
        ])
        let data = try JSONEncoder().encode(settings)
        let json = String(data: data, encoding: .utf8) ?? ""
        XCTAssertTrue(json.contains("market_providers_enabled"))
        XCTAssertTrue(json.contains("enabled_ids"))
        let decoded = try JSONDecoder().decode(AppSettings.self, from: data)
        XCTAssertEqual(
            Set(decoded.marketProviderEnablement.enabledIDs),
            Set([MarketDataProviderID.binance, MarketDataProviderID.eastmoneyAShare])
        )
        XCTAssertFalse(decoded.marketProviderEnablement.isEnabled(MarketDataProviderID.tencentAShare))
    }

    func testSetEnabledMutatesMembership() {
        var e = MarketProviderEnablement.freshInstallDefaults
        XCTAssertFalse(e.isEnabled(MarketDataProviderID.sinaAShare))
        e.setEnabled(MarketDataProviderID.sinaAShare, true)
        XCTAssertTrue(e.isEnabled(MarketDataProviderID.sinaAShare))
        e.setEnabled(MarketDataProviderID.sinaAShare, true) // idempotent
        XCTAssertEqual(e.enabledIDs.filter { $0 == MarketDataProviderID.sinaAShare }.count, 1)
        e.setEnabled(MarketDataProviderID.sinaAShare, false)
        XCTAssertFalse(e.isEnabled(MarketDataProviderID.sinaAShare))
    }

    // MARK: - Coordinator discovery respects enablement

    func testSearchCandidatesSkipsDisabledProviders() async throws {
        let binance = FakeMarketDataSource(
            providerID: MarketDataProviderID.binance,
            trustTier: .official
        )
        let eastmoney = FakeMarketDataSource(
            providerID: MarketDataProviderID.eastmoneyAShare,
            trustTier: .unofficial
        )
        let registry = FixedMarketDataProviderRegistry(adapters: [
            (
                MarketDataProviderDescriptor(
                    id: MarketDataProviderID.binance,
                    displayName: "Binance",
                    trustTier: .official,
                    limitationSummary: "test"
                ),
                binance
            ),
            (
                MarketDataProviderDescriptor(
                    id: MarketDataProviderID.eastmoneyAShare,
                    displayName: "东财",
                    trustTier: .unofficial,
                    limitationSummary: "test"
                ),
                eastmoney
            ),
        ])
        let coord = MarketDataCoordinator(
            registry: registry,
            preferredProviderID: MarketDataProviderID.binance,
            enabledProviderIDs: [MarketDataProviderID.binance]
        )
        // FakeMarketDataSource default discovery echoes the query — no custom seed needed.

        let found = await coord.searchCandidates(query: "BTC", timeframe: "15m")
        XCTAssertEqual(found.map(\.providerID), [MarketDataProviderID.binance])
        XCTAssertFalse(found.contains(where: { $0.providerID == MarketDataProviderID.eastmoneyAShare }))
    }

    func testNilEnablementKeepsFullCatalogDiscovery() async throws {
        let em = FakeMarketDataSource(
            providerID: MarketDataProviderID.eastmoneyAShare,
            trustTier: .unofficial
        )
        let tx = FakeMarketDataSource(
            providerID: MarketDataProviderID.tencentAShare,
            trustTier: .unofficial
        )
        let registry = FixedMarketDataProviderRegistry(adapters: [
            (
                MarketDataProviderDescriptor(
                    id: MarketDataProviderID.eastmoneyAShare,
                    displayName: "东财",
                    trustTier: .unofficial,
                    limitationSummary: "t"
                ),
                em
            ),
            (
                MarketDataProviderDescriptor(
                    id: MarketDataProviderID.tencentAShare,
                    displayName: "腾讯",
                    trustTier: .unofficial,
                    limitationSummary: "t"
                ),
                tx
            ),
        ])
        let coord = MarketDataCoordinator(registry: registry, enabledProviderIDs: nil)
        let found = await coord.searchCandidates(query: "600519", timeframe: "1D")
        XCTAssertEqual(Set(found.map(\.providerID)), [
            MarketDataProviderID.eastmoneyAShare,
            MarketDataProviderID.tencentAShare,
        ])
    }

    func testRegistryStillBuildsDisabledAdapters() throws {
        // Contract tests / connectivity need every adapter present at compile/runtime.
        let registry = DefaultMarketDataProviderRegistry()
        let catalog = registry.catalog()
        XCTAssertGreaterThan(catalog.count, 1)
        for desc in catalog {
            XCTAssertNoThrow(try registry.makeAdapter(providerID: desc.id))
        }
        // Enablement is orthogonal: full catalog always registered.
        XCTAssertTrue(catalog.contains(where: { $0.id == MarketDataProviderID.tradingViewCompat }))
        XCTAssertTrue(catalog.contains(where: { $0.id == MarketDataProviderID.eastmoneyAShare }))
    }

}
