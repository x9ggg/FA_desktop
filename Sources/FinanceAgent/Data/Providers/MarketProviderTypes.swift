import Foundation

// MARK: - Provider portfolio identifiers (ADR-0054)

extension MarketDataProviderID {
    static let binance = "binance"
    /// 东方财富 market-scoped descriptors (one vendor actor type; A-share / HK / US).
    static let eastmoneyAShare = "eastmoney-a-share"
    static let eastmoneyHongKong = "eastmoney-hong-kong"
    static let eastmoneyUS = "eastmoney-us"
    /// 腾讯财经 market-scoped descriptors (backup; one vendor actor type; A-share / HK / US).
    static let tencentAShare = "tencent-a-share"
    static let tencentHongKong = "tencent-hong-kong"
    static let tencentUS = "tencent-us"
    /// 新浪财经 descriptor (A-share only; intraday raw, no adjustment). HK/US retracted by
    /// ticket 12 — Sina's kline endpoint is A-share-specific and has no HK/US equivalent.
    static let sinaAShare = "sina-a-share"
    // tradingViewCompat already defined in MarketDataCoordination.swift
}

/// Ordered Initial Provider Portfolio descriptors (Official first, then Unofficial).
/// Credential-free portfolio only (ADR-0054): Binance + Eastmoney/Tencent/Sina A/HK/US + TradingView.
/// Within the same trust tier, portfolio order is stable secondary sort (primary before backup).
enum InitialProviderPortfolio {
    static let all: [MarketDataProviderDescriptor] = [
        MarketDataProviderDescriptor(
            id: MarketDataProviderID.binance,
            displayName: "Binance",
            trustTier: .official,
            limitationSummary: "官方加密货币交易所现货行情接口；公开 K 线无需 Key，仅覆盖 Binance 交易对"
        ),
        MarketDataProviderDescriptor(
            id: MarketDataProviderID.eastmoneyAShare,
            displayName: "东方财富·A股",
            trustTier: .unofficial,
            limitationSummary: "非官方接口，无服务保证，可能随时变更"
        ),
        MarketDataProviderDescriptor(
            id: MarketDataProviderID.eastmoneyHongKong,
            displayName: "东方财富·港股",
            trustTier: .unofficial,
            limitationSummary: "非官方接口，无服务保证，可能随时变更"
        ),
        MarketDataProviderDescriptor(
            id: MarketDataProviderID.eastmoneyUS,
            displayName: "东方财富·美股",
            trustTier: .unofficial,
            limitationSummary: "非官方接口，无服务保证，可能随时变更"
        ),
        MarketDataProviderDescriptor(
            id: MarketDataProviderID.tencentAShare,
            displayName: "腾讯·A股",
            trustTier: .unofficial,
            limitationSummary: "非官方接口，无服务保证，可能随时变更"
        ),
        MarketDataProviderDescriptor(
            id: MarketDataProviderID.tencentHongKong,
            displayName: "腾讯·港股",
            trustTier: .unofficial,
            limitationSummary: "非官方接口，无服务保证，可能随时变更；仅日线及以上，无日内数据"
        ),
        MarketDataProviderDescriptor(
            id: MarketDataProviderID.tencentUS,
            displayName: "腾讯·美股",
            trustTier: .unofficial,
            limitationSummary: "非官方接口，无服务保证，可能随时变更；仅日线及以上，无日内数据"
        ),
        MarketDataProviderDescriptor(
            id: MarketDataProviderID.sinaAShare,
            displayName: "新浪财经·A股",
            trustTier: .unofficial,
            limitationSummary: "非官方接口，无服务保证，可能随时变更；无复权，仅适用于日内周期"
        ),
        MarketDataProviderDescriptor(
            id: MarketDataProviderID.tradingViewCompat,
            displayName: "TradingView 兼容源",
            trustTier: .unofficial,
            limitationSummary: "非官方兼容接入，存在中断与授权风险，不提供服务保证"
        ),
    ]

