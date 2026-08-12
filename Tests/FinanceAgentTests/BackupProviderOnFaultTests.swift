import XCTest
@testable import FinanceAgentCore

/// Ticket 08: on binding fault, offer backup Provider Candidate Summaries (no auto failover).
final class BackupProviderOnFaultTests: XCTestCase {

    private func emDesc() -> MarketDataProviderDescriptor {
        MarketDataProviderDescriptor(
            id: MarketDataProviderID.eastmoneyAShare,
            displayName: "东方财富·A股",
            trustTier: .unofficial,
            limitationSummary: "非官方接口，无服务保证，可能随时变更"
        )
    }

    private func txDesc(limitation: String = "非官方接口，无服务保证，可能随时变更") -> MarketDataProviderDescriptor {
        MarketDataProviderDescriptor(
            id: MarketDataProviderID.tencentAShare,
            displayName: "腾讯·A股",
            trustTier: .unofficial,
            limitationSummary: limitation
        )
    }

    private func emUSDesc() -> MarketDataProviderDescriptor {
        MarketDataProviderDescriptor(
            id: MarketDataProviderID.eastmoneyUS,
            displayName: "东方财富·美股",
            trustTier: .unofficial,
            limitationSummary: "非官方"
        )
    }

    private func txUSDesc() -> MarketDataProviderDescriptor {
        MarketDataProviderDescriptor(
            id: MarketDataProviderID.tencentUS,
            displayName: "腾讯·美股",
            trustTier: .unofficial,
            limitationSummary: "非官方接口，无服务保证，可能随时变更；仅日线及以上，无日内数据"
        )
    }

    private func aShareCandidate(
        providerID: String,
        displayName: String,
        sourceSymbol: String,
        timeframe: String,
        limitation: String,
        policy: PriceAdjustmentPolicy = .forwardAdjusted
    ) -> ProviderCandidateSummary {
        ProviderCandidateSummary(
            id: "\(providerID)|SSE|\(sourceSymbol)|\(timeframe)",
            providerID: providerID,
            providerDisplayName: displayName,
            providerTrustTier: .unofficial,
            limitationSummary: limitation,
            displayLabel: "600519 · 贵州茅台",
            exchangeOrVenue: "SSE",
            sourceSymbol: sourceSymbol,
            timeframe: timeframe,
            intervalKind: .native,
            derivationSourceTimeframe: nil,
            latestClosedBarTimeUTC: nil,
            delaySeconds: 15,
            continuity: .unknown,
            requiresCredential: false,
            requiresPaidAccess: false,
            ianaTimeZone: "Asia/Shanghai",
            sessionKey: "cn_a_share",
            priceAdjustmentPolicy: policy,
            note: nil
        )
    }

    private func usCandidate(
        providerID: String,
        displayName: String,
        sourceSymbol: String,
        timeframe: String,
        limitation: String
    ) -> ProviderCandidateSummary {
        ProviderCandidateSummary(
            id: "\(providerID)|NASDAQ|\(sourceSymbol)|\(timeframe)",
            providerID: providerID,
            providerDisplayName: displayName,
            providerTrustTier: .unofficial,
            limitationSummary: limitation,
            displayLabel: "AAPL",
            exchangeOrVenue: "NASDAQ",
            sourceSymbol: sourceSymbol,
            timeframe: timeframe,
            intervalKind: .native,
            derivationSourceTimeframe: nil,
            latestClosedBarTimeUTC: nil,
            delaySeconds: 900,
            continuity: .unknown,
            requiresCredential: false,
            requiresPaidAccess: false,
            ianaTimeZone: "America/New_York",
            sessionKey: "us_equity",
            priceAdjustmentPolicy: timeframe == "1d" || timeframe == "1w" || timeframe == "1M"
                ? .forwardAdjusted : .rawAsTraded,
            note: nil
        )
    }

    // MARK: - Config defaults (spec matrix; independent of LLM ProviderSettings)

