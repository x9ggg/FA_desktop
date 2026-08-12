import Foundation

/// User-visible connectivity failure (never carries Provider Credential secrets).
struct ProviderConnectivityError: Error, LocalizedError, Equatable, Sendable {
    var message: String
    var errorDescription: String? { message }
}

// MARK: - Provider identity (catalog)

/// Stable catalog identifiers for Market Data Providers.
enum MarketDataProviderID {
    static let tradingViewCompat = "tradingview-compat"
    // binance / eastmoney* declared in MarketProviderTypes.swift as extensions.
}

/// Provider Trust Tier — Official / Community / Unofficial (ADR-0045).
enum ProviderTrustTier: String, Sendable, Equatable, Codable, CaseIterable {
    case official
    case community
    case unofficial

    var displayName: String {
        switch self {
        case .official: return "Official"
        case .community: return "Community"
        case .unofficial: return "Unofficial"
        }
    }
}

/// Catalog row for one Eligible Market Data Provider.
struct MarketDataProviderDescriptor: Sendable, Equatable, Identifiable {
    var id: String
    var displayName: String
    var trustTier: ProviderTrustTier
    /// Short, honest limitation text shown near the trust tier.
    var limitationSummary: String
}

// MARK: - Observable coordination state

/// Connection lifecycle exposed by the market-data coordinator (user-observable).
enum MarketCoordinationConnectionState: Sendable, Equatable {
    case disconnected
    case connecting
    case connected
    case failed(String)
}

/// Lightweight transitional subscription identity.
/// Full Series Binding confirmation lands in a later ticket; this only records what is active now.
/// `symbol` is the user-facing alias used to request data; resolved identity lives on `marketSeries`.
struct ActiveMarketSubscription: Sendable, Equatable {
    var providerID: String
    var providerTrustTier: ProviderTrustTier
    /// User-facing alias / input token (search & display only — never Analysis Snapshot identity).
    var symbolAlias: String
    var timeframe: String
    var exchange: String
    var resolvedExchange: String
    /// Resolved Market Series identity (provider, venue, source symbol, session, adjustment).
    var marketSeries: MarketSeries

    /// Back-compat accessor for call sites that still say `symbol`.
    var symbol: String { symbolAlias }
}

/// Compact candidate row for later multi-provider discovery.
/// Ticket 01 exposes the field; discovery content is filled in later tickets.
struct MarketSeriesCandidateRef: Sendable, Equatable, Identifiable {
    var id: String
    var providerID: String
    var providerTrustTier: ProviderTrustTier
    var displayLabel: String
    var exchange: String
    var sourceSymbol: String
    var timeframe: String
}

/// User-observable coordination snapshot.
/// Tests and the workbench assert this surface, not private helpers or network details.
struct MarketDataCoordinationSnapshot: Sendable, Equatable {
    var connection: MarketCoordinationConnectionState = .disconnected
    var activeProviderID: String?
    var activeProviderTrustTier: ProviderTrustTier?
    /// Candidate Market Series discovered for the current search (refs for lightweight lists).
    var candidates: [MarketSeriesCandidateRef] = []
    /// Full Provider Candidate Summary cards (factual fields only; no composite score).
    var candidateSummaries: [ProviderCandidateSummary] = []
    /// Active pull subscription (may exist before binding confirmation for chart preview).
    var activeSubscription: ActiveMarketSubscription?
    /// User-confirmed Series Binding required before analysis submission.
    var confirmedBinding: ConfirmedSeriesBinding?
    /// True when confirmed binding matches the active subscription identity.
    var hasConfirmedBindingForActiveSeries: Bool = false
    /// Provider Rate-Limit Pause (nil when not paused).
    var rateLimitPause: ProviderRateLimitPause?
    /// Last Series Switch (nil until an explicit switch occurs).
    var lastSeriesSwitch: SeriesSwitchEvent?
    /// Last successfully fetched bars (newest-first), including a possible forming head.
    var latestBars: [KlineBar] = []
    /// Last Data-Quality Gate evaluation for the active series (nil until evaluate is called).
    var lastQualityEvaluation: DataQualityGateResult?
    /// Last Derived Market Series attempt result summary (nil until derivation is attempted).
    var lastDerivationNote: String?
    /// When true, refresh/analysis for the binding must stop until user switches series.
    var bindingFault: String?
    /// Backup Provider Candidate Summaries offered after a binding fault (never auto-bound).
    var backupCandidatesOnFault: [ProviderCandidateSummary] = []
    /// True after a fault evaluation found no other covering source for the instrument/timeframe.
    var noBackupProviderAvailable: Bool = false
    var probeStatus: String = ""
    var statusMessage: String = ""
    var lastError: String?
    /// True while a multi-provider search is in flight.
    var isSearching: Bool = false
    /// Last successful fetch capture delay (seconds); nil when unknown (ADR-0058).
    var lastCaptureDelaySeconds: TimeInterval?
    /// Last successful fetch forward-adjustment epoch; nil when raw/unknown (ADR-0058).
    var lastAdjustmentEpochUTC: Date?

    var isSubscribed: Bool {
        guard let activeSubscription else { return false }
        return !activeSubscription.symbolAlias.isEmpty && !activeSubscription.timeframe.isEmpty
    }

    var isConnected: Bool {
        if case .connected = connection { return true }
        return false
    }

    /// Resolved series for the active subscription, if any.
    var activeMarketSeries: MarketSeries? { activeSubscription?.marketSeries }

    /// Analysis may proceed only with an explicit confirmed Series Binding for the active series.
    var canSubmitAnalysis: Bool {
        hasConfirmedBindingForActiveSeries
            && rateLimitPause == nil
            && bindingFault == nil
            && isSubscribed
    }

    var isRateLimitPaused: Bool { rateLimitPause != nil }
}

// MARK: - Injectable dependencies

/// Wall clock used for freshness and rate-limit recovery calculations.
protocol MarketClock: Sendable {
    var now: Date { get }
}

struct SystemMarketClock: MarketClock {
    var now: Date { Date() }
}

/// Reference-type frozen clock so tests can advance time while sharing one instance.
final class ControllableMarketClock: MarketClock, @unchecked Sendable {
    private let lock = NSLock()
    private var _now: Date

    init(now: Date = Date(timeIntervalSince1970: 1_700_000_000)) {
        _now = now
    }

    var now: Date {
        lock.lock(); defer { lock.unlock() }
        return _now
    }

    func setNow(_ date: Date) {
        lock.lock(); defer { lock.unlock() }
        _now = date
    }

    func advance(by interval: TimeInterval) {
        lock.lock(); defer { lock.unlock() }
        _now = _now.addingTimeInterval(interval)
    }
}

/// Remembered mapping from input alias + timeframe to a confirmed Series Binding (ADR-0048).
/// Alias is the lookup key only; series identity fields are the resolved binding.
struct StoredSeriesBinding: Sendable, Equatable, Codable {
    var alias: String
    var timeframe: String
    var providerID: String
    var providerTrustTier: ProviderTrustTier
    var exchange: String
    var sourceSymbol: String
    var ianaTimeZone: String
    var sessionKey: String
    var priceAdjustmentPolicy: PriceAdjustmentPolicy

    init(
        alias: String,
        timeframe: String,
        providerID: String,
        providerTrustTier: ProviderTrustTier,
        exchange: String,
        sourceSymbol: String,
        ianaTimeZone: String = "UTC",
        sessionKey: String = "unknown",
        priceAdjustmentPolicy: PriceAdjustmentPolicy = .rawAsTraded
    ) {
        self.alias = alias
        self.timeframe = timeframe
        self.providerID = providerID
        self.providerTrustTier = providerTrustTier
        self.exchange = exchange
        self.sourceSymbol = sourceSymbol
        self.ianaTimeZone = ianaTimeZone
        self.sessionKey = sessionKey
        self.priceAdjustmentPolicy = priceAdjustmentPolicy
    }

    /// Rebuild Market Series identity (alias is not part of series identity).
    func marketSeries() -> MarketSeries {
        makeMarketSeries(
            providerID: providerID,
            exchangeOrVenue: exchange,
            sourceSymbol: sourceSymbol,
            timeframe: timeframe,
            priceAdjustmentPolicy: priceAdjustmentPolicy,
            session: MarketSessionRules(sessionKey: sessionKey, ianaTimeZone: ianaTimeZone)
        )
    }
}

protocol SeriesBindingStore: Sendable {
    func load(alias: String, timeframe: String) -> StoredSeriesBinding?
    func save(_ binding: StoredSeriesBinding)
    func remove(alias: String, timeframe: String)
}

/// Ephemeral store for tests and transient sessions.
final class InMemorySeriesBindingStore: SeriesBindingStore, @unchecked Sendable {
    private let lock = NSLock()
    private var map: [String: StoredSeriesBinding] = [:]

