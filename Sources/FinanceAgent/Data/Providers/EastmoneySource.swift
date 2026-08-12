import Foundation

// MARK: - Market routing table (single source of truth)

/// Product exchange / venue → Eastmoney `secid` prefix mapping.
/// **This is the sole routing table** for market codes; call sites must not re-hardcode prefixes
/// (ticket 03). Search `QuoteID` already carries the correct prefix and is preferred as-is.
enum EastmoneyMarketRoute: String, Sendable, Equatable, CaseIterable {
    case sse
    case szse
    case hkex
    case nasdaq
    case nyse
    case amex

    /// Eastmoney market-code prefix used in `secid` (`1.600519`, `105.AAPL`, …).
    var secidPrefix: String {
        switch self {
        case .sse: return "1"
        case .szse: return "0"
        case .hkex: return "116"
        case .nasdaq: return "105"
        case .nyse: return "106"
        case .amex: return "107"
        }
    }

    /// Canonical exchange / venue label for Series Binding identity.
    var venue: String {
        switch self {
        case .sse: return "SSE"
        case .szse: return "SZSE"
        case .hkex: return "HKEX"
        case .nasdaq: return "NASDAQ"
        case .nyse: return "NYSE"
        case .amex: return "AMEX"
        }
    }

    /// Which market-scoped descriptor admits this route.
    var market: EastmoneyMarket {
        switch self {
        case .sse, .szse: return .aShare
        case .hkex: return .hongKong
        case .nasdaq, .nyse, .amex: return .us
        }
    }

    /// Single prefix → route table. Includes the alternate HK code `128`.
    static let bySecidPrefix: [String: EastmoneyMarketRoute] = [
        "1": .sse,
        "0": .szse,
        "116": .hkex,
        "128": .hkex,
        "105": .nasdaq,
        "106": .nyse,
        "107": .amex,
    ]

    /// Exchange / venue aliases (and common suffixes) → route.
    static let byExchangeAlias: [String: EastmoneyMarketRoute] = [
        "SSE": .sse, "SH": .sse, "SS": .sse,
        "SZSE": .szse, "SZ": .szse,
        "HKEX": .hkex, "HK": .hkex, "HKG": .hkex,
        "NASDAQ": .nasdaq, "NSQ": .nasdaq,
        "NYSE": .nyse, "NYS": .nyse,
        "AMEX": .amex, "ASE": .amex, "NYSEARCA": .amex, "ARCA": .amex,
    ]

    static func route(forSecidPrefix prefix: String) -> EastmoneyMarketRoute? {
        bySecidPrefix[prefix]
    }

    static func route(forExchange exchange: String) -> EastmoneyMarketRoute? {
        let key = exchange.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return byExchangeAlias[key]
    }

    /// Build `secid` when exchange is known. Prefer search `QuoteID` when present.
    static func secid(code: String, exchange: String) -> String? {
        guard let route = route(forExchange: exchange), !code.isEmpty else { return nil }
        return "\(route.secidPrefix).\(code)"
    }
}

// MARK: - Market scope (one vendor actor, multiple descriptors)

/// Market segment exposed by `EastmoneySource`. One vendor actor type; three descriptors
/// (A-share / HK / US) each hold their own session facts (ADR-0054 / ticket 03).
enum EastmoneyMarket: String, Sendable, Equatable, CaseIterable {
    case aShare = "a_share"
    case hongKong = "hong_kong"
    case us = "us"

    var providerID: String {
        switch self {
        case .aShare: return MarketDataProviderID.eastmoneyAShare
        case .hongKong: return MarketDataProviderID.eastmoneyHongKong
        case .us: return MarketDataProviderID.eastmoneyUS
        }
    }

    var displayName: String {
        switch self {
        case .aShare: return "东方财富·A股"
        case .hongKong: return "东方财富·港股"
        case .us: return "东方财富·美股"
        }
    }

