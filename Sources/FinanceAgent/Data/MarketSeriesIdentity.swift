import Foundation

// MARK: - Price Adjustment Policy (ADR-0050)

/// Immutable price treatment attached to a Market Series.
enum PriceAdjustmentPolicy: String, Sendable, Equatable, Codable, CaseIterable {
    /// Raw as-traded prices (default for equity intraday).
    case rawAsTraded = "raw_as_traded"
    /// Forward-adjusted history anchored to the latest market price (default for equity daily+).
    case forwardAdjusted = "forward_adjusted"

    var displayName: String {
        switch self {
        case .rawAsTraded: return "原始成交价"
        case .forwardAdjusted: return "前复权"
        }
    }
}

/// Asset class hint used only to choose default Price Adjustment Policy.
/// Non-equity series default to raw as-traded on every timeframe.
enum MarketAssetClassHint: String, Sendable, Equatable, Codable {
    case equity
    case forex
    case crypto
    case commodity
    case other
}

/// Default Price Adjustment Policy for a Market Series (ADR-0050).
/// Equity intraday → raw; equity daily and higher → forward-adjusted; other asset classes → raw.
func defaultPriceAdjustmentPolicy(
    timeframe: String,
    assetClass: MarketAssetClassHint = .equity
) -> PriceAdjustmentPolicy {
    guard assetClass == .equity else { return .rawAsTraded }
    return isIntradayTimeframe(timeframe) ? .rawAsTraded : .forwardAdjusted
}

/// True for fixed-duration intraday intervals (minutes / hours). Daily and higher are not intraday.
func isIntradayTimeframe(_ timeframe: String) -> Bool {
    let tf = timeframe.trimmingCharacters(in: .whitespaces)
    if tf.isEmpty { return false }
    if isMonthlyTimeframe(tf) { return false }
    guard let seconds = timeframeToSeconds(tf) else { return false }
    return seconds < 86_400
}

// MARK: - Capture delay presentation (ADR-0057)

/// Pure helpers for visible capture-delay facts on Provider Candidate Summary cards and audit trails.
/// Delay is never a binding or plan-generation gate — only a visible, post-hoc attribution field.
enum CaptureDelayPresentation {
    /// True when a known delay exceeds one full bar period of the series timeframe.
    /// Unknown delay (nil) never triggers a warning.
    static func exceedsOneBarPeriod(delaySeconds: TimeInterval?, timeframe: String) -> Bool {
        guard let delay = delaySeconds, delay > 0 else { return false }
        guard let barSec = timeframeToSeconds(timeframe), barSec > 0 else { return false }
        return delay > TimeInterval(barSec)
    }

    /// Compact human label for candidate cards / strips. nil → "未知" (never "0s" as unknown).
    static func label(delaySeconds: TimeInterval?) -> String {
        guard let d = delaySeconds else { return "未知" }
        if d < 60 { return String(format: "%.0fs", d) }
        if d < 3600 { return String(format: "%.0fm", d / 60) }
        return String(format: "%.1fh", d / 3600)
    }
}

// MARK: - Market Instrument & Series

/// Resolved tradable identity: provider + exchange/venue + source symbol.
/// User-facing aliases never serve as this identity.
struct MarketInstrument: Sendable, Equatable, Codable, Hashable {
    var providerID: String
    var exchangeOrVenue: String
    var sourceSymbol: String

    /// Stable machine identity (not a display label).
    var identityKey: String {
        "\(providerID)|\(exchangeOrVenue.uppercased())|\(sourceSymbol.uppercased())"
    }

    var displayLabel: String {
        if exchangeOrVenue.isEmpty { return sourceSymbol }
        return "\(exchangeOrVenue):\(sourceSymbol)"
    }
}

/// Session / calendar rules bound into a Market Series.
struct MarketSessionRules: Sendable, Equatable, Codable, Hashable {
    /// Calendar / session key understood by `TradingCalendarProviding` (e.g. `crypto_24x7`, `us_equity`).
    var sessionKey: String
    /// IANA timezone for Market Display Time (e.g. `America/New_York`). Never unzoned wall time.
    var ianaTimeZone: String

    static let unknownUTC = MarketSessionRules(sessionKey: "unknown", ianaTimeZone: "UTC")
}

/// Versioned same-provider aggregation provenance for a Derived Market Series (ADR-0049).
struct MarketSeriesDerivation: Sendable, Equatable, Codable, Hashable {
    var sourceTimeframe: String
    var ruleVersion: String

    static let currentRuleVersion = "interval-derivation-v1"
}

