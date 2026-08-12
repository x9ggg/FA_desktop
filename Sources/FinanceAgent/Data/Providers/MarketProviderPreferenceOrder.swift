import Foundation

// MARK: - Market segment (primary / backup preference keys)

/// Market segment used only for Market Data Provider primary/backup ordering.
/// Independent of LLM `ProviderSettings` (Settings.swift) — never mixed into AI keys.
enum MarketSegmentKey: String, Codable, Sendable, CaseIterable, Equatable {
    case aShare = "a_share"
    case hongKong = "hong_kong"
    case us = "us"
    case crypto = "crypto"

    var displayName: String {
        switch self {
        case .aShare: return "A股"
        case .hongKong: return "港股"
        case .us: return "美股"
        case .crypto: return "加密"
        }
    }

    /// Infer segment from a confirmed Series Binding's session / provider identity.
    static func infer(
        sessionKey: String,
        providerID: String
    ) -> MarketSegmentKey? {
        let sk = sessionKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch sk {
        case "cn_a_share": return .aShare
        case "hk_equity": return .hongKong
        case "us_equity": return .us
        case "crypto_24x7": return .crypto
        default: break
        }
        let pid = providerID.lowercased()
        if pid.contains("a-share") || pid.contains("a_share") { return .aShare }
        if pid.contains("hong-kong") || pid.contains("hong_kong") { return .hongKong }
        if pid.contains("-us") || pid.hasSuffix("us") || pid.contains("us-") { return .us }
        if pid.contains("binance") || pid.contains("crypto") { return .crypto }
        return nil
    }
}

// MARK: - Preference order (config-driven primary / backup)

/// Ordered Market Data Provider IDs per market (primary first, then backups).
/// Defaults follow the capability matrix in `.scratch/keyless-market-providers/spec.md`.
/// Ticket 10 delay-probe results may reorder entries in settings.json without code changes.
///
/// **Not** LLM `ProviderSettings`. Do not store API keys here.
struct MarketProviderPreferenceOrder: Codable, Equatable, Sendable {
    /// A股：东财 → 腾讯 → 新浪（新浪仅日内 raw）。
    var aShare: [String]
    /// 港股：东财 → 腾讯（仅日线及以上）。日内无备源（ticket 12：新浪港股取不到数，
    /// 腾讯港股日内 `mkline` 报 param error，两者的候选均已撤下）。
    var hongKong: [String]
    /// 美股：东财 → 腾讯（仅日线及以上）。日内无备源（ticket 12：新浪美股取不到数，
    /// 腾讯美股日内接口 `usminute`/`mkline` 均不可用，候选已撤下）。
    var us: [String]
    /// 加密：Binance。
    var crypto: [String]

    /// Spec capability-matrix defaults for the currently admitted portfolio (ADR-0054).
    static let defaults = MarketProviderPreferenceOrder(
        aShare: [
            MarketDataProviderID.eastmoneyAShare,
            MarketDataProviderID.tencentAShare,
            MarketDataProviderID.sinaAShare,
        ],
        hongKong: [
            MarketDataProviderID.eastmoneyHongKong,
            MarketDataProviderID.tencentHongKong,
        ],
        us: [
            MarketDataProviderID.eastmoneyUS,
            MarketDataProviderID.tencentUS,
        ],
        crypto: [
            MarketDataProviderID.binance,
        ]
    )

    init(
        aShare: [String] = defaults.aShare,
        hongKong: [String] = defaults.hongKong,
        us: [String] = defaults.us,
        crypto: [String] = defaults.crypto
    ) {
        self.aShare = aShare
        self.hongKong = hongKong
        self.us = us
        self.crypto = crypto
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = MarketProviderPreferenceOrder.defaults
        aShare = (try? c.decode([String].self, forKey: .aShare)) ?? d.aShare
        hongKong = (try? c.decode([String].self, forKey: .hongKong)) ?? d.hongKong
        us = (try? c.decode([String].self, forKey: .us)) ?? d.us
        crypto = (try? c.decode([String].self, forKey: .crypto)) ?? d.crypto
    }

    enum CodingKeys: String, CodingKey {
        case aShare = "a_share"
        case hongKong = "hong_kong"
        case us
        case crypto
    }

    func orderedProviderIDs(for segment: MarketSegmentKey) -> [String] {
        switch segment {
        case .aShare: return aShare
        case .hongKong: return hongKong
        case .us: return us
        case .crypto: return crypto
        }
    }

    /// Flat preference rank (lower = preferred). Unknown providers sort after configured ones.
    func preferenceRank(providerID: String, segment: MarketSegmentKey?) -> Int {
        if let segment {
            let list = orderedProviderIDs(for: segment)
            if let idx = list.firstIndex(of: providerID) { return idx }
        }
        // Fall back to scanning all segments so portfolio-wide sort still benefits.
        for segment in MarketSegmentKey.allCases {
            if let idx = orderedProviderIDs(for: segment).firstIndex(of: providerID) {
                return 100 + idx
            }
        }
        return 999
    }
}

// MARK: - Runtime provider enablement (open-source defaults)

/// Which Market Data Providers are usable at runtime.
/// Runtime defaults only — not a compile-time flag (PHASE2 §数据源默认值 / Issue #5).
/// Full adapter code stays in the binary; disabled sources remain in the catalog for explicit opt-in.
struct MarketProviderEnablement: Codable, Equatable, Sendable {
    /// Portfolio provider ids that the user has enabled (stable order for JSON).
    var enabledIDs: [String]