    static func descriptor(id: String) -> MarketDataProviderDescriptor? {
        all.first { $0.id == id }
    }

    /// Sort Official → Community → Unofficial; stable within tier by portfolio order.
    static func sortByTrustTier(_ items: [MarketDataProviderDescriptor]) -> [MarketDataProviderDescriptor] {
        let rank: [ProviderTrustTier: Int] = [.official: 0, .community: 1, .unofficial: 2]
        let order = Dictionary(uniqueKeysWithValues: all.enumerated().map { ($0.element.id, $0.offset) })
        return items.sorted { a, b in
            let ra = rank[a.trustTier] ?? 9
            let rb = rank[b.trustTier] ?? 9
            if ra != rb { return ra < rb }
            return (order[a.id] ?? 99) < (order[b.id] ?? 99)
        }
    }
}

// MARK: - Interval kind & continuity (Provider Candidate Summary facts)

enum MarketIntervalKind: String, Sendable, Equatable, Codable {
    case native
    case derived

    var displayName: String {
        switch self {
        case .native: return "原生周期"
        case .derived: return "合成周期"
        }
    }
}

enum ContinuityStatus: String, Sendable, Equatable, Codable {
    case continuous
    case gapsPresent = "gaps_present"
    case unknown

    var displayName: String {
        switch self {
        case .continuous: return "连续"
        case .gapsPresent: return "存在缺口"
        case .unknown: return "未知"
        }
    }
}

// MARK: - Provider Candidate Summary (ADR-0051)

/// Compact selection card with factual fields only — no composite score.
struct ProviderCandidateSummary: Sendable, Equatable, Identifiable {
    var id: String
    var providerID: String
    var providerDisplayName: String
    var providerTrustTier: ProviderTrustTier
    var limitationSummary: String
    /// User-facing label for the candidate instrument (may include alias text for display).
    var displayLabel: String
    var exchangeOrVenue: String
    var sourceSymbol: String
    var timeframe: String
    var intervalKind: MarketIntervalKind
    /// Source interval when derived; nil for native.
    var derivationSourceTimeframe: String?
    /// Latest closed-bar open time as UTC epoch seconds; nil if unknown without a fetch.
    var latestClosedBarTimeUTC: Date?
    /// Delay from now to latest closed bar in seconds; nil if unknown.
    var delaySeconds: TimeInterval?
    var continuity: ContinuityStatus
    var requiresCredential: Bool
    var requiresPaidAccess: Bool
    /// IANA timezone for Market Display Time.
    var ianaTimeZone: String
    var sessionKey: String
    var priceAdjustmentPolicy: PriceAdjustmentPolicy
    /// Optional note (e.g. search relevance); never a ranking score.
    var note: String?

    /// Sort Official → Community → Unofficial; no best-source badge.
    /// Within a trust tier, market primary/backup preference order (config) wins over portfolio order.
    static func sortForDisplay(
        _ items: [ProviderCandidateSummary],
        preferenceOrder: MarketProviderPreferenceOrder = .defaults,
        segment: MarketSegmentKey? = nil
    ) -> [ProviderCandidateSummary] {
        let rank: [ProviderTrustTier: Int] = [.official: 0, .community: 1, .unofficial: 2]
        let portfolioOrder = Dictionary(
            uniqueKeysWithValues: InitialProviderPortfolio.all.enumerated().map { ($0.element.id, $0.offset) }
        )
        return items.sorted { a, b in
            let ra = rank[a.providerTrustTier] ?? 9
            let rb = rank[b.providerTrustTier] ?? 9
            if ra != rb { return ra < rb }
            // Config-driven primary/backup order (ticket 08 / 10); not a composite score.
            let inferredA = segment ?? MarketSegmentKey.infer(
                sessionKey: a.sessionKey, providerID: a.providerID
            )
            let inferredB = segment ?? MarketSegmentKey.infer(
                sessionKey: b.sessionKey, providerID: b.providerID
            )
            let pa = preferenceOrder.preferenceRank(providerID: a.providerID, segment: inferredA)
            let pb = preferenceOrder.preferenceRank(providerID: b.providerID, segment: inferredB)
            if pa != pb { return pa < pb }
            let oa = portfolioOrder[a.providerID] ?? 99
            let ob = portfolioOrder[b.providerID] ?? 99
            if oa != ob { return oa < ob }
            return a.sourceSymbol < b.sourceSymbol
        }
    }