/// Exact data series selected by instrument, timeframe, session rules, and adjustment policy.
struct MarketSeries: Sendable, Equatable, Codable, Hashable {
    var instrument: MarketInstrument
    var timeframe: String
    var session: MarketSessionRules
    var priceAdjustmentPolicy: PriceAdjustmentPolicy
    /// Non-nil when this series is aggregated from a lower native interval of the same provider.
    var derivation: MarketSeriesDerivation?

    var isDerived: Bool { derivation != nil }

    /// Canonical series identity for provenance and cohort separation.
    var identityKey: String {
        var parts = [
            instrument.identityKey,
            timeframe,
            session.sessionKey,
            session.ianaTimeZone,
            priceAdjustmentPolicy.rawValue,
        ]
        if let derivation {
            parts.append("derived:\(derivation.sourceTimeframe)@\(derivation.ruleVersion)")
        }
        return parts.joined(separator: "|")
    }

    var displaySummary: String {
        var s = "\(instrument.displayLabel) \(timeframe)"
        s += " · \(priceAdjustmentPolicy.displayName)"
        s += " · \(session.ianaTimeZone)"
        if let derivation {
            s += " · 派生自 \(derivation.sourceTimeframe) (\(derivation.ruleVersion))"
        }
        return s
    }
}

// MARK: - Snapshot Provenance & Analysis Snapshot (ADR-0053)

/// Adapter version stamp included in Snapshot Provenance (not a raw-response hash).
enum MarketDataAdapterVersion {
    /// Transitional coordination-layer stamp for this release train.
    static let current = "market-data-coord-v1"
}

/// Minimum evidence stored with an analysis JSON: identity + exact normalized closed bars.
/// Never stores raw provider responses or response hashes.
/// Capture delay and adjustment epoch are optional (ADR-0058); missing keys decode as nil
/// so historical Analysis Trace files remain readable without rewrite (ADR-0025).
struct SnapshotProvenance: Sendable, Equatable, Codable {
    var providerID: String
    var providerTrustTier: ProviderTrustTier
    var instrument: MarketInstrument
    var timeframe: String
    var priceAdjustmentPolicy: PriceAdjustmentPolicy
    /// UTC request instant (seconds since epoch).
    var requestTimeUTC: Date
    var adapterVersion: String
    /// Optional derivation provenance when bars came from a Derived Market Series.
    var derivation: MarketSeriesDerivation?
    /// Wall-clock capture delay in seconds at fetch time. nil when unknown — never invent 0.
    var captureDelaySeconds: TimeInterval?
    /// Forward-adjustment epoch: calendar identity of the newest bar when a forward-adjusted
    /// series was captured. nil for raw series or when unknown — never invent a sentinel date.
    var adjustmentEpochUTC: Date?

    init(
        providerID: String,
        providerTrustTier: ProviderTrustTier,
        instrument: MarketInstrument,
        timeframe: String,
        priceAdjustmentPolicy: PriceAdjustmentPolicy,
        requestTimeUTC: Date,
        adapterVersion: String = MarketDataAdapterVersion.current,
        derivation: MarketSeriesDerivation? = nil,
        captureDelaySeconds: TimeInterval? = nil,
        adjustmentEpochUTC: Date? = nil
    ) {
        self.providerID = providerID
        self.providerTrustTier = providerTrustTier
        self.instrument = instrument
        self.timeframe = timeframe
        self.priceAdjustmentPolicy = priceAdjustmentPolicy
        self.requestTimeUTC = requestTimeUTC
        self.adapterVersion = adapterVersion
        self.derivation = derivation
        self.captureDelaySeconds = captureDelaySeconds
        self.adjustmentEpochUTC = adjustmentEpochUTC
    }

    /// Build from a fully resolved Market Series.
    static func from(
        series: MarketSeries,
        trustTier: ProviderTrustTier,
        requestTimeUTC: Date,
        adapterVersion: String = MarketDataAdapterVersion.current,
        captureDelaySeconds: TimeInterval? = nil,
        adjustmentEpochUTC: Date? = nil
    ) -> SnapshotProvenance {
        SnapshotProvenance(
            providerID: series.instrument.providerID,
            providerTrustTier: trustTier,
            instrument: series.instrument,
            timeframe: series.timeframe,
            priceAdjustmentPolicy: series.priceAdjustmentPolicy,
            requestTimeUTC: requestTimeUTC,
            adapterVersion: adapterVersion,
            derivation: series.derivation,
            captureDelaySeconds: captureDelaySeconds,
            adjustmentEpochUTC: adjustmentEpochUTC
        )
    }
}