    private static func key(alias: String, timeframe: String) -> String {
        "\(alias.uppercased())|\(timeframe)"
    }

    func load(alias: String, timeframe: String) -> StoredSeriesBinding? {
        lock.lock(); defer { lock.unlock() }
        return map[Self.key(alias: alias, timeframe: timeframe)]
    }

    func save(_ binding: StoredSeriesBinding) {
        lock.lock(); defer { lock.unlock() }
        map[Self.key(alias: binding.alias, timeframe: binding.timeframe)] = binding
    }

    func remove(alias: String, timeframe: String) {
        lock.lock(); defer { lock.unlock() }
        map.removeValue(forKey: Self.key(alias: alias, timeframe: timeframe))
    }
}

/// Durable Persistent Series Binding store (JSON under app config; no secrets) (ADR-0048).
final class FileSeriesBindingStore: SeriesBindingStore, @unchecked Sendable {
    private let lock = NSLock()
    private let fileURL: URL
    private var map: [String: StoredSeriesBinding] = [:]

    init(fileURL: URL = AppPaths.configDir.appendingPathComponent("series_bindings.json")) {
        self.fileURL = fileURL
        loadFromDisk()
    }

    private static func key(alias: String, timeframe: String) -> String {
        "\(alias.uppercased())|\(timeframe)"
    }

    func load(alias: String, timeframe: String) -> StoredSeriesBinding? {
        lock.lock(); defer { lock.unlock() }
        return map[Self.key(alias: alias, timeframe: timeframe)]
    }

    func save(_ binding: StoredSeriesBinding) {
        lock.lock()
        map[Self.key(alias: binding.alias, timeframe: binding.timeframe)] = binding
        let snapshot = map
        lock.unlock()
        persist(snapshot)
    }

    func remove(alias: String, timeframe: String) {
        lock.lock()
        map.removeValue(forKey: Self.key(alias: alias, timeframe: timeframe))
        let snapshot = map
        lock.unlock()
        persist(snapshot)
    }

    private func loadFromDisk() {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([String: StoredSeriesBinding].self, from: data)
        else { return }
        lock.lock(); defer { lock.unlock() }
        map = decoded
    }

    private func persist(_ snapshot: [String: StoredSeriesBinding]) {
        try? FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(snapshot) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }
}

/// Provider catalog + adapter factory. Production registry only constructs known adapters.
protocol MarketDataProviderRegistry: Sendable {
    func catalog() -> [MarketDataProviderDescriptor]
    func makeAdapter(providerID: String) throws -> any MarketDataSource
}

enum MarketDataProviderRegistryError: Error, LocalizedError, Equatable {
    case unknownProvider(String)

    var errorDescription: String? {
        switch self {
        case .unknownProvider(let id):
            return "未知行情提供方：\(id)"
        }
    }
}

/// Production catalog: credential-free Initial Provider Portfolio (ADR-0054). Official first.
struct DefaultMarketDataProviderRegistry: MarketDataProviderRegistry {
    private let transport: any MarketHTTPTransport

    init(transport: any MarketHTTPTransport = URLSessionMarketHTTPTransport()) {
        self.transport = transport
    }

    func catalog() -> [MarketDataProviderDescriptor] {
        InitialProviderPortfolio.sortByTrustTier(InitialProviderPortfolio.all)
    }

    func makeAdapter(providerID: String) throws -> any MarketDataSource {
        switch providerID {
        case MarketDataProviderID.binance:
            return BinanceSource(transport: transport)
        case MarketDataProviderID.eastmoneyAShare:
            return EastmoneySource(market: .aShare, transport: transport)
        case MarketDataProviderID.eastmoneyHongKong:
            return EastmoneySource(market: .hongKong, transport: transport)
        case MarketDataProviderID.eastmoneyUS:
            return EastmoneySource(market: .us, transport: transport)
        case MarketDataProviderID.tencentAShare:
            return TencentFinanceSource(market: .aShare, transport: transport)
        case MarketDataProviderID.tencentHongKong:
            return TencentFinanceSource(market: .hongKong, transport: transport)
        case MarketDataProviderID.tencentUS:
            return TencentFinanceSource(market: .us, transport: transport)
        case MarketDataProviderID.sinaAShare:
            return SinaFinanceSource(transport: transport)
        case MarketDataProviderID.tradingViewCompat:
            return TradingViewSource()
        default:
            throw MarketDataProviderRegistryError.unknownProvider(providerID)
        }
    }
}

/// Test registry that returns pre-built adapters (no network).
final class FixedMarketDataProviderRegistry: MarketDataProviderRegistry, @unchecked Sendable {
    private let descriptors: [MarketDataProviderDescriptor]
    private let factory: @Sendable (String) throws -> any MarketDataSource

    init(
        descriptors: [MarketDataProviderDescriptor],
        factory: @escaping @Sendable (String) throws -> any MarketDataSource
    ) {
        self.descriptors = InitialProviderPortfolio.sortByTrustTier(descriptors)
        self.factory = factory
    }

    /// Convenience: one fake provider with a shared adapter instance.
    convenience init(descriptor: MarketDataProviderDescriptor, adapter: any MarketDataSource) {
        // Capture the adapter once; tests use a single FakeMarketDataSource actor.
        let boxed = AdapterBox(adapter)
        self.init(descriptors: [descriptor]) { id in
            guard id == descriptor.id else {
                throw MarketDataProviderRegistryError.unknownProvider(id)
            }
            return boxed.adapter
        }
    }

    /// Multiple adapters keyed by provider id (shared instances).
    convenience init(adapters: [(MarketDataProviderDescriptor, any MarketDataSource)]) {
        let boxes = adapters.map { ($0.0, AdapterBox($0.1)) }
        let descriptors = boxes.map(\.0)
        let map = Dictionary(uniqueKeysWithValues: boxes.map { ($0.0.id, $0.1) })
        self.init(descriptors: descriptors) { id in
            guard let box = map[id] else {
                throw MarketDataProviderRegistryError.unknownProvider(id)
            }
            return box.adapter
        }
    }

    func catalog() -> [MarketDataProviderDescriptor] {
        descriptors
    }

    func makeAdapter(providerID: String) throws -> any MarketDataSource {
        try factory(providerID)
    }
}

/// Holds a single adapter so the factory can re-return the same instance.
private final class AdapterBox: @unchecked Sendable {
    let adapter: any MarketDataSource
    init(_ adapter: any MarketDataSource) { self.adapter = adapter }
}

// MARK: - Same-provider replay path evidence

/// Lower-timeframe bars fetched from the exact provider/instrument binding that owns
/// the parent replay bars. No provider fallback or cross-provider merge is permitted.
struct ReplayLowerTimeframeEvidence: Sendable, Equatable {
    let providerID: String
    let sourceTimeframe: String
    let priceAdjustmentPolicy: PriceAdjustmentPolicy
    let barsByParentOpenTimeUTCMs: [Double: [KlineBar]]
}

enum ReplayLowerTimeframeEvidenceError: Error, LocalizedError, Equatable {
    case confirmedBindingRequired
    case seriesMismatch

    var errorDescription: String? {
        switch self {
        case .confirmedBindingRequired:
            return "回放低周期解析需要当前已确认的 Series Binding。"
        case .seriesMismatch:
            return "回放低周期解析拒绝跨 Series Binding 取数。"
        }
    }
}

// MARK: - Offline fake MarketDataSource

/// Thread-safe timeframe override for `FakeMarketDataSource.supportedTimeframes()` (nonisolated).
enum FakeTimeframeSupportRegistry {
    private static let lock = NSLock()
    private static var map: [String: [String]] = [:]

    static func set(providerID: String, timeframes: [String]?) {
        lock.lock()
        defer { lock.unlock() }
        if let timeframes {
            map[providerID] = timeframes
        } else {
            map.removeValue(forKey: providerID)
        }
    }

    static func get(providerID: String) -> [String]? {
        lock.lock()
        defer { lock.unlock() }
        return map[providerID]
    }
}