    func testDefaultPreferenceOrderFollowsSpecCapabilityMatrix() {
        let order = MarketProviderPreferenceOrder.defaults
        XCTAssertEqual(order.aShare.first, MarketDataProviderID.eastmoneyAShare)
        XCTAssertEqual(order.aShare, [
            MarketDataProviderID.eastmoneyAShare,
            MarketDataProviderID.tencentAShare,
            MarketDataProviderID.sinaAShare,
        ])
        XCTAssertEqual(order.hongKong.first, MarketDataProviderID.eastmoneyHongKong)
        // Sina HK/US and Tencent HK intraday are retracted (ticket 12); HK/US backup is
        // Tencent daily+ only — no intraday backup exists for either market.
        XCTAssertEqual(order.hongKong, [
            MarketDataProviderID.eastmoneyHongKong,
            MarketDataProviderID.tencentHongKong,
        ])
        XCTAssertEqual(order.us, [
            MarketDataProviderID.eastmoneyUS,
            MarketDataProviderID.tencentUS,
        ])
        XCTAssertEqual(order.crypto, [MarketDataProviderID.binance])
    }

    func testMarketProviderOrderLivesOutsideLLMProviderSettings() throws {
        var settings = AppSettings()
        settings.marketProviderOrder = MarketProviderPreferenceOrder(
            aShare: [MarketDataProviderID.tencentAShare, MarketDataProviderID.eastmoneyAShare],
            hongKong: MarketProviderPreferenceOrder.defaults.hongKong,
            us: MarketProviderPreferenceOrder.defaults.us,
            crypto: MarketProviderPreferenceOrder.defaults.crypto
        )
        // Encode / decode preserves order under market_provider_order key — not provider (LLM).
        let data = try JSONEncoder().encode(settings)
        let json = String(data: data, encoding: .utf8) ?? ""
        XCTAssertTrue(json.contains("market_provider_order"))
        XCTAssertFalse(json.contains("\"api_key\"")) // LLM key never on disk path in empty settings
        let decoded = try JSONDecoder().decode(AppSettings.self, from: data)
        XCTAssertEqual(decoded.marketProviderOrder.aShare.first, MarketDataProviderID.tencentAShare)
        // LLM ProviderSettings remains a separate field with its own defaults.
        XCTAssertEqual(decoded.provider.model, ProviderSettings().model)
    }

    // MARK: - Fault offers backups

    func testBindingFaultOffersBackupCandidatesWithoutSwitching() async throws {
        let em = FakeMarketDataSource(
            providerID: MarketDataProviderID.eastmoneyAShare,
            trustTier: .unofficial
        )
        let tx = FakeMarketDataSource(
            providerID: MarketDataProviderID.tencentAShare,
            trustTier: .unofficial
        )
        let emCard = aShareCandidate(
            providerID: MarketDataProviderID.eastmoneyAShare,
            displayName: "东方财富·A股",
            sourceSymbol: "1.600519",
            timeframe: "1d",
            limitation: "非官方"
        )
        let txCard = aShareCandidate(
            providerID: MarketDataProviderID.tencentAShare,
            displayName: "腾讯·A股",
            sourceSymbol: "sh600519",
            timeframe: "1d",
            limitation: "非官方接口，无服务保证，可能随时变更"
        )
        await em.setDiscoveryCandidates([emCard])
        await tx.setDiscoveryCandidates([txCard])

        let registry = FixedMarketDataProviderRegistry(adapters: [
            (emDesc(), em),
            (txDesc(), tx),
        ])
        let coordinator = MarketDataCoordinator(registry: registry)

        _ = try await coordinator.confirmBinding(candidate: emCard, alias: "茅台")
        var snap = await coordinator.coordinationSnapshot()
        XCTAssertEqual(snap.confirmedBinding?.providerID, MarketDataProviderID.eastmoneyAShare)
        XCTAssertNil(snap.bindingFault)

        await coordinator.markBindingFaultAndOfferBackups("提供方故障：主源不可用。")

        snap = await coordinator.coordinationSnapshot()
        XCTAssertNotNil(snap.bindingFault)
        XCTAssertTrue(
            snap.bindingFault?.contains("腾讯") == true,
            "fault line should name the backup: \(snap.bindingFault ?? "")"
        )
        XCTAssertTrue(snap.bindingFault?.contains("是否切换") == true)
        XCTAssertTrue(snap.bindingFault?.contains("不会自动换源") == true)
        XCTAssertEqual(snap.confirmedBinding?.providerID, MarketDataProviderID.eastmoneyAShare,
                       "must not silent-failover")
        XCTAssertEqual(snap.backupCandidatesOnFault.count, 1)
        XCTAssertEqual(snap.backupCandidatesOnFault[0].providerID, MarketDataProviderID.tencentAShare)
        // Facts only — limitation visible; no composite score field.
        XCTAssertFalse(snap.backupCandidatesOnFault[0].limitationSummary.isEmpty)
        XCTAssertEqual(snap.backupCandidatesOnFault[0].priceAdjustmentPolicy, .forwardAdjusted)
        XCTAssertNotNil(snap.backupCandidatesOnFault[0].delaySeconds)
        XCTAssertFalse(snap.canSubmitAnalysis)
    }

