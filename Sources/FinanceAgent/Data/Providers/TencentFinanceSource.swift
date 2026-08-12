import Foundation

// MARK: - Market scope (one vendor actor, multiple descriptors)

/// Market segment exposed by `TencentFinanceSource`. One vendor actor type; three descriptors
/// (A-share / HK / US) each hold their own session facts (ADR-0054 / ticket 07).
/// HK and US have no usable intraday on Tencent (HK confirmed 2026-08-10: `mkline` returns
/// `{"code":-1,"msg":"param error"}`; US confirmed 2026-08-09: `usminute` "Can't load
/// controller", `mkline` `param error`): both descriptors only admit daily+ (ticket 12).
enum TencentMarket: String, Sendable, Equatable, CaseIterable {
    case aShare = "a_share"
    case hongKong = "hong_kong"
    case us = "us"

    var providerID: String {
        switch self {
        case .aShare: return MarketDataProviderID.tencentAShare
        case .hongKong: return MarketDataProviderID.tencentHongKong
        case .us: return MarketDataProviderID.tencentUS
        }
    }

    var displayName: String {
        switch self {
        case .aShare: return "腾讯·A股"
        case .hongKong: return "腾讯·港股"
        case .us: return "腾讯·美股"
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

    /// Default limitation text on Provider Candidate Summary (ADR-0051).
    var limitationSummary: String {
        switch self {
        case .aShare:
            return "非官方接口，无服务保证，可能随时变更"
        case .hongKong, .us:
            return "非官方接口，无服务保证，可能随时变更；仅日线及以上，无日内数据"
        }
    }

    /// Whether this descriptor admits intraday timeframes. Only A-share does (ticket 12: HK and
    /// US intraday both fail on Tencent's real endpoints, so their descriptors must not claim it).
    var supportsIntraday: Bool { self == .aShare }

    /// Daily session close as hours after local midnight (capture-delay only).
    var dailySessionCloseHours: TimeInterval {
        switch self {
        case .aShare: return 15
        case .hongKong, .us: return 16
        }
    }

    /// Tencent market prefixes admitted by this descriptor (`sh`/`sz`/`hk`/`us`).
    var admittedPrefixes: Set<String> {
        switch self {
        case .aShare: return ["sh", "sz"]
        case .hongKong: return ["hk"]
        case .us: return ["us"]
        }
    }

    /// Display samples only; real resolution always uses discoverCandidates.
    var sampleSymbols: [String] {
        switch self {
        case .aShare: return ["sh600519", "sz000001"]
        case .hongKong: return ["hk00700"]
        case .us: return ["usAAPL", "usAAPL.OQ"]
        }
    }

    /// fqkline host path segment (A / HK / US each have their own endpoint).
    var fqklinePath: String {
        switch self {
        case .aShare: return "appstock/app/fqkline/get"
        case .hongKong: return "appstock/app/hkfqkline/get"
        case .us: return "appstock/app/usfqkline/get"
        }
    }

    /// Supported product timeframes for this descriptor.
    var supportedTimeframes: [String] {
        switch self {
        case .aShare:
            return ["1m", "5m", "15m", "30m", "1h", "1d", "1w", "1M"]
        case .hongKong, .us:
            return ["1d", "1w", "1M"]
        }
    }
}

// MARK: - Native symbol helpers

/// Tencent native symbols (`sh600519` / `hk00700` / `usAAPL.OQ`) ↔ Eastmoney secid routing.
/// Search hits often carry Eastmoney-compatible QuoteID; kline requests need the native form.
enum TencentNativeSymbol {
    /// Eastmoney secid prefix → Tencent market prefix.
    static let secidPrefixToTencent: [String: String] = [
        "1": "sh",
        "0": "sz",
        "116": "hk",
        "128": "hk",
        "105": "us",
        "106": "us",
        "107": "us",
    ]

    /// Tencent market prefix → primary venue label (US lacks exchange granularity in smartbox).
    static let prefixToVenue: [String: String] = [
        "sh": "SSE",
        "sz": "SZSE",
        "hk": "HKEX",
        "us": "US",
    ]

    /// Build native symbol from Tencent smartbox prefix + code.
    static func make(prefix: String, code: String) -> String? {
        let p = prefix.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var c = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !p.isEmpty, !c.isEmpty else { return nil }
        guard ["sh", "sz", "hk", "us"].contains(p) else { return nil }
        if p == "us" {
            c = c.uppercased()
        }
        return "\(p)\(c)"
    }

    /// Convert Eastmoney-compatible QuoteID / secid into a Tencent native symbol when possible.
    static func fromQuoteID(_ quoteID: String, code fallbackCode: String = "") -> String? {
        let s = quoteID.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = s.split(separator: ".", maxSplits: 1).map(String.init)
        guard parts.count == 2, let prefix = secidPrefixToTencent[parts[0]] else {
            if let parsed = parse(s) {
                return make(prefix: parsed.prefix, code: parsed.code)
            }
            return nil
        }
        let code = parts[1].isEmpty ? fallbackCode : parts[1]
        return make(prefix: prefix, code: code)
    }

    /// Parse a native or quasi-native symbol into (prefix, code). Accepts optional exchange suffix on US.
    static func parse(_ raw: String) -> (prefix: String, code: String)? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        let lower = s.lowercased()
        for p in ["sh", "sz", "hk", "us"] {
            if lower.hasPrefix(p) {
                let rest = String(s.dropFirst(p.count))
                guard !rest.isEmpty else { return nil }
                return (prefix: p, code: p == "us" ? rest.uppercased() : rest)
            }
        }
        return nil
    }

    static func venue(forNative native: String) -> String? {
        guard let parsed = parse(native) else { return nil }
        return prefixToVenue[parsed.prefix]
    }

    static func belongs(to market: TencentMarket, native: String) -> Bool {
        guard let parsed = parse(native) else { return false }
        return market.admittedPrefixes.contains(parsed.prefix)
    }
}

// MARK: - TencentFinanceSource

/// Unofficial Tencent Finance market-data adapter (ADR-0054 / ticket 07). No API key;
/// HTTP via `MarketHTTPTransport`. Backup to Eastmoney — never automatic failover (ADR-0041).
/// Symbol resolution via Tencent smartbox search; never local market-regex guessing.
/// One actor instance = one market descriptor.
actor TencentFinanceSource: MarketDataSource, MarketSeriesDiscovering, MarketFetchMetadataProviding {
    static let adapterVersion = "tencent-v1"

    /// Daily / weekly / monthly fqkline host (UTF-8 JSON).
    static let fqklineBaseURL = URL(string: "https://web.ifzq.gtimg.cn")!
    /// Intraday mkline host (UTF-8 JSON). US mkline is broken — never call for US.
    static let mklineBaseURL = URL(string: "https://ifzq.gtimg.cn")!
    /// Realtime quote host (GBK).
    static let quoteBaseURL = URL(string: "https://qt.gtimg.cn")!

    /// Product timeframe → Tencent period token.
    static let timeframeToPeriod: [String: String] = [
        "1m": "m1",
        "5m": "m5",
        "15m": "m15",
        "30m": "m30",
        "1h": "m60",
        "1d": "day",
        "1w": "week",
        "1M": "month",
    ]

    /// ADR-0050: daily+ → `qfq` (forward-adjusted); intraday → no adj suffix (raw).
    static let adjForward = "qfq"

    let market: TencentMarket
    private let transport: any MarketHTTPTransport
    private let clock: any MarketClock
    private let symbolSearch: any MarketSymbolSearching
    private let rateLimitLedger = TransportRateLimitLedger()

    private var symbol = ""
    private var timeframe = ""
    private var exchange = ""
    private var resolved = ""
    private var probeHandler: (@Sendable (String) -> Void)?

    private(set) var lastCaptureDelaySeconds: TimeInterval?
    private(set) var lastAdjustmentEpochUTC: Date?

    init(
        market: TencentMarket = .aShare,
        transport: any MarketHTTPTransport = URLSessionMarketHTTPTransport(),
        clock: any MarketClock = SystemMarketClock(),
        symbolSearch: (any MarketSymbolSearching)? = nil
    ) {
        self.market = market
        self.transport = transport
        self.clock = clock
        // Search is independent of MarketDataSource failure semantics (ADR-0056).
        // For Tencent as a market-data provider, smartbox is the primary search path
        // (not Eastmoney-with-degrade — that stack attributes cards to Eastmoney).
        self.symbolSearch = symbolSearch ?? TencentSmartboxSymbolSearch(transport: transport)
    }

    // MARK: MarketDataSource

    func connect() async throws {
        lastCaptureDelaySeconds = nil
        lastAdjustmentEpochUTC = nil
    }

    func disconnect() async {
        lastCaptureDelaySeconds = nil
        lastAdjustmentEpochUTC = nil
    }

    nonisolated func supportedTimeframes() -> [String] {
        // US advertises only 1d/1w/1M (ticket 07); A/HK include intraday.
        market.supportedTimeframes
    }

    nonisolated func listSymbols() -> [String] {
        market.sampleSymbols
    }

    func subscribe(symbol: String, timeframe: String) async {
        self.symbol = Self.normalizeSymbol(symbol)
        self.timeframe = timeframe
        if let venue = TencentNativeSymbol.venue(forNative: self.symbol) {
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
            throw DataSourceError.transient("腾讯财经 未订阅品种/周期")
        }

        // US intraday is broken on Tencent — reject before any HTTP call (ticket 07).
        try Self.preflight(market: market, timeframe: timeframe)

        let native = Self.normalizeSymbol(symbol)
        guard TencentNativeSymbol.belongs(to: market, native: native) else {
            throw DataSourceError.transient("腾讯财经 标的 \(native) 不属于 \(market.displayName)")
        }
        guard let period = Self.timeframeToPeriod[timeframe] else {
            throw DataSourceError.transient("腾讯财经 暂不支持周期 \(timeframe)")
        }

        probeHandler?("腾讯财经 取数 \(native) \(timeframe)…")

        let adj = Self.adjustmentSuffix(for: timeframe)
        let url = try Self.buildKlineURL(
            market: market,
            nativeSymbol: native,
            period: period,
            limit: max(n + 1, 2),
            adjustment: adj
        )
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await transport.data(for: request)
        try rateLimitLedger.evaluate(response: response, data: data)
        try Self.throwIfHTTPError(response, data: data)

        let bars = try Self.parseKlines(
            data: data,
            nativeSymbol: native,
            timeframe: timeframe,
            period: period,
            adjustment: adj,
            limit: n,
            ianaTimeZone: market.session.ianaTimeZone
        )
        if bars.isEmpty {
            throw DataSourceError.transient("腾讯财经 无 K 线（\(native) \(timeframe)）")
        }
        rateLimitLedger.noteUsableResponse()

        if resolved.isEmpty, let venue = TencentNativeSymbol.venue(forNative: native) {
            resolved = venue
        }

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
            if adj == Self.adjForward {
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

        // HK and US descriptors never surface intraday candidates (no usable endpoint).
        if !market.supportsIntraday, isIntradayTimeframe(timeframe) {
            return []
        }

        let rows = try await symbolSearch.searchSymbols(query: q, count: 20)
        return Self.candidates(from: rows, market: market, timeframe: timeframe)
    }

    /// Map search hits → Provider Candidate Summary cards for this Tencent market descriptor.
    static func candidates(
        from rows: [MarketSymbolSearchHit],
        market: TencentMarket,
        timeframe: String
    ) -> [ProviderCandidateSummary] {
        if !market.supportsIntraday, isIntradayTimeframe(timeframe) {
            return []
        }

        let desc = InitialProviderPortfolio.descriptor(id: market.providerID)
            ?? MarketDataProviderDescriptor(
                id: market.providerID,
                displayName: market.displayName,
                trustTier: .unofficial,
                limitationSummary: market.limitationSummary
            )
        let session = market.session
        let policy = priceAdjustmentPolicy(for: timeframe)

        let admitted = rows.compactMap { row -> (MarketSymbolSearchHit, String)? in
            let native: String?
            if let fromQuote = TencentNativeSymbol.fromQuoteID(row.quoteID, code: row.code) {
                native = fromQuote
            } else if let fromCode = TencentNativeSymbol.make(
                prefix: prefixHint(for: row),
                code: row.code
            ) {
                native = fromCode
            } else {
                native = nil
            }
            guard let symbol = native, TencentNativeSymbol.belongs(to: market, native: symbol) else {
                return nil
            }
            return (row, symbol)
        }

        return admitted.prefix(12).map { row, native in
            let venue = TencentNativeSymbol.venue(forNative: native) ?? row.marketHint
            let label = row.name.isEmpty
                ? row.code
                : "\(row.code) · \(row.name)"
            let intervalKind: MarketIntervalKind =
                timeframeToPeriod[timeframe] != nil ? .native : .derived
            return ProviderCandidateSummary(
                id: "\(market.providerID)|\(venue)|\(native)|\(timeframe)",
                providerID: market.providerID,
                providerDisplayName: desc.displayName,
                providerTrustTier: desc.trustTier,
                limitationSummary: desc.limitationSummary,
                displayLabel: label,
                exchangeOrVenue: venue,
                sourceSymbol: native,
                timeframe: timeframe,
                intervalKind: intervalKind,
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

    // MARK: - URL construction

    /// Build kline URL. Intraday → mkline (no adj); daily+ → market-scoped fqkline (+ qfq).
    static func buildKlineURL(
        market: TencentMarket,
        nativeSymbol: String,
        period: String,
        limit: Int,
        adjustment: String?
    ) throws -> URL {
        let isIntraday = period.hasPrefix("m")
        if isIntraday {
            var components = URLComponents(
                url: mklineBaseURL.appendingPathComponent("appstock/app/kline/mkline"),
                resolvingAgainstBaseURL: false
            )!
            let param = "\(nativeSymbol),\(period),,\(limit)"
            components.queryItems = [URLQueryItem(name: "param", value: param)]
            guard let url = components.url else {
                throw DataSourceError.fatal("腾讯财经 分钟线 URL 构造失败")
            }
            return url
        }

        var components = URLComponents(
            url: fqklineBaseURL.appendingPathComponent(market.fqklinePath),
            resolvingAgainstBaseURL: false
        )!
        var param = "\(nativeSymbol),\(period),,,\(limit)"
        if let adjustment, !adjustment.isEmpty {
            param += ",\(adjustment)"
        }
        components.queryItems = [URLQueryItem(name: "param", value: param)]
        guard let url = components.url else {
            throw DataSourceError.fatal("腾讯财经 日线 URL 构造失败")
        }
        return url
    }

    /// Quote URL (GBK body). Live API: `https://qt.gtimg.cn/q=sh600519`
    static func buildQuoteURL(symbols: [String]) throws -> URL {
        var components = URLComponents(url: quoteBaseURL, resolvingAgainstBaseURL: false)!
        components.path = "/"
        components.queryItems = [URLQueryItem(name: "q", value: symbols.joined(separator: ","))]
        guard let url = components.url else {
            throw DataSourceError.fatal("腾讯财经 报价 URL 构造失败")
        }
        return url
    }

    // MARK: - Parsing (fixture-testable, no network)

    /// Parse fqkline / mkline JSON. Field order is **日期,开,收,高,低,量** (close before high/low).
    static func parseKlines(
        data: Data,
        nativeSymbol: String,
        timeframe: String,
        period: String,
        adjustment: String?,
        limit: Int,
        ianaTimeZone: String
    ) throws -> [KlineBar] {
        let obj: [String: Any]
        do {
            obj = try MarketHTTPJSON.decodeObject(data)
        } catch {
            throw DataSourceError.transient("腾讯财经 K 线响应不是 JSON 对象")
        }

        if let code = obj["code"] as? Int, code != 0 {
            let msg = (obj["msg"] as? String) ?? (obj["message"] as? String) ?? "code=\(code)"
            throw DataSourceError.transient("腾讯财经 K 线错误：\(msg)")
        }
        if let codeStr = obj["code"] as? String, let code = Int(codeStr), code != 0 {
            let msg = (obj["msg"] as? String) ?? "code=\(codeStr)"
            throw DataSourceError.transient("腾讯财经 K 线错误：\(msg)")
        }

        guard let dataObj = obj["data"] as? [String: Any], !dataObj.isEmpty else {
            throw DataSourceError.transient("腾讯财经 K 线 data 缺失")
        }

        let seriesObj: [String: Any]
        if let direct = dataObj[nativeSymbol] as? [String: Any] {
            seriesObj = direct
        } else if let match = dataObj.first(where: {
            $0.key.lowercased() == nativeSymbol.lowercased()
        })?.value as? [String: Any] {
            seriesObj = match
        } else {
            throw DataSourceError.transient("腾讯财经 K 线标的数据缺失")
        }

        let rows = try extractBarRows(from: seriesObj, period: period, adjustment: adjustment)
        if rows.isEmpty {
            throw DataSourceError.transient("腾讯财经 K 线为空")
        }

        // Provider returns oldest-first; normalize to newest-first.
        var bars: [KlineBar] = []
        for (i, row) in rows.reversed().enumerated() {
            guard row.count >= 6 else { continue }
            // Field order: 日期, 开, 收, 高, 低, 量 — close is index 2, high 3, low 4.
            let dateRaw = row[0]
            guard let o = Double(row[1]),
                  let c = Double(row[2]),
                  let h = Double(row[3]),
                  let l = Double(row[4]),
                  let v = Double(row[5])
            else { continue }
            let tsMs = parseBarTimeMs(dateRaw, timeframe: timeframe, ianaTimeZone: ianaTimeZone)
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
            throw DataSourceError.transient("腾讯财经 K 线解析后为空")
        }
        return bars
    }

    /// Pick the exact provider bar array key for the requested period and adjustment.
    static func extractBarRows(
        from seriesObj: [String: Any],
        period: String,
        adjustment: String?
    ) throws -> [[String]] {
        let candidates: [String]
        if period.hasPrefix("m") {
            candidates = [period]
        } else if adjustment == adjForward {
            candidates = ["qfq\(period)"]
        } else {
            candidates = [period, "day", "week", "month"]
        }
        for key in candidates {
            if let rows = seriesObj[key] as? [[Any]] {
                return rows.map { row in row.map { "\($0)" } }
            }
            if let rows = seriesObj[key] as? [[String]] {
                return rows
            }
        }
        if adjustment == adjForward {
            throw DataSourceError.transient("腾讯财经 响应缺少前复权数据（qfq\(period)）")
        }
        throw DataSourceError.transient("腾讯财经 响应缺少 \(period) 数据")
    }

    /// Parse qt.gtimg.cn GBK (or UTF-8) quote body into fields per symbol.
    /// Format: `v_sh600519="1~名字~代码~现价~...";`
    static func parseQuotes(_ data: Data) throws -> [String: [String]] {
        guard let text = MarketResponseTextDecoding.string(
            from: data,
            preferred: MarketResponseTextDecoding.gbk18030
        ) else {
            throw DataSourceError.transient("腾讯财经报价响应无法解码（GBK/UTF-8）")
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            throw DataSourceError.transient("腾讯财经报价响应为空")
        }
        var result: [String: [String]] = [:]
        var search = trimmed[...]
        while let vRange = search.range(of: "v_") {
            let afterV = search[vRange.upperBound...]
            guard let eq = afterV.firstIndex(of: "=") else { break }
            let symbol = String(afterV[..<eq]).trimmingCharacters(in: .whitespacesAndNewlines)
            var rest = afterV[eq...].dropFirst()
            while rest.first?.isWhitespace == true { rest = rest.dropFirst() }
            guard rest.first == "\"" else {
                search = afterV
                continue
            }
            rest = rest.dropFirst()
            guard let end = rest.firstIndex(of: "\"") else { break }
            let payload = String(rest[..<end])
            let fields = payload.split(separator: "~", omittingEmptySubsequences: false).map(String.init)
            if !symbol.isEmpty, !fields.isEmpty {
                result[symbol] = fields
            }
            search = rest[end...].dropFirst()
        }
        if result.isEmpty {
            throw DataSourceError.transient("腾讯财经报价响应畸形（无 v_ 字段）")
        }
        return result
    }

    /// Fetch and parse realtime quotes (GBK). Exposed for contract tests / delay probes.
    func fetchQuotes(symbols: [String]) async throws -> [String: [String]] {
        let url = try Self.buildQuoteURL(symbols: symbols)
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        let (data, response) = try await transport.data(for: request)
        try rateLimitLedger.evaluate(response: response, data: data)
        try Self.throwIfHTTPError(response, data: data)
        let parsed = try Self.parseQuotes(data)
        rateLimitLedger.noteUsableResponse()
        return parsed
    }

    // MARK: - Policy / preflight / helpers

    /// Reject unsupported requests **before** HTTP (especially HK/US intraday).
    static func preflight(market: TencentMarket, timeframe: String) throws {
        if !market.supportsIntraday, isIntradayTimeframe(timeframe) {
            throw DataSourceError.transient(
                "腾讯·\(market.displayName)不支持日内周期 \(timeframe)（仅日线及以上，无日内数据）"
            )
        }
        if !market.supportedTimeframes.contains(timeframe) {
            throw DataSourceError.transient(
                "腾讯财经 \(market.displayName) 不支持周期 \(timeframe)"
            )
        }
        if timeframeToPeriod[timeframe] == nil {
            throw DataSourceError.transient("腾讯财经 暂不支持周期 \(timeframe)")
        }
    }

    /// ADR-0050: intraday → no suffix (raw); daily+ → `qfq`.
    static func adjustmentSuffix(for timeframe: String) -> String? {
        isIntradayTimeframe(timeframe) ? nil : adjForward
    }

    static func priceAdjustmentPolicy(for timeframe: String) -> PriceAdjustmentPolicy {
        isIntradayTimeframe(timeframe) ? .rawAsTraded : .forwardAdjusted
    }

    /// Backup eligibility: declared policy must match the market primary for that timeframe.
    /// Contract-tested; used later by ticket 08 fault prompts — never silent failover.
    static func isEligibleBackup(
        primaryPolicy: PriceAdjustmentPolicy,
        backupPolicy: PriceAdjustmentPolicy
    ) -> Bool {
        primaryPolicy == backupPolicy
    }

    /// Normalize to Tencent native form. Accepts native, Eastmoney secid, or exchange-suffixed.
    static func normalizeSymbol(_ raw: String) -> String {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let native = TencentNativeSymbol.parse(s) {
            return TencentNativeSymbol.make(prefix: native.prefix, code: native.code) ?? s
        }
        if let fromQuote = TencentNativeSymbol.fromQuoteID(s) {
            return fromQuote
        }
        if s.contains(".") {
            let parts = s.split(separator: ".", maxSplits: 1).map(String.init)
            if parts.count == 2,
               let route = EastmoneyMarketRoute.route(forExchange: parts[1]),
               let prefix = TencentNativeSymbol.secidPrefixToTencent[route.secidPrefix],
               let native = TencentNativeSymbol.make(prefix: prefix, code: parts[0]) {
                return native
            }
        }
        return s
    }

    /// Best-effort market prefix from a search hit when QuoteID is missing.
    private static func prefixHint(for row: MarketSymbolSearchHit) -> String {
        let c = row.classify.lowercased()
        if c.contains("hk") || c.contains("港") { return "hk" }
        if c.contains("us") || c.contains("美") { return "us" }
        let m = row.marketHint.uppercased()
        if m == "SSE" || m == "SH" { return "sh" }
        if m == "SZSE" || m == "SZ" { return "sz" }
        if m == "HKEX" || m == "HK" { return "hk" }
        if m.contains("NASDAQ") || m.contains("NYSE") || m.contains("AMEX") { return "us" }
        return ""
    }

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
            let body = MarketResponseTextDecoding.string(from: data, preferred: .utf8) ?? ""
            throw DataSourceError.transient(
                "腾讯财经 HTTP \(response.statusCode)：\(body.prefix(200))"
            )
        }
    }

    /// Parse Tencent time field → Canonical Bar Time (UTC epoch ms). ADR-0039.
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
            let digits = trimmed.filter(\.isNumber)
            if digits.count >= 12 {
                formatter.dateFormat = "yyyyMMddHHmm"
                if let d = formatter.date(from: String(digits.prefix(12))) {
                    return d.timeIntervalSince1970 * 1000
                }
            }
        }

        formatter.dateFormat = "yyyy-MM-dd"
        if let d = formatter.date(from: String(trimmed.prefix(10))) {
            return d.timeIntervalSince1970 * 1000
        }
        formatter.dateFormat = "yyyyMMdd"
        let compact = trimmed.replacingOccurrences(of: "-", with: "").prefix(8)
        if let d = formatter.date(from: String(compact)) {
            return d.timeIntervalSince1970 * 1000
        }
        return 0
    }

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
            closedAt = open.addingTimeInterval(dailySessionCloseHours * 3600)
        }
        let delay = now.timeIntervalSince(closedAt)
        return delay >= 0 ? delay : nil
    }
}