/// Network-free Market Data Source for formal coordinator tests.
actor FakeMarketDataSource: MarketDataSource, MarketSeriesDiscovering, HistoricalMarketDataPaging {
    private var symbol = ""
    private var timeframe = ""
    private var exchange = ""
    private var resolved = ""
    private var probeHandler: (@Sendable (String) -> Void)?
    private var bars: [KlineBar]
    private var connectError: String?
    private var fetchError: String?
    private var rateLimitError: (reason: String, retryAfter: TimeInterval?)?
    private var discovery: [ProviderCandidateSummary] = []
    let providerID: String
    let trustTier: ProviderTrustTier

    private(set) var connectCallCount = 0
    private(set) var disconnectCallCount = 0
    private(set) var subscribeCallCount = 0
    private(set) var unsubscribeCallCount = 0
    private(set) var latestSnapshotCallCount = 0

    init(
        bars: [KlineBar] = FakeMarketDataSource.sampleBars(count: 30),
        providerID: String = "fake-provider",
        trustTier: ProviderTrustTier = .official
    ) {
        self.bars = bars
        self.providerID = providerID
        self.trustTier = trustTier
    }

    deinit {
        FakeTimeframeSupportRegistry.set(providerID: providerID, timeframes: nil)
    }

    func setBars(_ bars: [KlineBar]) {
        self.bars = bars
    }

    func setConnectError(_ message: String?) {
        connectError = message
    }

    func setFetchError(_ message: String?) {
        fetchError = message
        rateLimitError = nil
    }

    func setRateLimitError(reason: String, retryAfterSeconds: TimeInterval?) {
        rateLimitError = (reason, retryAfterSeconds)
        fetchError = nil
    }

    func setDiscoveryCandidates(_ candidates: [ProviderCandidateSummary]) {
        discovery = candidates
    }

    func connect() async throws {
        connectCallCount += 1
        if let connectError {
            throw DataSourceError.transient(connectError)
        }
    }

    func disconnect() async {
        disconnectCallCount += 1
    }

    nonisolated func supportedTimeframes() -> [String] {
        FakeTimeframeSupportRegistry.get(providerID: providerID)
            ?? ["1m", "5m", "15m", "1h", "1d"]
    }

    /// Test seam: replace supported timeframes so backup discovery can exclude unsupported intervals.
    func setSupportedTimeframes(_ timeframes: [String]?) {
        FakeTimeframeSupportRegistry.set(providerID: providerID, timeframes: timeframes)
    }

    nonisolated func listSymbols() -> [String] {
        ["XAUUSD", "EURUSD"]
    }

    func subscribe(symbol: String, timeframe: String) async {
        subscribeCallCount += 1
        self.symbol = symbol.trimmingCharacters(in: .whitespacesAndNewlines)
        self.timeframe = timeframe
        resolved = exchange
    }

    func unsubscribe() async {
        unsubscribeCallCount += 1
        symbol = ""
        timeframe = ""
    }

    func latestSnapshot(_ n: Int) async throws -> [KlineBar] {
        latestSnapshotCallCount += 1
        if let rateLimitError {
            throw DataSourceError.rateLimited(
                reason: rateLimitError.reason,
                retryAfterSeconds: rateLimitError.retryAfter
            )
        }
        if let fetchError {
            throw DataSourceError.transient(fetchError)
        }
        guard !symbol.isEmpty, !timeframe.isEmpty else {
            throw DataSourceError.transient("假提供方未订阅品种/周期")
        }
        probeHandler?("假提供方取数 \(symbol) \(timeframe)")
        if bars.isEmpty {
            throw DataSourceError.transient("假提供方无 K 线")
        }
        return Array(bars.prefix(n))
    }

    func historicalSnapshot(
        endingBeforeOpenTimeUTCMs before: Double,
        limit: Int
    ) async throws -> [KlineBar] {
        latestSnapshotCallCount += 1
        if let fetchError { throw DataSourceError.transient(fetchError) }
        guard !symbol.isEmpty, !timeframe.isEmpty else {
            throw DataSourceError.transient("假提供方未订阅品种/周期")
        }
        return Array(bars.filter { $0.tsOpen < before }.prefix(limit))
    }

    func setExchange(_ exchange: String) async {
        self.exchange = exchange.trimmingCharacters(in: .whitespaces).uppercased()
        if !self.exchange.isEmpty {
            resolved = self.exchange
        }
    }

    var resolvedExchange: String { resolved }

    func setProbeStatusHandler(_ handler: (@Sendable (String) -> Void)?) async {
        probeHandler = handler
    }

    func discoverCandidates(query: String, timeframe: String) async throws -> [ProviderCandidateSummary] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if discovery.isEmpty {
            // Default: one candidate echoing the query (never auto-bound by coordinator).
            let desc = MarketDataProviderDescriptor(
                id: providerID,
                displayName: "Fake \(providerID)",
                trustTier: trustTier,
                limitationSummary: "测试用假提供方"
            )
            return [
                ProviderCandidateSummary(
                    id: "\(providerID)|TEST|\(q)|\(timeframe)",
                    providerID: providerID,
                    providerDisplayName: desc.displayName,
                    providerTrustTier: trustTier,
                    limitationSummary: desc.limitationSummary,
                    displayLabel: q,
                    exchangeOrVenue: exchange.isEmpty ? "TEST" : exchange,
                    sourceSymbol: q,
                    timeframe: timeframe,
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
            ]
        }
        return discovery.filter {
            $0.sourceSymbol.uppercased().contains(q) || $0.displayLabel.uppercased().contains(q) || q.isEmpty
        }
    }

    /// newest-first sample bars with a forming head at index 0.
    static func sampleBars(count: Int, formingHead: Bool = true) -> [KlineBar] {
        let dur: Double = 900_000
        let base: Double = 1_700_000_000_000
        return (0..<count).map { i in
            let closed = !(formingHead && i == 0)
            return KlineBar(
                seq: i + (closed ? 0 : 0),
                tsOpen: base - Double(i) * dur,
                open: 2000 + Double(i),
                high: 2001 + Double(i),
                low: 1999 + Double(i),
                close: 2000.5 + Double(i),
                volume: 10,
                closed: closed
            )
        }
    }
}

// MARK: - Market Data Coordinator