    var session: MarketSessionRules {
        switch self {
        case .aShare:
            return MarketSessionRules(sessionKey: "cn_a_share", ianaTimeZone: "Asia/Shanghai")
        case .hongKong:
            return MarketSessionRules(sessionKey: "hk_equity", ianaTimeZone: "Asia/Hong_Kong")
        case .us:
            return MarketSessionRules(sessionKey: "us_equity", ianaTimeZone: "America/New_York")
        }
    }

    /// Search-result Classify values admitted for this market descriptor.
    var admittedClassify: Set<String> {
        switch self {
        case .aShare:
            return ["AStock", "A股", "Stock"]
        case .hongKong:
            return ["HKStock", "HK", "港股", "HKEquity"]
        case .us:
            return ["USStock", "US", "美股", "USEquity"]
        }
    }

    /// Secid prefixes admitted by this descriptor (from the single routing table).
    var admittedSecidPrefixes: Set<String> {
        Set(EastmoneyMarketRoute.allCases.filter { $0.market == self }.map(\.secidPrefix))
            .union(self == .hongKong ? ["128"] : [])
    }

    /// Daily session close as hours after local midnight (for capture-delay only).
    var dailySessionCloseHours: TimeInterval {
        switch self {
        case .aShare: return 15
        case .hongKong, .us: return 16
        }
    }

    /// Display samples only; real resolution always uses discoverCandidates.
    var sampleSymbols: [String] {
        switch self {
        case .aShare: return ["1.600519", "0.000001"]
        case .hongKong: return ["116.00700"]
        case .us: return ["105.AAPL", "106.BABA", "107.SPY"]
        }
    }
}

// MARK: - EastmoneySource