    func asCandidateRef() -> MarketSeriesCandidateRef {
        MarketSeriesCandidateRef(
            id: id,
            providerID: providerID,
            providerTrustTier: providerTrustTier,
            displayLabel: displayLabel,
            exchange: exchangeOrVenue,
            sourceSymbol: sourceSymbol,
            timeframe: timeframe
        )
    }

    func asStoredBinding(alias: String) -> StoredSeriesBinding {
        StoredSeriesBinding(
            alias: alias,
            timeframe: timeframe,
            providerID: providerID,
            providerTrustTier: providerTrustTier,
            exchange: exchangeOrVenue,
            sourceSymbol: sourceSymbol,
            ianaTimeZone: ianaTimeZone,
            sessionKey: sessionKey,
            priceAdjustmentPolicy: priceAdjustmentPolicy
        )
    }
}

// MARK: - Confirmed Series Binding (runtime)

/// User-confirmed single-provider Market Series identity for subsequent snapshots.
struct ConfirmedSeriesBinding: Sendable, Equatable {
    var alias: String
    var timeframe: String
    var providerID: String
    var providerTrustTier: ProviderTrustTier
    var exchangeOrVenue: String
    var sourceSymbol: String
    var session: MarketSessionRules
    var priceAdjustmentPolicy: PriceAdjustmentPolicy
    var confirmedAtUTC: Date

    var marketSeries: MarketSeries {
        makeMarketSeries(
            providerID: providerID,
            exchangeOrVenue: exchangeOrVenue,
            sourceSymbol: sourceSymbol,
            timeframe: timeframe,
            priceAdjustmentPolicy: priceAdjustmentPolicy,
            session: session
        )
    }

    var displaySummary: String {
        let tier = providerTrustTier.displayName
        return "\(sourceSymbol) @ \(providerDisplayName) [\(tier)] · \(timeframe)"
    }

    var providerDisplayName: String {
        InitialProviderPortfolio.descriptor(id: providerID)?.displayName ?? providerID
    }

    func asStored() -> StoredSeriesBinding {
        StoredSeriesBinding(
            alias: alias,
            timeframe: timeframe,
            providerID: providerID,
            providerTrustTier: providerTrustTier,
            exchange: exchangeOrVenue,
            sourceSymbol: sourceSymbol,
            ianaTimeZone: session.ianaTimeZone,
            sessionKey: session.sessionKey,
            priceAdjustmentPolicy: priceAdjustmentPolicy
        )
    }

    static func from(stored: StoredSeriesBinding, confirmedAtUTC: Date = Date()) -> ConfirmedSeriesBinding {
        ConfirmedSeriesBinding(
            alias: stored.alias,
            timeframe: stored.timeframe,
            providerID: stored.providerID,
            providerTrustTier: stored.providerTrustTier,
            exchangeOrVenue: stored.exchange,
            sourceSymbol: stored.sourceSymbol,
            session: MarketSessionRules(sessionKey: stored.sessionKey, ianaTimeZone: stored.ianaTimeZone),
            priceAdjustmentPolicy: stored.priceAdjustmentPolicy,
            confirmedAtUTC: confirmedAtUTC
        )
    }