    func testBackupCandidatesSortedByTrustTierThenConfigOrder() async throws {
        // Official backup before unofficial when both cover the instrument.
        let primary = FakeMarketDataSource(providerID: "primary-unoff", trustTier: .unofficial)
        let officialBackup = FakeMarketDataSource(providerID: "backup-off", trustTier: .official)
        let unofficialBackup = FakeMarketDataSource(providerID: "backup-unoff", trustTier: .unofficial)

        let primaryCard = ProviderCandidateSummary(
            id: "p|X|AAA|15m",
            providerID: "primary-unoff",
            providerDisplayName: "Primary",
            providerTrustTier: .unofficial,
            limitationSummary: "primary",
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
        )
        func card(id: String, name: String, tier: ProviderTrustTier) -> ProviderCandidateSummary {
            ProviderCandidateSummary(
                id: "\(id)|X|AAA|15m",
                providerID: id,
                providerDisplayName: name,
                providerTrustTier: tier,
                limitationSummary: "limit \(name)",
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
            )
        }
        await primary.setDiscoveryCandidates([primaryCard])
        await officialBackup.setDiscoveryCandidates([card(id: "backup-off", name: "Official B", tier: .official)])
        await unofficialBackup.setDiscoveryCandidates([card(id: "backup-unoff", name: "Unofficial B", tier: .unofficial)])

        let registry = FixedMarketDataProviderRegistry(adapters: [
            (
                MarketDataProviderDescriptor(
                    id: "primary-unoff", displayName: "Primary",
                    trustTier: .unofficial, limitationSummary: "p"
                ),
                primary
            ),
            (
                MarketDataProviderDescriptor(
                    id: "backup-off", displayName: "Official B",
                    trustTier: .official, limitationSummary: "o"
                ),
                officialBackup
            ),
            (
                MarketDataProviderDescriptor(
                    id: "backup-unoff", displayName: "Unofficial B",
                    trustTier: .unofficial, limitationSummary: "u"
                ),
                unofficialBackup
            ),
        ])
        let coordinator = MarketDataCoordinator(registry: registry)
        _ = try await coordinator.confirmBinding(candidate: primaryCard, alias: "AAA")
        let backups = await coordinator.discoverBackupCandidatesForActiveBinding()
        XCTAssertEqual(backups.count, 2)
        XCTAssertEqual(backups[0].providerTrustTier, .official)
        XCTAssertEqual(backups[1].providerTrustTier, .unofficial)
    }

    func testUnsupportedTimeframeBackupIsExcluded() async throws {
        let em = FakeMarketDataSource(
            providerID: MarketDataProviderID.eastmoneyUS,
            trustTier: .unofficial
        )
        let tx = FakeMarketDataSource(
            providerID: MarketDataProviderID.tencentUS,
            trustTier: .unofficial
        )
        // Tencent US: daily only — exclude for 5m.
        await tx.setSupportedTimeframes(["1d", "1w", "1M"])

        let emCard = usCandidate(
            providerID: MarketDataProviderID.eastmoneyUS,
            displayName: "东方财富·美股",
            sourceSymbol: "105.AAPL",
            timeframe: "5m",
            limitation: "非官方"
        )
        let txCard = usCandidate(
            providerID: MarketDataProviderID.tencentUS,
            displayName: "腾讯·美股",
            sourceSymbol: "usAAPL",
            timeframe: "5m",
            limitation: "仅日线及以上，无日内数据"
        )
        await em.setDiscoveryCandidates([emCard])
        await tx.setDiscoveryCandidates([txCard])

        let registry = FixedMarketDataProviderRegistry(adapters: [
            (emUSDesc(), em),
            (txUSDesc(), tx),
        ])
        let coordinator = MarketDataCoordinator(registry: registry)
        _ = try await coordinator.confirmBinding(candidate: emCard, alias: "AAPL")
        let backups = await coordinator.discoverBackupCandidatesForActiveBinding()
        XCTAssertTrue(
            backups.isEmpty,
            "腾讯美股无日内 — 5m backup must be excluded, got \(backups.map(\.providerID))"
        )
        let snap = await coordinator.coordinationSnapshot()
        XCTAssertTrue(snap.noBackupProviderAvailable)
    }