    /// Fresh install: only Official trust-tier providers (currently Binance).
    static var freshInstallDefaults: MarketProviderEnablement {
        MarketProviderEnablement(
            enabledIDs: InitialProviderPortfolio.all
                .filter { $0.trustTier == .official }
                .map(\.id)
        )
    }

    /// Legacy / upgrade path when `market_providers_enabled` is absent from settings.json:
    /// keep every portfolio source available so existing bindings are not silently restricted.
    static var allPortfolioEnabled: MarketProviderEnablement {
        MarketProviderEnablement(enabledIDs: InitialProviderPortfolio.all.map(\.id))
    }

    init(enabledIDs: [String]) {
        var seen = Set<String>()
        self.enabledIDs = enabledIDs.filter { seen.insert($0).inserted }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let ids = (try? c.decode([String].self, forKey: .enabledIDs)) ?? []
        self.init(enabledIDs: ids)
    }

    enum CodingKeys: String, CodingKey {
        case enabledIDs = "enabled_ids"
    }

    var enabledIDSet: Set<String> { Set(enabledIDs) }

    func isEnabled(_ providerID: String) -> Bool {
        enabledIDs.contains(providerID)
    }

    mutating func setEnabled(_ providerID: String, _ enabled: Bool) {
        if enabled {
            if !enabledIDs.contains(providerID) {
                enabledIDs.append(providerID)
            }
        } else {
            enabledIDs.removeAll { $0 == providerID }
        }
    }
}

// MARK: - Instrument code tokens (cross-provider match)

/// Bare instrument codes used to match the same equity across provider-native symbols
/// (e.g. Eastmoney `1.600519` ↔ Tencent `sh600519`).
enum InstrumentCodeNormalizer {
    /// Prefixes used by Eastmoney, Tencent, Sina and similar native forms.
    private static let marketPrefixes = ["rt_hk", "gb_", "sh", "sz", "hk", "us"]

    static func tokens(from sourceSymbol: String) -> Set<String> {
        let raw = sourceSymbol.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return [] }
        var out: Set<String> = [raw.uppercased()]

        if raw.contains(".") {
            let parts = raw.split(separator: ".", maxSplits: 1).map(String.init)
            if parts.count == 2 {
                out.insert(parts[0].uppercased())
                out.insert(parts[1].uppercased())
                if let stripped = stripMarketPrefix(parts[0]) {
                    out.insert(stripped.uppercased())
                }
            }
        }
        if let stripped = stripMarketPrefix(raw) {
            out.insert(stripped.uppercased())
        }
        // Digit-only / ticker body without exchange suffix.
        if let digits = raw.range(of: #"[0-9]{4,6}"#, options: .regularExpression) {
            out.insert(String(raw[digits]).uppercased())
        }
        return out
    }

    static func stripMarketPrefix(_ s: String) -> String? {
        let lower = s.lowercased()
        for p in marketPrefixes where lower.hasPrefix(p) && s.count > p.count {
            return String(s.dropFirst(p.count))
        }
        return nil
    }

    /// True when candidate likely covers the same instrument as the bound series.
    static func matchesSameInstrument(
        bindingSourceSymbol: String,
        bindingAlias: String,
        candidate: ProviderCandidateSummary
    ) -> Bool {
        let bound = tokens(from: bindingSourceSymbol)
            .union(tokens(from: bindingAlias))
        let cand = tokens(from: candidate.sourceSymbol)
            .union(tokens(from: candidate.displayLabel))
        // Shared bare code (excluding pure market prefixes / empty).
        let meaningful = bound.intersection(cand).filter { token in
            token.count >= 2 && !["SH", "SZ", "HK", "US", "SSE", "SZSE", "HKEX"].contains(token)
        }
        if !meaningful.isEmpty { return true }
        // Alias exact display match.
        let alias = bindingAlias.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if !alias.isEmpty,
           candidate.displayLabel.uppercased().contains(alias)
            || candidate.sourceSymbol.uppercased().contains(alias) {
            return true
        }
        return false
    }
}

// MARK: - Backup offer copy (no auto failover)

enum BindingFaultBackupPrompt {
    /// User-facing fault line. Never claims an automatic switch.
    static func message(
        baseFault: String,
        backupCandidates: [ProviderCandidateSummary]
    ) -> String {
        let base = baseFault.trimmingCharacters(in: .whitespacesAndNewlines)
        if backupCandidates.isEmpty {
            return "\(base) 该标的当前无其他覆盖源。请显式切换 Series Binding，系统不会自动换源。"
        }
        let names = uniqueDisplayNames(backupCandidates)
        return "\(base) \(names)也覆盖该标的，是否切换？请确认后切换（不会自动换源）。"
    }

    static func uniqueDisplayNames(_ candidates: [ProviderCandidateSummary]) -> String {
        var seen = Set<String>()
        var names: [String] = []
        for c in candidates {
            if seen.insert(c.providerDisplayName).inserted {
                names.append(c.providerDisplayName)
            }
        }
        return names.joined(separator: "、")
    }

    static let noBackupPhrase = "该标的当前无其他覆盖源"
}