/// Immutable closed-bar set from one Market Series used as sole market input for one analysis.
struct AnalysisSnapshot: Sendable, Equatable, Codable {
    var series: MarketSeries
    /// Exact normalized closed bars supplied to the model (newest-first, seq 1 = K1).
    var closedBars: [KlineBar]
    var provenance: SnapshotProvenance
    /// Canonical open time of K1 (latest closed bar), UTC epoch milliseconds.
    var k1OpenTimeUTCMs: Double

    var isPureClosed: Bool { closedBars.allSatisfy(\.closed) }

    /// Convert to the existing KlineFrame shape used by the orchestrator (symbol stays resolved identity, not alias).
    func asKlineFrame(indicators: IndicatorBundle? = nil, requestMs: Int? = nil) -> KlineFrame {
        let inds = indicators ?? computeIndicators(bars: closedBars)
        return KlineFrame(
            symbol: series.instrument.displayLabel,
            timeframe: series.timeframe,
            bars: closedBars,
            indicators: inds,
            snapshotTsLocalMs: requestMs ?? Int(provenance.requestTimeUTC.timeIntervalSince1970 * 1000)
        )
    }
}

// MARK: - Exchange → session / timezone defaults

/// Best-effort mapping from exchange/venue codes to session key + IANA timezone.
/// Unknown venues fall back to unknown/UTC and cannot assert freshness.
enum MarketSessionDefaults {
    static func sessionRules(forExchange exchange: String) -> MarketSessionRules {
        let ex = exchange.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        switch ex {
        case "NYSE", "NASDAQ", "AMEX", "ARCA", "BATS", "IEX":
            return MarketSessionRules(sessionKey: "us_equity", ianaTimeZone: "America/New_York")
        case "SSE", "SZSE", "BSE", "SH", "SZ":
            return MarketSessionRules(sessionKey: "cn_a_share", ianaTimeZone: "Asia/Shanghai")
        case "HKEX", "HK":
            return MarketSessionRules(sessionKey: "hk_equity", ianaTimeZone: "Asia/Hong_Kong")
        case "BINANCE", "COINBASE", "KRAKEN", "OKX", "BYBIT":
            return MarketSessionRules(sessionKey: "crypto_24x7", ianaTimeZone: "UTC")
        case "OANDA", "FXCM", "FOREX", "FX":
            return MarketSessionRules(sessionKey: "fx_weekday", ianaTimeZone: "America/New_York")
        case "TVC", "COMEX", "NYMEX", "CBOT":
            return MarketSessionRules(sessionKey: "commodity_us", ianaTimeZone: "America/New_York")
        case "":
            return .unknownUTC
        default:
            return MarketSessionRules(sessionKey: "unknown", ianaTimeZone: "UTC")
        }
    }

    static func assetClassHint(forExchange exchange: String) -> MarketAssetClassHint {
        let ex = exchange.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        switch ex {
        case "NYSE", "NASDAQ", "AMEX", "ARCA", "BATS", "IEX", "SSE", "SZSE", "BSE", "SH", "SZ", "HKEX", "HK":
            return .equity
        case "BINANCE", "COINBASE", "KRAKEN", "OKX", "BYBIT":
            return .crypto
        case "OANDA", "FXCM", "FOREX", "FX":
            return .forex
        case "TVC", "COMEX", "NYMEX", "CBOT":
            return .commodity
        default:
            return .other
        }
    }
}

/// Build a Market Series from transitional subscription fields.
/// Alias/display text is intentionally excluded from the returned identity.
func makeMarketSeries(
    providerID: String,
    exchangeOrVenue: String,
    sourceSymbol: String,
    timeframe: String,
    priceAdjustmentPolicy: PriceAdjustmentPolicy? = nil,
    session: MarketSessionRules? = nil,
    derivation: MarketSeriesDerivation? = nil,
    assetClass: MarketAssetClassHint? = nil
) -> MarketSeries {
    let instrument = MarketInstrument(
        providerID: providerID,
        exchangeOrVenue: exchangeOrVenue,
        sourceSymbol: sourceSymbol
    )
    let resolvedSession = session ?? MarketSessionDefaults.sessionRules(forExchange: exchangeOrVenue)
    let asset = assetClass ?? MarketSessionDefaults.assetClassHint(forExchange: exchangeOrVenue)
    let policy = priceAdjustmentPolicy ?? defaultPriceAdjustmentPolicy(timeframe: timeframe, assetClass: asset)
    return MarketSeries(
        instrument: instrument,
        timeframe: timeframe,
        session: resolvedSession,
        priceAdjustmentPolicy: policy,
        derivation: derivation
    )
}