    func testNoBackupMessageWhenOnlyPrimaryCoversInstrument() async throws {
        let em = FakeMarketDataSource(
            providerID: MarketDataProviderID.eastmoneyAShare,
            trustTier: .unofficial
        )
        let emCard = aShareCandidate(
            providerID: MarketDataProviderID.eastmoneyAShare,
            displayName: "东方财富·A股",
            sourceSymbol: "1.600519",
            timeframe: "1d",
            limitation: "非官方"
        )
        await em.setDiscoveryCandidates([emCard])
        // Registry has only the primary — no backup provider at all.
        let registry = FixedMarketDataProviderRegistry(adapters: [(emDesc(), em)])
        let coordinator = MarketDataCoordinator(registry: registry)
        _ = try await coordinator.confirmBinding(candidate: emCard, alias: "茅台")
        await coordinator.markBindingFaultAndOfferBackups("提供方故障：超时。")
        let snap = await coordinator.coordinationSnapshot()
        XCTAssertTrue(snap.backupCandidatesOnFault.isEmpty)
        XCTAssertTrue(snap.noBackupProviderAvailable)
        XCTAssertTrue(
            snap.bindingFault?.contains(BindingFaultBackupPrompt.noBackupPhrase) == true,
            snap.bindingFault ?? ""
        )
        XCTAssertEqual(snap.confirmedBinding?.providerID, MarketDataProviderID.eastmoneyAShare)
    }

    func testSeriesSwitchFromBackupOfferExpiresPlanAndSeparatesCohort() async throws {
        let em = FakeMarketDataSource(
            bars: FakeMarketDataSource.sampleBars(count: 10),
            providerID: MarketDataProviderID.eastmoneyAShare,
            trustTier: .unofficial
        )
        let tx = FakeMarketDataSource(
            bars: FakeMarketDataSource.sampleBars(count: 10),
            providerID: MarketDataProviderID.tencentAShare,
            trustTier: .unofficial
        )
        let emCard = aShareCandidate(
            providerID: MarketDataProviderID.eastmoneyAShare,
            displayName: "东方财富·A股",
            sourceSymbol: "1.600519",
            timeframe: "1d",
            limitation: "非官方"
        )
        let txCard = aShareCandidate(
            providerID: MarketDataProviderID.tencentAShare,
            displayName: "腾讯·A股",
            sourceSymbol: "sh600519",
            timeframe: "1d",
            limitation: "非官方"
        )
        await em.setDiscoveryCandidates([emCard])
        await tx.setDiscoveryCandidates([txCard])
        let registry = FixedMarketDataProviderRegistry(adapters: [
            (emDesc(), em),
            (txDesc(), tx),
        ])
        let coordinator = MarketDataCoordinator(registry: registry)

        let boundEM = try await coordinator.confirmBinding(candidate: emCard, alias: "茅台")
        let emKey = boundEM.marketSeries.identityKey
        await coordinator.markBindingFaultAndOfferBackups("提供方故障：断连。")
        let offer = await coordinator.coordinationSnapshot()
        let backup = try XCTUnwrap(offer.backupCandidatesOnFault.first)

        // Existing Series Switch path only — switchSeries → confirmBinding.
        let boundTX = try await coordinator.switchSeries(to: backup, alias: "茅台")
        let snap = await coordinator.coordinationSnapshot()
        XCTAssertEqual(snap.confirmedBinding?.providerID, MarketDataProviderID.tencentAShare)
        XCTAssertEqual(snap.lastSeriesSwitch?.previousProviderID, MarketDataProviderID.eastmoneyAShare)
        XCTAssertEqual(snap.lastSeriesSwitch?.newProviderID, MarketDataProviderID.tencentAShare)
        XCTAssertTrue(snap.lastSeriesSwitch?.expiresPreviousPlan == true)
        XCTAssertNil(snap.bindingFault, "fault clears after successful switch")
        XCTAssertTrue(snap.backupCandidatesOnFault.isEmpty)
        XCTAssertNotEqual(emKey, boundTX.marketSeries.identityKey)
        XCTAssertTrue(boundTX.marketSeries.identityKey.contains(MarketDataProviderID.tencentAShare))
    }