    static func from(candidate: ProviderCandidateSummary, alias: String, confirmedAtUTC: Date = Date()) -> ConfirmedSeriesBinding {
        ConfirmedSeriesBinding(
            alias: alias,
            timeframe: candidate.timeframe,
            providerID: candidate.providerID,
            providerTrustTier: candidate.providerTrustTier,
            exchangeOrVenue: candidate.exchangeOrVenue,
            sourceSymbol: candidate.sourceSymbol,
            session: MarketSessionRules(sessionKey: candidate.sessionKey, ianaTimeZone: candidate.ianaTimeZone),
            priceAdjustmentPolicy: candidate.priceAdjustmentPolicy,
            confirmedAtUTC: confirmedAtUTC
        )
    }
}

// MARK: - Provider Rate-Limit Pause (ADR-0052 / ADR-0055)

struct ProviderRateLimitPause: Sendable, Equatable {
    var providerID: String
    var reason: String
    /// Known recovery instant (UTC); nil if wait metadata is unknown.
    var recoveryTimeUTC: Date?
    var pausedAtUTC: Date
    /// True when pause was inferred from transport signals (ADR-0055), not provider-reported quota.
    var isInferred: Bool
    /// Local fixed backoff applied for this pause (seconds), when known.
    var localBackoffSeconds: TimeInterval?

    init(
        providerID: String,
        reason: String,
        recoveryTimeUTC: Date?,
        pausedAtUTC: Date,
        isInferred: Bool = false,
        localBackoffSeconds: TimeInterval? = nil
    ) {
        self.providerID = providerID
        self.reason = reason
        self.recoveryTimeUTC = recoveryTimeUTC
        self.pausedAtUTC = pausedAtUTC
        self.isInferred = isInferred
        self.localBackoffSeconds = localBackoffSeconds
    }

    func isActive(at now: Date) -> Bool {
        guard let recovery = recoveryTimeUTC else { return true }
        return now < recovery
    }

    func remainingWaitSeconds(at now: Date) -> TimeInterval? {
        guard let recovery = recoveryTimeUTC else { return nil }
        return max(0, recovery.timeIntervalSince(now))
    }

    func displayLine(at now: Date = Date()) -> String {
        let head = isInferred ? "推断限流暂停" : "限流暂停"
        var parts: [String] = ["\(head) \(providerID)：\(reason)"]
        if let remaining = remainingWaitSeconds(at: now), remaining > 0 {
            parts.append("本地退避剩余约 \(Int(remaining.rounded(.up)))s")
        }
        if let recovery = recoveryTimeUTC {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime]
            parts.append("预计恢复 \(formatter.string(from: recovery))")
        }
        return parts.joined(separator: " · ")
    }

    /// Convenience for call sites that still read a property (wall-clock "now").
    var displayLine: String { displayLine(at: Date()) }
}

// MARK: - Series Switch event (observable)

struct SeriesSwitchEvent: Sendable, Equatable {
    var previousProviderID: String?
    var newProviderID: String
    var alias: String
    var timeframe: String
    var switchedAtUTC: Date
    /// Plan expiry signal for the workbench (old Reference Trading Plan must not stay current).
    var expiresPreviousPlan: Bool
}

// MARK: - Discoverable provider seam

/// Optional discovery capability behind the coordination layer.
protocol MarketSeriesDiscovering: Sendable {
    /// Return factual candidates for a user query; never auto-bind.
    func discoverCandidates(query: String, timeframe: String) async throws -> [ProviderCandidateSummary]
}

/// Credential requirement metadata for a provider.
/// Current portfolio is credential-free (ADR-0054); enum retained for future paid sources.
enum ProviderCredentialRequirement: Sendable, Equatable {
    case none
    case required
    case optional
}

extension MarketDataProviderDescriptor {
    var credentialRequirement: ProviderCredentialRequirement {
        // ADR-0054: all admitted providers are credential-free.
        .none
    }

    var requiresCredential: Bool {
        credentialRequirement == .required
    }
}