/// Unofficial Eastmoney market-data adapter (ADR-0054). No API key; HTTP via `MarketHTTPTransport`.
/// Symbol resolution uses the independent `MarketSymbolSearching` seam (default: Eastmoney suggest
/// with Tencent smartbox degradation — ADR-0056). Search never produces bars; after Series Binding
/// confirmation every kline request still goes only to this Market Data Provider (ADR-0041).
/// Never local market-regex guessing (ADR-0010 / ADR-0051). One actor = one market descriptor.
actor EastmoneySource: MarketDataSource, MarketSeriesDiscovering, MarketFetchMetadataProviding {
    static let adapterVersion = "eastmoney-v1"

    /// K-line history host.
    static let klineBaseURL = URL(string: "https://push2his.eastmoney.com")!
    /// Symbol suggest / search host (kept for tests / URL assertions; live search uses `symbolSearch`).
    static let searchBaseURL = URL(string: "https://searchapi.eastmoney.com")!

    // scraped constant, may break without notice — must match EastmoneySuggestSymbolSearch.searchToken
    static let searchToken = EastmoneySuggestSymbolSearch.searchToken

    /// Product timeframe → Eastmoney `klt` code (ADR-0050: intraday raw / daily+ forward-adjusted).
    static let timeframeToKlt: [String: String] = [
        "1m": "1",
        "5m": "5",
        "15m": "15",
        "30m": "30",
        "1h": "60",
        "1d": "101",
        "1w": "102",
        "1M": "103",
    ]

    /// fqt: 0=raw, 1=forward-adjusted (前复权), 2=backward-adjusted.
    static let fqtForwardAdjusted = "1"
    static let fqtRaw = "0"

    /// Eastmoney's intraday kline timestamps (`klines[].time` for `klt` 1/5/15/30/60) are
    /// **Beijing time (Asia/Shanghai) for every market, including US secids (105/106/107)** —
    /// this is a fact about the data source, not about the market being quoted. Confirmed
    /// against live US minute-bar responses on 2026-08-09 and 2026-08-10 (ticket 11): the
    /// wall-clock string `"2026-08-08 04:00"` for a `105.AAPL` 5m bar is the US market's
    /// 16:00 EDT closing-auction bar (`2026-08-07T20:00:00Z`), not `04:00 America/New_York`
    /// as the market descriptor's *display* timezone would suggest.
    ///
    /// Do **not** resolve intraday parsing back to `market.session.ianaTimeZone` — that was
    /// exactly ticket 11's bug (systematic 12h UTC offset on US intraday bars, corrupting
    /// session attribution, `captureDelaySeconds`, and Plan Replay entry points). The daily
    /// path is unaffected (pure `YYYY-MM-DD`, resolved against the market session's local
    /// midnight) and HK is unaffected (HKT is UTC+8, same offset as Beijing time).
    static let intradayParseTimeZone = "Asia/Shanghai"

    let market: EastmoneyMarket
    private let transport: any MarketHTTPTransport
    private let clock: any MarketClock
    /// Independent of MarketDataSource failure semantics (ADR-0056).
    private let symbolSearch: any MarketSymbolSearching
    /// Shared empty-response counter for transport-layer rate-limit inference (ADR-0055).
    /// The same counter both gates the N-threshold pause and is never used for silent retries.
    /// Used on **kline** paths only; search has its own evaluation inside the search module.
    private let rateLimitLedger = TransportRateLimitLedger()

    private var symbol = ""
    private var timeframe = ""
    private var exchange = ""
    private var resolved = ""
    private var probeHandler: (@Sendable (String) -> Void)?

    /// ADR-0058 metadata from the most recent successful kline fetch.
    private(set) var lastCaptureDelaySeconds: TimeInterval?
    private(set) var lastAdjustmentEpochUTC: Date?

    init(
        market: EastmoneyMarket = .aShare,
        transport: any MarketHTTPTransport = URLSessionMarketHTTPTransport(),
        clock: any MarketClock = SystemMarketClock(),
        symbolSearch: (any MarketSymbolSearching)? = nil
    ) {
        self.market = market
        self.transport = transport
        self.clock = clock
        // Default: Eastmoney suggest → Tencent smartbox on search failure only (ADR-0056).
        self.symbolSearch = symbolSearch
            ?? MarketSymbolSearchFactory.eastmoneyWithTencentDegrade(transport: transport)
    }

    // MARK: MarketDataSource

    func connect() async throws {
        // Credential-free public endpoints; connectivity is verified on first fetch/search.
        lastCaptureDelaySeconds = nil
        lastAdjustmentEpochUTC = nil
    }

    func disconnect() async {
        lastCaptureDelaySeconds = nil
        lastAdjustmentEpochUTC = nil
    }

    nonisolated func supportedTimeframes() -> [String] {
        ["1m", "5m", "15m", "30m", "1h", "1d", "1w", "1M"]
    }

    nonisolated func listSymbols() -> [String] {
        // Display samples only; real resolution always uses discoverCandidates.
        market.sampleSymbols
    }

    func subscribe(symbol: String, timeframe: String) async {
        // sourceSymbol is Eastmoney secid / QuoteID (e.g. "1.600519") from search — never guessed.
        self.symbol = symbol.trimmingCharacters(in: .whitespacesAndNewlines)
        self.timeframe = timeframe
        if let venue = Self.venue(fromSecid: self.symbol) {
            resolved = venue
        }
    }

    func unsubscribe() async {
        symbol = ""
        timeframe = ""
    }

    func setExchange(_ exchange: String) async {
        self.exchange = exchange.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if !self.exchange.isEmpty {
            resolved = self.exchange
        }
    }

    var resolvedExchange: String { resolved }

    func setProbeStatusHandler(_ handler: (@Sendable (String) -> Void)?) async {
        probeHandler = handler
    }

    func latestSnapshot(_ n: Int) async throws -> [KlineBar] {
        guard !symbol.isEmpty, !timeframe.isEmpty else {
            throw DataSourceError.transient("东方财富 未订阅品种/周期")
        }
        guard let klt = Self.timeframeToKlt[timeframe] else {
            throw DataSourceError.transient("东方财富 暂不支持周期 \(timeframe)")
        }
        let secid = Self.normalizeSecid(symbol)
        guard !secid.isEmpty else {
            throw DataSourceError.transient("东方财富 无效 secid：\(symbol)")
        }
        probeHandler?("东方财富 取数 \(secid) \(timeframe)…")

        let fqt = Self.fqt(for: timeframe)
        var components = URLComponents(
            url: Self.klineBaseURL.appendingPathComponent("api/qt/stock/kline/get"),
            resolvingAgainstBaseURL: false
        )!
        components.queryItems = [
            URLQueryItem(name: "secid", value: secid),
            URLQueryItem(name: "fields1", value: "f1,f2,f3,f4,f5"),
            URLQueryItem(name: "fields2", value: "f51,f52,f53,f54,f55,f56"),
            URLQueryItem(name: "klt", value: klt),
            URLQueryItem(name: "fqt", value: fqt),
            URLQueryItem(name: "end", value: "20500101"),
            URLQueryItem(name: "lmt", value: String(max(n + 1, 2))),
        ]
        guard let url = components.url else {
            throw DataSourceError.fatal("东方财富 K 线 URL 构造失败")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await transport.data(for: request)
        // ADR-0055: classify once — no silent re-issue. Empty streak shares the rate-limit counter.
        try rateLimitLedger.evaluate(response: response, data: data)
        try Self.throwIfHTTPError(response, data: data)

        let bars = try Self.parseKlines(
            data: data,
            timeframe: timeframe,
            limit: n,
            ianaTimeZone: market.session.ianaTimeZone
        )
        // Never silently return an empty series — DataQualityGate would misread it as a gap.
        if bars.isEmpty {
            throw DataSourceError.transient("东方财富 无 K 线（\(secid) \(timeframe)）")
        }
        rateLimitLedger.noteUsableResponse()

        if resolved.isEmpty, let venue = Self.venue(fromSecid: secid) {
            resolved = venue
        }

        // ADR-0058: record capture delay + adjustment epoch from this pull.
        let now = clock.now
        let newestClosed = bars.first(where: \.closed) ?? bars.first
        if let newest = newestClosed {
            lastCaptureDelaySeconds = Self.captureDelaySeconds(
                newestBar: newest,
                timeframe: timeframe,
                ianaTimeZone: market.session.ianaTimeZone,
                dailySessionCloseHours: market.dailySessionCloseHours,
                now: now
            )
            if fqt == Self.fqtForwardAdjusted {
                // 复权基准日 = 返回序列最新一根 bar 的日期身份
                lastAdjustmentEpochUTC = Date(timeIntervalSince1970: newest.tsOpen / 1000.0)
            } else {
                lastAdjustmentEpochUTC = nil
            }
        } else {
            lastCaptureDelaySeconds = nil
            lastAdjustmentEpochUTC = nil
        }
        return bars
    }

    // MARK: MarketSeriesDiscovering

    func discoverCandidates(query: String, timeframe: String) async throws -> [ProviderCandidateSummary] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return [] }

        // Search module is independent of kline transport failures (ADR-0056).
        // On dual search failure this throws — never a silent empty candidate list.
        let rows = try await symbolSearch.searchSymbols(query: q, count: 20)
        return Self.candidates(
            from: rows,
            market: market,
            timeframe: timeframe
        )
    }

    /// Map search hits → Provider Candidate Summary cards isomorphic for any search source.
    /// Cards always attribute to **this** Market Data Provider (search degradation ≠ provider switch).
    static func candidates(
        from rows: [MarketSymbolSearchHit],
        market: EastmoneyMarket,
        timeframe: String
    ) -> [ProviderCandidateSummary] {
        let desc = InitialProviderPortfolio.descriptor(id: market.providerID)
            ?? MarketDataProviderDescriptor(
                id: market.providerID,
                displayName: market.displayName,
                trustTier: .unofficial,
                limitationSummary: "非官方接口，无服务保证，可能随时变更"
            )
        let session = market.session
        let policy = priceAdjustmentPolicy(for: timeframe)

        // Filter to this market descriptor; never guess exchange from local regex.
        // QuoteID secid prefix is authoritative when present (single routing table);
        // Classify is only a fallback when QuoteID is missing.
        let admitted = rows.filter { row in
            if !row.quoteID.isEmpty {
                return Self.secidBelongs(to: market, secid: row.quoteID)
            }
            return market.admittedClassify.contains(row.classify)
        }

        return admitted.prefix(12).map { row in
            let venue = venue(fromSecid: row.quoteID) ?? row.marketHint
            let label = row.name.isEmpty
                ? row.code
                : "\(row.code) · \(row.name)"
            return ProviderCandidateSummary(
                id: "\(market.providerID)|\(venue)|\(row.quoteID)|\(timeframe)",
                providerID: market.providerID,
                providerDisplayName: desc.displayName,
                providerTrustTier: desc.trustTier,
                limitationSummary: desc.limitationSummary,
                displayLabel: label,
                exchangeOrVenue: venue,
                // QuoteID is the kline secid — pass through without remapping.
                sourceSymbol: row.quoteID,
                timeframe: timeframe,
                intervalKind: timeframeToKlt[timeframe] != nil ? .native : .derived,
                derivationSourceTimeframe: nil,
                latestClosedBarTimeUTC: nil,
                delaySeconds: nil,
                continuity: .unknown,
                requiresCredential: false,
                requiresPaidAccess: false,
                ianaTimeZone: session.ianaTimeZone,
                sessionKey: session.sessionKey,
                priceAdjustmentPolicy: policy,
                note: row.classify.isEmpty ? nil : row.classify
            )
        }
    }

    // MARK: - Search (delegates to independent module; parse helpers kept for fixtures)

    typealias SearchRow = MarketSymbolSearchHit

    func searchRaw(query: String, count: Int = 20) async throws -> [SearchRow] {
        try await symbolSearch.searchSymbols(query: query, count: count)
    }

    // MARK: - Parsing (fixture-testable, no network)

    /// Parse kline JSON. Throws on rc != 0, non-JSON, or structurally empty klines.
    static func parseKlines(
        data: Data,
        timeframe: String,
        limit: Int,
        // Display/session timezone (market-scoped, e.g. America/New_York for US descriptors).
        // Used only for the **daily** path (session-day local midnight). Intraday parsing
        // never uses this — see `intradayParseTimeZone` for why.
        ianaTimeZone: String = "Asia/Shanghai"
    ) throws -> [KlineBar] {
        let obj: [String: Any]
        do {
            obj = try MarketHTTPJSON.decodeObject(data)
        } catch {
            throw DataSourceError.transient("东方财富 K 线响应不是 JSON 对象")
        }

        if let rc = obj["rc"] as? Int, rc != 0 {
            let msg = (obj["rt"] as? String)
                ?? (obj["msg"] as? String)
                ?? (obj["message"] as? String)
                ?? "rc=\(rc)"
            throw DataSourceError.transient("东方财富 K 线错误：\(msg)")
        }
        // Some payloads use string rc.
        if let rcStr = obj["rc"] as? String, let rc = Int(rcStr), rc != 0 {
            throw DataSourceError.transient("东方财富 K 线错误：rc=\(rcStr)")
        }

        guard let dataObj = obj["data"] as? [String: Any] else {
            // Explicit empty / missing data is an error, not a silent empty series.
            throw DataSourceError.transient("东方财富 K 线 data 缺失")
        }
        let klines = (dataObj["klines"] as? [String]) ?? []
        if klines.isEmpty {
            throw DataSourceError.transient("东方财富 K 线为空")
        }

        // Provider returns oldest-first; normalize to newest-first.
        var bars: [KlineBar] = []
        for (i, line) in klines.reversed().enumerated() {
            let parts = line.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
            // fields2: f51 time, f52 open, f53 close, f54 high, f55 low, f56 volume
            guard parts.count >= 6,
                  let o = Double(parts[1]),
                  let c = Double(parts[2]),
                  let h = Double(parts[3]),
                  let l = Double(parts[4]),
                  let v = Double(parts[5])
            else { continue }
            // Intraday timestamps are always Beijing time regardless of market (data-source
            // fact, not a market property — see `intradayParseTimeZone`); daily/weekly/monthly
            // timestamps are pure dates resolved against the market's session-day timezone.
            let parseZone = isIntradayTimeframe(timeframe) ? intradayParseTimeZone : ianaTimeZone
            let tsMs = parseBarTimeMs(parts[0], timeframe: timeframe, ianaTimeZone: parseZone)
            guard tsMs > 0 else { continue }
            var closed = true
            if i == 0, let left = secondsUntilBarCloses(tsOpenMs: tsMs, timeframe: timeframe), left > 0 {
                closed = false
            }
            bars.append(
                KlineBar(
                    seq: i + 1,
                    tsOpen: tsMs,
                    open: o,
                    high: h,
                    low: l,
                    close: c,
                    volume: v,
                    closed: closed
                ).normalized()
            )
            if bars.count >= limit { break }
        }
        if bars.isEmpty {
            throw DataSourceError.transient("东方财富 K 线解析后为空")
        }
        return bars
    }

    /// Fixture-testable parse; throws when `QuotationCodeTable` is missing (token / malformed).
    static func parseSearch(_ data: Data) throws -> [SearchRow] {
        try EastmoneySuggestSymbolSearch.parse(data)
    }

    /// HTTP error mapping. Rate-limit signals (429/403/body) go through ADR-0055 inference first.
    /// Prefer `rateLimitLedger.evaluate` on the request path so empty-response counts share state.
    static func throwIfHTTPError(_ response: HTTPURLResponse, data: Data) throws {
        if let signal = TransportRateLimitClassifier.detectImmediate(
            statusCode: response.statusCode,
            data: data
        ) {
            throw DataSourceError.rateLimited(
                reason: signal.inferredReasonZh,
                retryAfterSeconds: ProviderRateLimitPolicy.localBackoffSeconds(forStrike: 1)
            )
        }
        if response.statusCode >= 400 {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw DataSourceError.transient(
                "东方财富 HTTP \(response.statusCode)：\(body.prefix(200))"
            )
        }
    }

    // MARK: - Policy / helpers

    /// ADR-0050: daily and higher → forward-adjusted (fqt=1); intraday → raw (ticket 02).
    static func fqt(for timeframe: String) -> String {
        isIntradayTimeframe(timeframe) ? fqtRaw : fqtForwardAdjusted
    }

    static func priceAdjustmentPolicy(for timeframe: String) -> PriceAdjustmentPolicy {
        isIntradayTimeframe(timeframe) ? .rawAsTraded : .forwardAdjusted
    }

    /// Normalize user/binding symbol to Eastmoney secid. Accepts QuoteID (`1.600519`, `105.AAPL`)
    /// or exchange-suffixed forms (`600519.SH`, `00700.HK`). Uses the **single** market routing table.
    /// Does **not** guess market from a bare code — that requires search (ADR-0010 / 0051).
    /// Prefer search `QuoteID` when available (already carries 105/106/107 correctly).
    static func normalizeSecid(_ raw: String) -> String {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.contains(".") {
            let parts = s.split(separator: ".", maxSplits: 1).map(String.init)
            if parts.count == 2 {
                let a = parts[0]
                let b = parts[1]
                // Already secid: known market-code prefix from the routing table.
                if EastmoneyMarketRoute.route(forSecidPrefix: a) != nil {
                    return "\(a).\(b.uppercased())"
                }
                // Exchange-suffixed: "600519.SH" / "00700.HK" / "AAPL.NASDAQ"
                if let route = EastmoneyMarketRoute.route(forExchange: b) {
                    return "\(route.secidPrefix).\(a.uppercased())"
                }
                // US bare-suffix form sometimes appears as "AAPL.US" — cannot pick 105/106/107
                // without search QuoteID; leave for search rather than invent a prefix.
            }
        }
        // Bare code: return as-is; resolution requires search.
        return s
    }

    /// Venue for a secid, from the single market routing table (105→NASDAQ, 106→NYSE, 107→AMEX).
    static func venue(fromSecid secid: String) -> String? {
        let parts = secid.split(separator: ".", maxSplits: 1)
        guard let head = parts.first.map(String.init) else { return nil }
        return EastmoneyMarketRoute.route(forSecidPrefix: head)?.venue
    }

    /// Whether `secid` belongs to the given market descriptor (prefix table only).
    static func secidBelongs(to market: EastmoneyMarket, secid: String) -> Bool {
        let parts = secid.split(separator: ".", maxSplits: 1)
        guard let head = parts.first.map(String.init) else { return false }
        return market.admittedSecidPrefixes.contains(head)
    }

    /// Route for a known secid prefix, or nil when outside the table.
    static func route(forSecid secid: String) -> EastmoneyMarketRoute? {
        let parts = secid.split(separator: ".", maxSplits: 1)
        guard let head = parts.first.map(String.init) else { return nil }
        return EastmoneyMarketRoute.route(forSecidPrefix: head)
    }

    /// Parse Eastmoney time field to Canonical Bar Time (UTC epoch ms).
    /// Daily: `YYYY-MM-DD` → session-day open in the market IANA zone.
    /// Intraday: `YYYY-MM-DD HH:mm` (ticket 02).
    static func parseBarTimeMs(
        _ raw: String,
        timeframe: String,
        ianaTimeZone: String
    ) -> Double {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let tz = TimeZone(identifier: ianaTimeZone)
            ?? TimeZone(secondsFromGMT: 8 * 3600)
            ?? TimeZone(secondsFromGMT: 0)!
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = tz
        if isIntradayTimeframe(timeframe) {
            formatter.dateFormat = "yyyy-MM-dd HH:mm"
            if let d = formatter.date(from: trimmed) {
                return d.timeIntervalSince1970 * 1000
            }
            formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
            if let d = formatter.date(from: trimmed) {
                return d.timeIntervalSince1970 * 1000
            }
        }
        // Daily / weekly / monthly: date only.
        formatter.dateFormat = "yyyy-MM-dd"
        if let d = formatter.date(from: String(trimmed.prefix(10))) {
            return d.timeIntervalSince1970 * 1000
        }
        // Compact yyyyMMdd
        formatter.dateFormat = "yyyyMMdd"
        let compact = trimmed.replacingOccurrences(of: "-", with: "").prefix(8)
        if let d = formatter.date(from: String(compact)) {
            return d.timeIntervalSince1970 * 1000
        }
        return 0
    }

    /// Capture delay: wall-clock age since the latest closed bar's expected session close.
    /// Returns nil when the close instant cannot be inferred — never invent 0 as unknown (ADR-0058).
    /// Daily close hours are per-market (A-share 15:00, HK/US 16:00 local).
    static func captureDelaySeconds(
        newestBar: KlineBar,
        timeframe: String,
        ianaTimeZone: String,
        dailySessionCloseHours: TimeInterval = 15,
        now: Date
    ) -> TimeInterval? {
        let open = Date(timeIntervalSince1970: newestBar.tsOpen / 1000.0)
        let closedAt: Date
        if isIntradayTimeframe(timeframe) {
            guard let sec = timeframeToSeconds(timeframe) else { return nil }
            closedAt = open.addingTimeInterval(TimeInterval(sec))
        } else {
            // Daily bar open is local midnight; close is market session end in that zone.
            closedAt = open.addingTimeInterval(dailySessionCloseHours * 3600)
        }
        let delay = now.timeIntervalSince(closedAt)
        // Negative delay means clock/session ambiguity; treat as unknown rather than invent 0.
        return delay >= 0 ? delay : nil
    }
}