/// Unified market-data coordination entry: provider catalog, discovery, binding, fetch, rate-limit, and observable state.
/// Provider-specific adapters remain behind `MarketDataSource`; this type is the workbench and test seam.
/// Never merges bars across providers and never silently fails over (ADR-0041).
actor MarketDataCoordinator: MarketDataSource {
    private let registry: any MarketDataProviderRegistry
    private let clock: any MarketClock
    private let calendar: any TradingCalendarProviding
    private let bindings: any SeriesBindingStore

    private var preferredProviderID: String?
    private var activeSource: (any MarketDataSource)?
    private var snapshot = MarketDataCoordinationSnapshot()
    private var probeHandler: (@Sendable (String) -> Void)?
    /// Exchange selected before or between subscriptions (UI "交易所" control).
    private var pendingExchange: String = ""
    /// Tracks whether tracking/analysis should remain paused after rate limit (no auto backfill).
    private var analysisPausedByRateLimit = false
    /// 1-based strike count for local fixed backoff ladder (ADR-0055). Reset on successful fetch.
    private var rateLimitStrikeCount = 0
    /// Per-market primary/backup order (config). Independent of LLM ProviderSettings.
    private var marketProviderOrder: MarketProviderPreferenceOrder
    /// Runtime-enabled provider ids. `nil` means all catalog providers (tests / unrestricted).
    private var enabledProviderIDs: Set<String>?

    /// Production wiring: credential-free Initial Provider Portfolio + durable binding store.
    static func makeProduction() -> MarketDataCoordinator {
        MarketDataCoordinator(
            registry: DefaultMarketDataProviderRegistry(),
            clock: SystemMarketClock(),
            calendar: CompositeTradingCalendar(),
            bindings: FileSeriesBindingStore(),
            preferredProviderID: MarketDataProviderID.binance
        )
    }

    init(
        registry: any MarketDataProviderRegistry,
        clock: any MarketClock = SystemMarketClock(),
        calendar: any TradingCalendarProviding = CompositeTradingCalendar(),
        bindings: any SeriesBindingStore = InMemorySeriesBindingStore(),
        preferredProviderID: String? = nil,
        marketProviderOrder: MarketProviderPreferenceOrder = .defaults,
        enabledProviderIDs: Set<String>? = nil
    ) {
        self.registry = registry
        self.clock = clock
        self.calendar = calendar
        self.bindings = bindings
        self.preferredProviderID = preferredProviderID
        self.marketProviderOrder = marketProviderOrder
        self.enabledProviderIDs = enabledProviderIDs
    }

    /// Update primary/backup preference order from Settings (not LLM ProviderSettings).
    func setMarketProviderPreferenceOrder(_ order: MarketProviderPreferenceOrder) {
        marketProviderOrder = order
    }

    func marketProviderPreferenceOrder() -> MarketProviderPreferenceOrder {
        marketProviderOrder
    }

    /// Restrict multi-provider search/backup offers to these catalog ids.
    /// `nil` = no restriction (tests and legacy callers keep full portfolio behavior).
    func setEnabledProviderIDs(_ ids: Set<String>?) {
        enabledProviderIDs = ids
    }

    func enabledProviderIDSet() -> Set<String>? {
        enabledProviderIDs
    }

    /// Whether a catalog provider participates in discovery / backup offers.
    func isProviderEnabledForDiscovery(_ providerID: String) -> Bool {
        guard let enabled = enabledProviderIDs else { return true }
        return enabled.contains(providerID)
    }

    /// User-observable coordination state (primary test assertion surface).
    func coordinationSnapshot() -> MarketDataCoordinationSnapshot {
        snapshot
    }

    /// Provider catalog as seen by the coordinator (order preserved from registry).
    func providerCatalog() -> [MarketDataProviderDescriptor] {
        registry.catalog()
    }

    /// Injected clock "now" for dependents that need a consistent instant.
    func currentTime() -> Date {
        clock.now
    }

    /// Whether the calendar seam knows the exchange.
    func isCalendarKnown(forExchange exchange: String) -> Bool {
        calendar.isCalendarKnown(forExchange: exchange)
    }

    func isCalendarKnown(sessionKey: String) -> Bool {
        calendar.isCalendarKnown(sessionKey: sessionKey)
    }

    /// Connectivity test: build adapter and call connect(). No provider secrets in the portfolio.
    func testProviderConnectivity(providerID: String) async -> Result<String, ProviderConnectivityError> {
        do {
            let source = try registry.makeAdapter(providerID: providerID)
            try await source.connect()
            await source.disconnect()
            let name = registry.catalog().first(where: { $0.id == providerID })?.displayName ?? providerID
            return .success("\(name) 连通正常")
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            return .failure(ProviderConnectivityError(message: message))
        }
    }

    func loadStoredBinding(alias: String, timeframe: String) -> StoredSeriesBinding? {
        bindings.load(alias: alias, timeframe: timeframe)
    }

    func saveStoredBinding(_ binding: StoredSeriesBinding) {
        bindings.save(binding)
    }

    func removeStoredBinding(alias: String, timeframe: String) {
        bindings.remove(alias: alias, timeframe: timeframe)
    }

    /// Preferred provider for next connect (user-visible selection; not a silent failover).
    func setPreferredProviderID(_ providerID: String?) {
        preferredProviderID = providerID
    }

    func preferredProvider() -> String? {
        preferredProviderID
    }

    /// Whether analysis/tracking is paused due to rate limit (no auto backfill of missed runs).
    func isAnalysisPausedByRateLimit() -> Bool {
        analysisPausedByRateLimit || snapshot.rateLimitPause != nil
    }

    // MARK: - Candidate discovery (never auto-binds)

    /// Search all catalog providers that support discovery; Official first; no composite score.
    @discardableResult
    func searchCandidates(query: String, timeframe: String) async -> [ProviderCandidateSummary] {
        snapshot.isSearching = true
        snapshot.lastError = nil
        defer { snapshot.isSearching = false }

        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else {
            snapshot.candidateSummaries = []
            snapshot.candidates = []
            snapshot.statusMessage = "搜索查询为空"
            return []
        }

        var collected: [ProviderCandidateSummary] = []
        var discoveryErrors: [String] = []
        for descriptor in registry.catalog() {
            // Disabled sources stay in the registry for tests/settings, but are not searched.
            guard isProviderEnabledForDiscovery(descriptor.id) else { continue }
            do {
                let adapter = try registry.makeAdapter(providerID: descriptor.id)
                if let discovering = adapter as? any MarketSeriesDiscovering {
                    let found = try await discovering.discoverCandidates(query: q, timeframe: timeframe)
                    collected.append(contentsOf: found)
                } else if descriptor.id == MarketDataProviderID.tradingViewCompat {
                    // TradingView: surface a single Unofficial candidate without auto-selecting.
                    collected.append(Self.tradingViewCandidate(
                        query: q,
                        timeframe: timeframe,
                        exchange: pendingExchange,
                        descriptor: descriptor
                    ))
                }
            } catch {
                // Discovery failure for one provider must not block others or auto-switch.
                // Dual search-source failure (ADR-0056) is collected so empty results are not silent.
                let message = (error as? DataSourceError)?.message
                    ?? (error as? LocalizedError)?.errorDescription
                    ?? error.localizedDescription
                discoveryErrors.append(message)
                continue
            }
        }

        let sorted = ProviderCandidateSummary.sortForDisplay(
            collected,
            preferenceOrder: marketProviderOrder
        )
        snapshot.candidateSummaries = sorted
        snapshot.candidates = sorted.map { $0.asCandidateRef() }
        if sorted.isEmpty {
            if let searchFail = discoveryErrors.first(where: { $0.contains("符号搜索失败") })
                ?? discoveryErrors.first
            {
                // Both search sources failed (or every discovering adapter failed): surface error,
                // do not silently present "未找到" as if the query simply had no matches (ADR-0056).
                snapshot.lastError = searchFail
                snapshot.statusMessage = searchFail
            } else {
                snapshot.statusMessage = "未找到候选行情序列"
            }
        } else {
            snapshot.statusMessage = "找到 \(sorted.count) 个候选（官方优先，未自动绑定）"
        }
        return sorted
    }

    // MARK: - Backup offer on binding fault (ADR-0010 / 0041 / 0048 — prompt only)

    /// Discover Provider Candidate Summaries that cover the same instrument as the
    /// confirmed Series Binding, excluding the current provider. Never auto-binds.
    ///
    /// Filters:
    /// - provider must be in the catalog and not the active/confirmed provider
    /// - `supportedTimeframes()` must include the bound timeframe
    /// - declared `priceAdjustmentPolicy` must match the binding (backup eligibility)
    /// - same market segment / session when inferable
    @discardableResult
    func discoverBackupCandidatesForActiveBinding() async -> [ProviderCandidateSummary] {
        guard let binding = snapshot.confirmedBinding else {
            snapshot.backupCandidatesOnFault = []
            snapshot.noBackupProviderAvailable = true
            return []
        }
        let segment = MarketSegmentKey.infer(
            sessionKey: binding.session.sessionKey,
            providerID: binding.providerID
        )
        let preferredIDs = segment.map { marketProviderOrder.orderedProviderIDs(for: $0) } ?? []
        let catalog = registry.catalog()
        let catalogIDs = Set(catalog.map(\.id))

        // Prefer config order for this market; append any other catalog providers as last resort.
        // Skip runtime-disabled providers (Issue #5); primary binding itself is never auto-replaced.
        var candidateProviderIDs: [String] = preferredIDs.filter {
            catalogIDs.contains($0) && isProviderEnabledForDiscovery($0)
        }
        for desc in catalog where !candidateProviderIDs.contains(desc.id)
            && isProviderEnabledForDiscovery(desc.id)
        {
            candidateProviderIDs.append(desc.id)
        }
        candidateProviderIDs.removeAll { $0 == binding.providerID }

        let queries = Self.backupSearchQueries(for: binding)
        var collected: [ProviderCandidateSummary] = []
        var seenIDs = Set<String>()

        for providerID in candidateProviderIDs {
            guard catalog.contains(where: { $0.id == providerID }) else { continue }
            let adapter: any MarketDataSource
            do {
                adapter = try registry.makeAdapter(providerID: providerID)
            } catch {
                continue
            }
            // Exclude providers that do not support the bound timeframe (e.g. 腾讯美股无日内).
            let supported = adapter.supportedTimeframes()
            if !supported.contains(binding.timeframe) {
                continue
            }

            guard let discovering = adapter as? any MarketSeriesDiscovering else { continue }

            for query in queries {
                let found: [ProviderCandidateSummary]
                do {
                    found = try await discovering.discoverCandidates(
                        query: query,
                        timeframe: binding.timeframe
                    )
                } catch {
                    continue
                }
                for card in found {
                    if card.providerID == binding.providerID { continue }
                    // Same market segment when both declare a session key.
                    if !binding.session.sessionKey.isEmpty,
                       binding.session.sessionKey != "unknown",
                       !card.sessionKey.isEmpty,
                       card.sessionKey != "unknown",
                       card.sessionKey != binding.session.sessionKey {
                        continue
                    }
                    // Adjustment policy must match primary (ticket 07 eligibility).
                    if !TencentFinanceSource.isEligibleBackup(
                        primaryPolicy: binding.priceAdjustmentPolicy,
                        backupPolicy: card.priceAdjustmentPolicy
                    ) {
                        continue
                    }
                    // Same instrument (cross-provider native symbol forms).
                    if !InstrumentCodeNormalizer.matchesSameInstrument(
                        bindingSourceSymbol: binding.sourceSymbol,
                        bindingAlias: binding.alias,
                        candidate: card
                    ) {
                        continue
                    }
                    if seenIDs.insert(card.id).inserted {
                        collected.append(card)
                    }
                }
                if collected.contains(where: { $0.providerID == providerID }) {
                    break // one hit per provider is enough for the offer card
                }
            }
        }

        let sorted = ProviderCandidateSummary.sortForDisplay(
            collected,
            preferenceOrder: marketProviderOrder,
            segment: segment
        )
        snapshot.backupCandidatesOnFault = sorted
        snapshot.noBackupProviderAvailable = sorted.isEmpty
        // Surface on the same candidate list the picker already uses (still user-confirmed).
        if !sorted.isEmpty {
            snapshot.candidateSummaries = sorted
            snapshot.candidates = sorted.map { $0.asCandidateRef() }
        }
        return sorted
    }

    /// Mark binding fault and proactively list backup candidates. Does **not** switch provider.
    func markBindingFaultAndOfferBackups(_ message: String) async {
        let backups = await discoverBackupCandidatesForActiveBinding()
        let full = BindingFaultBackupPrompt.message(
            baseFault: message,
            backupCandidates: backups
        )
        snapshot.bindingFault = full
        snapshot.lastError = full
        snapshot.statusMessage = full
        refreshBindingFlags()
    }

    private static func backupSearchQueries(for binding: ConfirmedSeriesBinding) -> [String] {
        var queries: [String] = []
        let alias = binding.alias.trimmingCharacters(in: .whitespacesAndNewlines)
        if !alias.isEmpty { queries.append(alias) }
        let tokens = InstrumentCodeNormalizer.tokens(from: binding.sourceSymbol)
        for t in tokens.sorted() where t.count >= 2 {
            if !queries.contains(where: { $0.caseInsensitiveCompare(t) == .orderedSame }) {
                queries.append(t)
            }
        }
        if queries.isEmpty {
            queries.append(binding.sourceSymbol)
        }
        return queries
    }

    // MARK: - Series Binding confirmation (ADR-0048) / Series Switch (ADR-0041)

    /// Confirm exactly one Series Binding from a candidate. Persists by alias + timeframe.
    /// Changing provider is an explicit Series Switch that expires the previous plan.
    @discardableResult
    func confirmBinding(
        candidate: ProviderCandidateSummary,
        alias: String
    ) async throws -> ConfirmedSeriesBinding {
        let trimmedAlias = alias.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedAlias.isEmpty else {
            throw DataSourceError.fatal("绑定需要品种别名")
        }
        let previousProvider = snapshot.confirmedBinding?.providerID ?? snapshot.activeProviderID
        let binding = ConfirmedSeriesBinding.from(
            candidate: candidate,
            alias: trimmedAlias,
            confirmedAtUTC: clock.now
        )
        bindings.save(binding.asStored())

        // Connect / switch to the confirmed provider only (never merge).
        try await activateProvider(providerID: candidate.providerID, reason: "确认绑定")
        await setExchange(candidate.exchangeOrVenue)
        await subscribe(symbol: candidate.sourceSymbol, timeframe: candidate.timeframe)

        // Align subscription market series with binding identity.
        if var sub = snapshot.activeSubscription {
            sub.symbolAlias = trimmedAlias
            sub.providerID = binding.providerID
            sub.providerTrustTier = binding.providerTrustTier
            sub.marketSeries = binding.marketSeries
            sub.exchange = candidate.exchangeOrVenue
            sub.resolvedExchange = candidate.exchangeOrVenue
            snapshot.activeSubscription = sub
        }

        snapshot.confirmedBinding = binding
        snapshot.bindingFault = nil
        snapshot.backupCandidatesOnFault = []
        snapshot.noBackupProviderAvailable = false
        snapshot.rateLimitPause = nil
        analysisPausedByRateLimit = false
        rateLimitStrikeCount = 0
        refreshBindingFlags()

        if previousProvider != nil, previousProvider != binding.providerID {
            snapshot.lastSeriesSwitch = SeriesSwitchEvent(
                previousProviderID: previousProvider,
                newProviderID: binding.providerID,
                alias: trimmedAlias,
                timeframe: binding.timeframe,
                switchedAtUTC: clock.now,
                expiresPreviousPlan: true
            )
            snapshot.statusMessage =
                "Series Switch → \(binding.providerDisplayName) [\(binding.providerTrustTier.displayName)]；旧方案已过期"
        } else {
            snapshot.statusMessage =
                "已确认 Series Binding：\(binding.displaySummary)"
        }
        return binding
    }

    /// Restore a Persistent Series Binding when present (provider + trust tier stay visible).
    @discardableResult
    func restoreBindingIfPresent(alias: String, timeframe: String) async throws -> ConfirmedSeriesBinding? {
        guard let stored = bindings.load(alias: alias, timeframe: timeframe) else {
            return nil
        }
        let binding = ConfirmedSeriesBinding.from(stored: stored, confirmedAtUTC: clock.now)
        let previousProvider = snapshot.confirmedBinding?.providerID ?? snapshot.activeProviderID
        do {
            try await activateProvider(providerID: binding.providerID, reason: "恢复绑定")
        } catch {
            // Failure stops refresh and requires explicit Series Switch — no failover.
            // Offer backup candidates when any exist (still user-confirmed).
            snapshot.confirmedBinding = binding
            await markBindingFaultAndOfferBackups(
                "持久绑定的提供方不可用（\(binding.providerDisplayName)）：\((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)。"
            )
            throw error
        }
        await setExchange(binding.exchangeOrVenue)
        await subscribe(symbol: binding.sourceSymbol, timeframe: binding.timeframe)
        if var sub = snapshot.activeSubscription {
            sub.symbolAlias = alias
            sub.marketSeries = binding.marketSeries
            sub.providerID = binding.providerID
            sub.providerTrustTier = binding.providerTrustTier
            snapshot.activeSubscription = sub
        }
        snapshot.confirmedBinding = binding
        snapshot.bindingFault = nil
        if previousProvider != nil, previousProvider != binding.providerID {
            snapshot.lastSeriesSwitch = SeriesSwitchEvent(
                previousProviderID: previousProvider,
                newProviderID: binding.providerID,
                alias: alias,
                timeframe: timeframe,
                switchedAtUTC: clock.now,
                expiresPreviousPlan: true
            )
        }
        refreshBindingFlags()
        snapshot.statusMessage =
            "已恢复 Series Binding：\(binding.displaySummary)"
        return binding
    }

    /// Explicit Series Switch to another candidate (expires previous plan).
    @discardableResult
    func switchSeries(to candidate: ProviderCandidateSummary, alias: String) async throws -> ConfirmedSeriesBinding {
        try await confirmBinding(candidate: candidate, alias: alias)
    }

    /// Clear confirmed binding (does not auto-select another provider).
    func clearConfirmedBinding() {
        snapshot.confirmedBinding = nil
        refreshBindingFlags()
        snapshot.statusMessage = "已清除 Series Binding"
    }

    /// Enter or refresh Provider Rate-Limit Pause (ADR-0052 / ADR-0055).
    /// - Inferred pauses always use the local fixed backoff ladder (60s / 300s / 900s).
    /// - Provider-reported pauses honor `retryAfterSeconds` when present, else the ladder.
    /// Does not switch provider and does not schedule missed Analysis Run backfill.
    func enterRateLimitPause(
        providerID: String,
        reason: String,
        retryAfterSeconds: TimeInterval?,
        isInferred: Bool = false
    ) {
        rateLimitStrikeCount += 1
        let ladder = ProviderRateLimitPolicy.localBackoffSeconds(forStrike: rateLimitStrikeCount)
        let wait: TimeInterval
        if isInferred {
            wait = ladder
        } else {
            wait = retryAfterSeconds ?? ladder
        }
        let recovery = clock.now.addingTimeInterval(wait)
        snapshot.rateLimitPause = ProviderRateLimitPause(
            providerID: providerID,
            reason: reason,
            recoveryTimeUTC: recovery,
            pausedAtUTC: clock.now,
            isInferred: isInferred,
            localBackoffSeconds: wait
        )
        analysisPausedByRateLimit = true
        snapshot.statusMessage = snapshot.rateLimitPause?.displayLine(at: clock.now) ?? reason
        snapshot.lastError = reason
    }

    /// Clear rate-limit pause when wait elapsed; does not switch provider or backfill runs.
    @discardableResult
    func clearRateLimitPauseIfRecovered() -> Bool {
        guard let pause = snapshot.rateLimitPause else { return true }
        if pause.isActive(at: clock.now) {
            return false
        }
        snapshot.rateLimitPause = nil
        analysisPausedByRateLimit = false
        // Keep strike count so a re-entry advances the ladder; successful fetch resets it.
        snapshot.statusMessage = "限流已恢复，可继续行情刷新（不会自动补做错过的分析）"
        return true
    }

    /// Mark binding fault without switching provider (ADR-0041 / ADR-0048).
    /// Prefer `markBindingFaultAndOfferBackups` when a confirmed binding exists so the
    /// product can name backup candidates (still user-driven Series Switch).
    func markBindingFault(_ message: String) {
        snapshot.bindingFault = message
        snapshot.lastError = message
        snapshot.statusMessage = message
        // Clear prior backup offer only when a raw fault is stamped without discovery.
        // Callers that want discovery should use markBindingFaultAndOfferBackups.
        if snapshot.backupCandidatesOnFault.isEmpty {
            snapshot.noBackupProviderAvailable = false
        }
        refreshBindingFlags()
    }

    private func refreshBindingFlags() {
        guard let binding = snapshot.confirmedBinding,
              let sub = snapshot.activeSubscription
        else {
            snapshot.hasConfirmedBindingForActiveSeries = false
            return
        }
        let sameProvider = binding.providerID == sub.providerID
        let sameSymbol = binding.sourceSymbol.uppercased() == sub.marketSeries.instrument.sourceSymbol.uppercased()
            || binding.sourceSymbol.uppercased() == sub.symbolAlias.uppercased()
        let sameTF = binding.timeframe == sub.timeframe
        snapshot.hasConfirmedBindingForActiveSeries = sameProvider && sameSymbol && sameTF && snapshot.bindingFault == nil
    }

    private func activateProvider(providerID: String, reason: String) async throws {
        let catalog = registry.catalog()
        guard let descriptor = catalog.first(where: { $0.id == providerID }) else {
            throw MarketDataProviderRegistryError.unknownProvider(providerID)
        }
        // Already on this provider and connected.
        if snapshot.activeProviderID == providerID, activeSource != nil, snapshot.isConnected {
            preferredProviderID = providerID
            return
        }
        if let activeSource {
            await activeSource.disconnect()
        }
        activeSource = nil
        snapshot.connection = .connecting
        snapshot.statusMessage = "\(reason)：连接 \(descriptor.displayName)…"
        do {
            let source = try registry.makeAdapter(providerID: providerID)
            try await source.connect()
            activeSource = source
            preferredProviderID = providerID
            snapshot.activeProviderID = providerID
            snapshot.activeProviderTrustTier = descriptor.trustTier
            snapshot.connection = .connected
            snapshot.lastError = nil
            snapshot.bindingFault = nil
            if probeHandler != nil {
                await source.setProbeStatusHandler { [weak self] text in
                    Task { await self?.handleProbeStatus(text) }
                }
            }
            snapshot.statusMessage = "已连接 \(descriptor.displayName) [\(descriptor.trustTier.displayName)]"
        } catch {
            let message = (error as? DataSourceError)?.message
                ?? (error as? LocalizedError)?.errorDescription
                ?? error.localizedDescription
            snapshot.connection = .failed(message)
            snapshot.lastError = message
            snapshot.statusMessage = "连接失败：\(message)"
            activeSource = nil
            throw error
        }
    }

    private static func tradingViewCandidate(
        query: String,
        timeframe: String,
        exchange: String,
        descriptor: MarketDataProviderDescriptor
    ) -> ProviderCandidateSummary {
        let session = MarketSessionDefaults.sessionRules(forExchange: exchange)
        let asset = MarketSessionDefaults.assetClassHint(forExchange: exchange)
        return ProviderCandidateSummary(
            id: "\(descriptor.id)|\(exchange)|\(query)|\(timeframe)",
            providerID: descriptor.id,
            providerDisplayName: descriptor.displayName,
            providerTrustTier: descriptor.trustTier,
            limitationSummary: descriptor.limitationSummary,
            displayLabel: query,
            exchangeOrVenue: exchange,
            sourceSymbol: query,
            timeframe: timeframe,
            intervalKind: .native,
            derivationSourceTimeframe: nil,
            latestClosedBarTimeUTC: nil,
            delaySeconds: nil,
            continuity: .unknown,
            requiresCredential: false,
            requiresPaidAccess: false,
            ianaTimeZone: session.ianaTimeZone,
            sessionKey: session.sessionKey,
            priceAdjustmentPolicy: defaultPriceAdjustmentPolicy(timeframe: timeframe, assetClass: asset),
            note: "非官方兼容；需用户确认后才能分析"
        )
    }

    /// Build resolved Market Series identity from subscription fields.
    /// `alias` is never written into the series identity.
    func resolveMarketSeries(
        alias: String,
        sourceSymbol: String? = nil,
        exchange: String,
        timeframe: String,
        providerID: String,
        priceAdjustmentPolicy: PriceAdjustmentPolicy? = nil
    ) -> MarketSeries {
        let resolvedSymbol = (sourceSymbol?.isEmpty == false ? sourceSymbol! : alias)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return makeMarketSeries(
            providerID: providerID,
            exchangeOrVenue: exchange,
            sourceSymbol: resolvedSymbol,
            timeframe: timeframe,
            priceAdjustmentPolicy: priceAdjustmentPolicy
        )
    }

    /// Run the Data-Quality Gate on the latest bars for a resolved series.
    /// Result is stored on the coordination snapshot for observation.
    func evaluateDataQuality(
        barsRaw: [KlineBar]? = nil,
        series: MarketSeries? = nil,
        requiredClosedBarCount: Int
    ) -> DataQualityGateResult {
        let bars = barsRaw ?? snapshot.latestBars
        let resolvedSeries: MarketSeries
        if let series {
            resolvedSeries = series
        } else if let sub = snapshot.activeSubscription {
            resolvedSeries = sub.marketSeries
        } else {
            let empty = makeMarketSeries(
                providerID: snapshot.activeProviderID ?? "unknown",
                exchangeOrVenue: "",
                sourceSymbol: "",
                timeframe: ""
            )
            let result = DataQualityGate.evaluate(
                barsRaw: bars,
                series: empty,
                trustTier: snapshot.activeProviderTrustTier ?? .unofficial,
                requiredClosedBarCount: requiredClosedBarCount,
                now: clock.now,
                calendar: calendar,
                captureDelaySeconds: snapshot.lastCaptureDelaySeconds,
                adjustmentEpochUTC: snapshot.lastAdjustmentEpochUTC
            )
            snapshot.lastQualityEvaluation = result
            return result
        }
        let tier = snapshot.activeProviderTrustTier
            ?? (resolvedSeries.instrument.providerID == MarketDataProviderID.tradingViewCompat
                ? .unofficial
                : .unofficial)
        let result = DataQualityGate.evaluate(
            barsRaw: bars,
            series: resolvedSeries,
            trustTier: tier,
            requiredClosedBarCount: requiredClosedBarCount,
            now: clock.now,
            calendar: calendar,
            captureDelaySeconds: snapshot.lastCaptureDelaySeconds,
            adjustmentEpochUTC: snapshot.lastAdjustmentEpochUTC
        )
        snapshot.lastQualityEvaluation = result
        return result
    }

    /// Attempt same-provider interval derivation (ADR-0049).
    func deriveInterval(
        lowerBars: [KlineBar],
        sourceTimeframe: String,
        targetTimeframe: String,
        instrument: MarketInstrument,
        session: MarketSessionRules,
        priceAdjustmentPolicy: PriceAdjustmentPolicy
    ) -> Result<DerivedMarketSeriesResult, UnsupportedDerivedInterval> {
        let result = IntervalDerivation.derive(
            lowerBars: lowerBars,
            sourceTimeframe: sourceTimeframe,
            targetTimeframe: targetTimeframe,
            baseInstrument: instrument,
            session: session,
            priceAdjustmentPolicy: priceAdjustmentPolicy,
            calendar: calendar,
            nowMs: Int(clock.now.timeIntervalSince1970 * 1000)
        )
        switch result {
        case .success(let derived):
            snapshot.lastDerivationNote =
                "Derived Market Series \(derived.series.timeframe) from \(sourceTimeframe) (\(MarketSeriesDerivation.currentRuleVersion)); \(derived.bars.count) bars"
        case .failure(let error):
            snapshot.lastDerivationNote = "Unsupported Derived Interval: \(error.localizedDescription)"
        }
        return result
    }

    /// Fetch lower-timeframe evidence with a separate adapter from the currently confirmed
    /// provider. The active chart subscription is never switched, and no fallback provider
    /// is attempted. Returns nil when this provider has no strictly lower supported interval.
    func fetchReplayLowerTimeframeEvidence(
        seriesIdentityKey: String,
        parentBarsNewestFirst: [KlineBar],
        ambiguousParentOpenTimes: [Double],
        maxFetchBars: Int = 5_000
    ) async throws -> ReplayLowerTimeframeEvidence? {
        guard snapshot.hasConfirmedBindingForActiveSeries,
              let binding = snapshot.confirmedBinding else {
            throw ReplayLowerTimeframeEvidenceError.confirmedBindingRequired
        }
        guard binding.marketSeries.identityKey == seriesIdentityKey else {
            throw ReplayLowerTimeframeEvidenceError.seriesMismatch
        }
        guard !ambiguousParentOpenTimes.isEmpty, maxFetchBars > 0 else { return nil }

        let adapter = try registry.makeAdapter(providerID: binding.providerID)
        let parentSeconds = Self.replayParentDurationSeconds(
            timeframe: binding.timeframe,
            parentBarsNewestFirst: parentBarsNewestFirst
        )
        let supportedLower = adapter.supportedTimeframes().compactMap { timeframe -> (String, Int)? in
            guard let seconds = timeframeToSeconds(timeframe), seconds < parentSeconds else {
                return nil
            }
            // Never compare a plan expressed in adjusted prices with raw intraday bars (or
            // vice versa). If the provider cannot supply the same policy, ambiguity remains.
            guard Self.replayNativeAdjustmentPolicy(
                providerID: binding.providerID,
                timeframe: timeframe,
                exchangeOrVenue: binding.exchangeOrVenue
            ) == binding.priceAdjustmentPolicy else { return nil }
            return (timeframe, seconds)
        }.sorted { $0.1 < $1.1 }
        guard !supportedLower.isEmpty else { return nil }

        let closedParents = parentBarsNewestFirst.filter(\.closed).sorted { $0.tsOpen < $1.tsOpen }
        guard let latestParent = closedParents.last,
              let oldestAmbiguous = ambiguousParentOpenTimes.min() else { return nil }
        let spanSeconds = max(
            parentSeconds,
            Int(ceil((latestParent.tsOpen - oldestAmbiguous) / 1_000.0)) + parentSeconds
        )
        // Prefer the finest interval that still covers the ambiguous bar within the
        // bounded request. This keeps resolution high without an unbounded history pull.
        let selected = supportedLower.first { candidate in
            Int(ceil(Double(spanSeconds) / Double(candidate.1))) + 8 <= maxFetchBars
        } ?? supportedLower.last!
        let requestCount = min(
            maxFetchBars,
            max(16, Int(ceil(Double(spanSeconds) / Double(selected.1))) + 8)
        )

        // ADR-0058: Plan Replay must not re-fetch bars for a forward-adjusted series.
        // Corporate actions rewrite historical OHLC on the provider side; a later pull of
        // the same calendar bars can change Primary Replay P&L for an already-stored plan.
        // Live subsequent bars from the confirmed binding's refresh stream remain admissible
        // because they are new observations, not a re-pull of captured history.
        if binding.priceAdjustmentPolicy == .forwardAdjusted {
            return nil
        }

        do {
            try await adapter.connect()
            await adapter.setExchange(binding.exchangeOrVenue)
            await adapter.subscribe(symbol: binding.sourceSymbol, timeframe: selected.0)
            let lowerBars = try await adapter.latestSnapshot(requestCount).filter(\.closed)
            await adapter.unsubscribe()
            await adapter.disconnect()

            var grouped: [Double: [KlineBar]] = [:]
            for requestedOpen in ambiguousParentOpenTimes {
                guard let parentIndex = closedParents.firstIndex(where: {
                    abs($0.tsOpen - requestedOpen) < 0.5
                }) else { continue }
                let start = closedParents[parentIndex].tsOpen
                let end = parentIndex + 1 < closedParents.count
                    ? closedParents[parentIndex + 1].tsOpen
                    : start + Double(parentSeconds * 1_000)
                let withinParent = lowerBars.filter {
                    $0.tsOpen >= start && $0.tsOpen < end
                }.sorted { $0.tsOpen < $1.tsOpen }
                if !withinParent.isEmpty {
                    grouped[start] = withinParent
                }
            }
            return ReplayLowerTimeframeEvidence(
                providerID: binding.providerID,
                sourceTimeframe: selected.0,
                priceAdjustmentPolicy: binding.priceAdjustmentPolicy,
                barsByParentOpenTimeUTCMs: grouped
            )
        } catch {
            await adapter.unsubscribe()
            await adapter.disconnect()
            throw error
        }
    }

    /// Actual native adjustment behavior of shipped adapters. Eastmoney daily+
    /// uses fqt=1 (forward-adjusted). Unknown/fake adapters follow the repository's
    /// declared default so tests and future adapters fail closed when an adjusted parent
    /// has no equally adjusted lower interval.
    private static func replayNativeAdjustmentPolicy(
        providerID: String,
        timeframe: String,
        exchangeOrVenue: String
    ) -> PriceAdjustmentPolicy {
        let asset = MarketSessionDefaults.assetClassHint(forExchange: exchangeOrVenue)
        guard asset == .equity else { return .rawAsTraded }
        if providerID == MarketDataProviderID.eastmoneyAShare
            || providerID == MarketDataProviderID.eastmoneyHongKong
            || providerID == MarketDataProviderID.eastmoneyUS
            || providerID == MarketDataProviderID.tencentAShare
            || providerID == MarketDataProviderID.tencentHongKong
            || providerID == MarketDataProviderID.tencentUS {
            // ADR-0050: Eastmoney / Tencent equities — intraday raw / daily+ forward-adjusted.
            return isIntradayTimeframe(timeframe) ? .rawAsTraded : .forwardAdjusted
        }
        return defaultPriceAdjustmentPolicy(timeframe: timeframe, assetClass: asset)
    }

    /// Recover a historical window containing a required source bar. Providers with a
    /// bounded latest endpoint can expose `HistoricalMarketDataPaging`; pages are walked
    /// backward on the same active adapter and binding, with no provider fallback.
    func historicalSnapshot(
        includingOpenTimeUTCMs requiredOpen: Double,
        maxBars: Int = 100_000,
        pageSize: Int = 1_000
    ) async throws -> [KlineBar] {
        guard snapshot.hasConfirmedBindingForActiveSeries,
              let binding = snapshot.confirmedBinding,
              let source = activeSource else {
            throw ReplayLowerTimeframeEvidenceError.confirmedBindingRequired
        }
        let identity = binding.marketSeries.identityKey
        let boundedMax = max(1, maxBars)
        var aggregate = snapshot.latestBars.filter(\.closed)
        if aggregate.isEmpty {
            aggregate = try await source.latestSnapshot(min(boundedMax, max(2, pageSize)))
                .filter(\.closed)
        }

        func containsRequired(_ bars: [KlineBar]) -> Bool {
            bars.contains { abs($0.tsOpen - requiredOpen) < 0.5 }
        }

        if !containsRequired(aggregate),
           let paging = source as? any HistoricalMarketDataPaging {
            var seen = Set(aggregate.map { Int64($0.tsOpen.rounded()) })
            var oldest = aggregate.map(\.tsOpen).min()
            while aggregate.count < boundedMax, let before = oldest {
                let page = try await paging.historicalSnapshot(
                    endingBeforeOpenTimeUTCMs: before,
                    limit: min(max(2, pageSize), boundedMax - aggregate.count)
                ).filter(\.closed)
                let novel = page.filter { seen.insert(Int64($0.tsOpen.rounded())).inserted }
                guard !novel.isEmpty else { break }
                aggregate.append(contentsOf: novel)
                oldest = aggregate.map(\.tsOpen).min()
                if containsRequired(novel) { break }
            }
        } else if !containsRequired(aggregate) {
            // Provider-specific adapters may honor a large request directly.
            aggregate = try await source.latestSnapshot(boundedMax).filter(\.closed)
        }

        guard snapshot.hasConfirmedBindingForActiveSeries,
              snapshot.confirmedBinding?.marketSeries.identityKey == identity else {
            throw ReplayLowerTimeframeEvidenceError.seriesMismatch
        }
        return aggregate.sorted { $0.tsOpen > $1.tsOpen }
    }

    private static func replayParentDurationSeconds(
        timeframe: String,
        parentBarsNewestFirst: [KlineBar]
    ) -> Int {
        if let seconds = timeframeToSeconds(timeframe) { return seconds }
        let opens = parentBarsNewestFirst.filter(\.closed).map(\.tsOpen).sorted()
        let positiveGaps = zip(opens, opens.dropFirst()).compactMap { earlier, later -> Int? in
            let seconds = Int(((later - earlier) / 1_000.0).rounded())
            return seconds > 0 ? seconds : nil
        }.sorted()
        if !positiveGaps.isEmpty { return positiveGaps[positiveGaps.count / 2] }
        return 30 * 86_400
    }

    // MARK: MarketDataSource — lifecycle

    func connect() async throws {
        snapshot.connection = .connecting
        snapshot.lastError = nil
        snapshot.statusMessage = "正在连接数据源…"

        let catalog = registry.catalog()
        // Prefer user selection; fall back to first catalog entry (Official-first portfolio).
        // Never silently switch after a failure (ADR-0041).
        let providerID = preferredProviderID
            ?? snapshot.confirmedBinding?.providerID
            ?? catalog.first?.id
        guard let providerID,
              catalog.contains(where: { $0.id == providerID })
        else {
            let message = "无可用行情提供方"
            snapshot.connection = .failed(message)
            snapshot.lastError = message
            snapshot.statusMessage = message
            throw DataSourceError.fatal(message)
        }

        do {
            try await activateProvider(providerID: providerID, reason: "连接")
        } catch is CancellationError {
            snapshot.connection = .disconnected
            snapshot.statusMessage = "连接已取消"
            throw CancellationError()
        } catch {
            throw error
        }
    }

    func disconnect() async {
        if let activeSource {
            await activeSource.disconnect()
        }
        activeSource = nil
        snapshot.connection = .disconnected
        snapshot.activeSubscription = nil
        snapshot.latestBars = []
        snapshot.probeStatus = ""
        snapshot.statusMessage = "已断开"
        snapshot.activeProviderID = nil
        snapshot.activeProviderTrustTier = nil
        // Keep confirmedBinding identity visible after disconnect for restore UX.
        refreshBindingFlags()
    }

    nonisolated func supportedTimeframes() -> [String] {
        // Transitional: match TradingView-supported set so UI pickers stay stable.
        TradingViewSource.timeframeResolutions.map(\.tf)
    }

    nonisolated func listSymbols() -> [String] {
        ["XAUUSD", "GOLD", "600519", "000001", "1810", "700", "小米集团", "腾讯控股", "EURUSD", "GBPUSD"]
    }

    func subscribe(symbol: String, timeframe: String) async {
        guard let activeSource else {
            snapshot.lastError = "尚未连接行情提供方"
            snapshot.statusMessage = "尚未连接"
            return
        }
        let trimmed = symbol.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !timeframe.isEmpty else {
            snapshot.lastError = "订阅需要品种与周期"
            snapshot.statusMessage = "订阅无效"
            return
        }
        await activeSource.subscribe(symbol: trimmed, timeframe: timeframe)
        let resolved = await activeSource.resolvedExchange
        let providerID = snapshot.activeProviderID ?? MarketDataProviderID.tradingViewCompat
        let tier = snapshot.activeProviderTrustTier ?? .unofficial
        let venue = resolved.isEmpty ? pendingExchange : resolved
        // Alias stays user input; source symbol is the resolved code when known.
        let series = makeMarketSeries(
            providerID: providerID,
            exchangeOrVenue: venue,
            sourceSymbol: trimmed,
            timeframe: timeframe
        )
        // Prefer confirmed binding identity when it matches alias/timeframe.
        let seriesIdentity: MarketSeries
        if let binding = snapshot.confirmedBinding,
           binding.timeframe == timeframe,
           (binding.alias.uppercased() == trimmed.uppercased()
            || binding.sourceSymbol.uppercased() == trimmed.uppercased()) {
            seriesIdentity = binding.marketSeries
        } else {
            seriesIdentity = series
        }
        snapshot.activeSubscription = ActiveMarketSubscription(
            providerID: providerID,
            providerTrustTier: tier,
            symbolAlias: trimmed,
            timeframe: timeframe,
            exchange: pendingExchange,
            resolvedExchange: resolved,
            marketSeries: seriesIdentity
        )
        snapshot.lastQualityEvaluation = nil
        snapshot.lastDerivationNote = nil
        snapshot.statusMessage = "已订阅 \(trimmed) \(timeframe) · \(seriesIdentity.session.ianaTimeZone)"
        snapshot.lastError = nil
        refreshBindingFlags()
    }

    func unsubscribe() async {
        if let activeSource {
            await activeSource.unsubscribe()
        }
        snapshot.activeSubscription = nil
        snapshot.latestBars = []
        snapshot.probeStatus = ""
        snapshot.statusMessage = "已取消订阅"
        refreshBindingFlags()
    }

    func latestSnapshot(_ n: Int) async throws -> [KlineBar] {
        // Rate-limit pause: allow refresh only after recovery; never switch provider.
        if let pause = snapshot.rateLimitPause {
            if pause.isActive(at: clock.now) {
                let message = pause.displayLine(at: clock.now)
                snapshot.lastError = message
                snapshot.statusMessage = message
                throw DataSourceError.rateLimited(
                    reason: pause.reason,
                    retryAfterSeconds: pause.remainingWaitSeconds(at: clock.now)
                )
            } else {
                _ = clearRateLimitPauseIfRecovered()
            }
        }
        if let fault = snapshot.bindingFault {
            snapshot.lastError = fault
            throw DataSourceError.fatal(fault)
        }
        guard let activeSource else {
            let message = "尚未连接行情提供方"
            snapshot.lastError = message
            throw DataSourceError.transient(message)
        }
        do {
            let bars = try await activeSource.latestSnapshot(n)
            snapshot.latestBars = bars
            // Successful fetch after recovery: reset ladder strike (ADR-0055).
            rateLimitStrikeCount = 0
            // ADR-0058: harvest optional capture delay / adjustment epoch from the adapter.
            if let meta = activeSource as? any MarketFetchMetadataProviding {
                snapshot.lastCaptureDelaySeconds = await meta.lastCaptureDelaySeconds
                snapshot.lastAdjustmentEpochUTC = await meta.lastAdjustmentEpochUTC
            } else {
                snapshot.lastCaptureDelaySeconds = nil
                snapshot.lastAdjustmentEpochUTC = nil
            }
            if var sub = snapshot.activeSubscription {
                let resolved = await activeSource.resolvedExchange
                sub.resolvedExchange = resolved
                // Keep Market Series identity aligned with resolved venue (same provider only).
                let venue = resolved.isEmpty ? sub.exchange : resolved
                if sub.marketSeries.instrument.exchangeOrVenue != venue {
                    sub.marketSeries = makeMarketSeries(
                        providerID: sub.providerID,
                        exchangeOrVenue: venue,
                        sourceSymbol: sub.marketSeries.instrument.sourceSymbol,
                        timeframe: sub.timeframe,
                        priceAdjustmentPolicy: sub.marketSeries.priceAdjustmentPolicy,
                        session: sub.marketSeries.session
                    )
                }
                snapshot.activeSubscription = sub
            }
            snapshot.lastError = nil
            if let sub = snapshot.activeSubscription {
                let msg = snapshot.statusMessage
                if msg.isEmpty || msg.hasPrefix("取数失败") || msg.hasPrefix("已订阅")
                    || msg.hasPrefix("限流") || msg.hasPrefix("推断限流") {
                    let tier = sub.providerTrustTier.displayName
                    snapshot.statusMessage =
                        "实时刷新中（\(sub.symbolAlias) \(sub.timeframe) · \(sub.providerID) [\(tier)] · \(sub.marketSeries.session.ianaTimeZone)）"
                }
            }
            refreshBindingFlags()
            return bars
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as DataSourceError {
            if case .rateLimited(let reason, let seconds) = error {
                let inferred = reason.contains("推断限流")
                enterRateLimitPause(
                    providerID: snapshot.activeProviderID ?? preferredProviderID ?? "unknown",
                    reason: reason,
                    retryAfterSeconds: seconds,
                    isInferred: inferred
                )
            } else {
                let message = error.message
                snapshot.lastError = message
                snapshot.statusMessage = "取数失败"
                // Provider failure: stop and require explicit Series Switch — no failover.
                // Offer named backup candidates when the instrument is covered elsewhere.
                if case .fatal = error {
                    await markBindingFaultAndOfferBackups("提供方故障：\(message)。")
                }
            }
            throw error
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            snapshot.lastError = message
            snapshot.statusMessage = "取数失败"
            throw error
        }
    }

    func setExchange(_ exchange: String) async {
        let normalized = exchange.trimmingCharacters(in: .whitespaces).uppercased()
        pendingExchange = normalized
        if let activeSource {
            await activeSource.setExchange(normalized)
        }
        if var sub = snapshot.activeSubscription {
            sub.exchange = normalized
            if let activeSource {
                sub.resolvedExchange = await activeSource.resolvedExchange
            }
            let venue = sub.resolvedExchange.isEmpty ? normalized : sub.resolvedExchange
            sub.marketSeries = makeMarketSeries(
                providerID: sub.providerID,
                exchangeOrVenue: venue,
                sourceSymbol: sub.marketSeries.instrument.sourceSymbol,
                timeframe: sub.timeframe,
                priceAdjustmentPolicy: sub.marketSeries.priceAdjustmentPolicy
            )
            snapshot.activeSubscription = sub
        }
    }

    var resolvedExchange: String {
        get async {
            if let activeSource {
                return await activeSource.resolvedExchange
            }
            return snapshot.activeSubscription?.resolvedExchange ?? ""
        }
    }

    func setProbeStatusHandler(_ handler: (@Sendable (String) -> Void)?) async {
        probeHandler = handler
        if let activeSource {
            await activeSource.setProbeStatusHandler { [weak self] text in
                Task { await self?.handleProbeStatus(text) }
            }
        }
    }

    private func handleProbeStatus(_ text: String) {
        snapshot.probeStatus = text
        if !text.isEmpty {
            snapshot.statusMessage = text
        }
        probeHandler?(text)
    }
}