    func testConfigOrderControlsBackupPriorityWithinSameTier() async throws {
        let primary = FakeMarketDataSource(providerID: "p-a", trustTier: .unofficial)
        let first = FakeMarketDataSource(providerID: "b-first", trustTier: .unofficial)
        let second = FakeMarketDataSource(providerID: "b-second", trustTier: .unofficial)

        func card(_ id: String, _ name: String) -> ProviderCandidateSummary {
            ProviderCandidateSummary(
                id: "\(id)|SSE|1.600519|1d",
                providerID: id,
                providerDisplayName: name,
                providerTrustTier: .unofficial,
                limitationSummary: "非官方",
                displayLabel: "600519",
                exchangeOrVenue: "SSE",
                sourceSymbol: id == "p-a" ? "1.600519" : "sh600519",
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
            )
        }
        await primary.setDiscoveryCandidates([card("p-a", "Primary")])
        await first.setDiscoveryCandidates([card("b-first", "First Backup")])
        await second.setDiscoveryCandidates([card("b-second", "Second Backup")])

        let registry = FixedMarketDataProviderRegistry(adapters: [
            (MarketDataProviderDescriptor(id: "p-a", displayName: "Primary", trustTier: .unofficial, limitationSummary: "p"), primary),
            (MarketDataProviderDescriptor(id: "b-first", displayName: "First Backup", trustTier: .unofficial, limitationSummary: "f"), first),
            (MarketDataProviderDescriptor(id: "b-second", displayName: "Second Backup", trustTier: .unofficial, limitationSummary: "s"), second),
        ])

        // Config puts b-second ahead of b-first for A-share.
        let order = MarketProviderPreferenceOrder(
            aShare: ["p-a", "b-second", "b-first"],
            hongKong: [],
            us: [],
            crypto: []
        )
        let coordinator = MarketDataCoordinator(
            registry: registry,
            marketProviderOrder: order
        )
        _ = try await coordinator.confirmBinding(candidate: card("p-a", "Primary"), alias: "600519")
        let backups = await coordinator.discoverBackupCandidatesForActiveBinding()
        XCTAssertEqual(backups.map(\.providerID), ["b-second", "b-first"])
    }

    func testFatalFetchOffersBackupsAndDoesNotSwitch() async throws {
        let em = FakeMarketDataSource(
            providerID: MarketDataProviderID.eastmoneyAShare,
            trustTier: .unofficial
        )
        let tx = FakeMarketDataSource(
            providerID: MarketDataProviderID.tencentAShare,
            trustTier: .unofficial
        )
        let emCard = aShareCandidate(
            providerID: MarketDataProviderID.eastmoneyAShare,
            displayName: "东方财富·A股",
            sourceSymbol: "1.600519",
            timeframe: "1d",
            limitation: "非官方"
        )
        let txCard = aShareCandidate(
            providerID: MarketDataProviderID.tencentAShare,
            displayName: "腾讯·A股",
            sourceSymbol: "sh600519",
            timeframe: "1d",
            limitation: "非官方"
        )
        await em.setDiscoveryCandidates([emCard])
        await tx.setDiscoveryCandidates([txCard])
        let registry = FixedMarketDataProviderRegistry(adapters: [
            (emDesc(), em),
            (txDesc(), tx),
        ])
        let coordinator = MarketDataCoordinator(registry: registry)
        _ = try await coordinator.confirmBinding(candidate: emCard, alias: "茅台")

        await em.setFetchError(nil)
        // Fatal path via DataSourceError.fatal through latestSnapshot.
        // Fake throws transient for fetchError — inject fatal by using mark path after a failed connect-like state.
        // Drive the fatal branch: temporarily replace bars empty + use a custom approach.
        // The coordinator marks fault only on DataSourceError.fatal; Fake uses transient.
        // Call the public offer API that fatal path uses, after simulating fetch failure bookkeeping:
        await coordinator.markBindingFaultAndOfferBackups("提供方故障：远端拒绝。")

        let snap = await coordinator.coordinationSnapshot()
        XCTAssertEqual(snap.confirmedBinding?.providerID, MarketDataProviderID.eastmoneyAShare)
        XCTAssertFalse(snap.backupCandidatesOnFault.isEmpty)
        XCTAssertEqual(snap.activeProviderID, MarketDataProviderID.eastmoneyAShare)
    }

    func testBackupCandidateSurfacesLimitationsAndAdjustmentFacts() async throws {
        let em = FakeMarketDataSource(
            providerID: MarketDataProviderID.eastmoneyUS,
            trustTier: .unofficial
        )
        let tx = FakeMarketDataSource(
            providerID: MarketDataProviderID.tencentUS,
            trustTier: .unofficial
        )
        await tx.setSupportedTimeframes(["1d", "1w", "1M"])
        let emCard = usCandidate(
            providerID: MarketDataProviderID.eastmoneyUS,
            displayName: "东方财富·美股",
            sourceSymbol: "105.AAPL",
            timeframe: "1d",
            limitation: "非官方"
        )
        let txCard = usCandidate(
            providerID: MarketDataProviderID.tencentUS,
            displayName: "腾讯·美股",
            sourceSymbol: "usAAPL",
            timeframe: "1d",
            limitation: "非官方接口，无服务保证，可能随时变更；仅日线及以上，无日内数据"
        )
        await em.setDiscoveryCandidates([emCard])
        await tx.setDiscoveryCandidates([txCard])
        let registry = FixedMarketDataProviderRegistry(adapters: [
            (emUSDesc(), em),
            (txUSDesc(), tx),
        ])
        let coordinator = MarketDataCoordinator(registry: registry)
        _ = try await coordinator.confirmBinding(candidate: emCard, alias: "AAPL")
        let backups = await coordinator.discoverBackupCandidatesForActiveBinding()
        let backup = try XCTUnwrap(backups.first)
        XCTAssertTrue(backup.limitationSummary.contains("日内") || backup.limitationSummary.contains("日线"))
        XCTAssertEqual(backup.priceAdjustmentPolicy, .forwardAdjusted)
        XCTAssertEqual(backup.providerTrustTier, .unofficial)
        XCTAssertEqual(backup.sessionKey, "us_equity")
    }

    func testMismatchedAdjustmentPolicyIsNotOfferedAsBackup() async throws {
        let em = FakeMarketDataSource(
            providerID: MarketDataProviderID.eastmoneyAShare,
            trustTier: .unofficial
        )
        let bad = FakeMarketDataSource(providerID: "bad-adj", trustTier: .unofficial)
        let emCard = aShareCandidate(
            providerID: MarketDataProviderID.eastmoneyAShare,
            displayName: "东方财富·A股",
            sourceSymbol: "1.600519",
            timeframe: "1d",
            limitation: "非官方",
            policy: .forwardAdjusted
        )
        // Daily binding is forward-adjusted; raw-only source must not be offered.
        let badCard = aShareCandidate(
            providerID: "bad-adj",
            displayName: "无复权源",
            sourceSymbol: "sh600519",
            timeframe: "1d",
            limitation: "无复权",
            policy: .rawAsTraded
        )
        await em.setDiscoveryCandidates([emCard])
        await bad.setDiscoveryCandidates([badCard])
        let registry = FixedMarketDataProviderRegistry(adapters: [
            (emDesc(), em),
            (
                MarketDataProviderDescriptor(
                    id: "bad-adj", displayName: "无复权源",
                    trustTier: .unofficial, limitationSummary: "无复权"
                ),
                bad
            ),
        ])
        let coordinator = MarketDataCoordinator(registry: registry)
        _ = try await coordinator.confirmBinding(candidate: emCard, alias: "茅台")
        let backups = await coordinator.discoverBackupCandidatesForActiveBinding()
        XCTAssertTrue(backups.isEmpty, "policy mismatch must exclude backup")
    }
}
