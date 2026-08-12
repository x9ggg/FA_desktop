import Foundation

// MARK: - SinaFinanceSource

/// Unofficial Sina Finance market-data adapter (ADR-0054 / ticket 09, retracted to A-share only
/// by ticket 12). Sina's public K-line endpoint (`cn/api/jsonp_v2.php/x/CN_MarketDataService
/// .getKLineData`) is A-share-specific: probed on 2026-08-10, the same endpoint returns
/// `x(null)` for every Hong Kong and US symbol form tried (`rt_hk00700` / `hk00700` / `00700` /
/// `gb_aapl` / `AAPL` / `aapl`), and no alternate HK/US minute-line endpoint exists
/// (`HK_StockService.getMinLine`, `HK_MarketDataService.getKLineData`,
/// `US_MinKService.getMinKData`, `US_MarketDataService.getKLineData` all `Service not found` /
/// `Service not valid`). The adapter is intentionally A-share, intraday-only, and never performs
/// provider failover.
actor SinaFinanceSource: MarketDataSource, MarketSeriesDiscovering, MarketFetchMetadataProviding {
    static let adapterVersion = "sina-v1"

    static let klineBaseURL = URL(string: "https://quotes.sina.cn")!
    static let quoteBaseURL = URL(string: "https://hq.sinajs.cn")!

    static let timeframeToScale: [String: String] = [
        "5m": "5",
        "15m": "15",
        "30m": "30",
        "1h": "60",
    ]

    /// Sina's public K-line endpoint has only these native minute scales.
    static let supportedTimeframes: [String] = ["5m", "15m", "30m", "1h"]

    static let session = MarketSessionRules(sessionKey: "cn_a_share", ianaTimeZone: "Asia/Shanghai")
    static let venueName = "SSE/SZSE"
    static let displayName = "新浪财经·A股"
    static let limitationSummary = "非官方接口，无服务保证，可能随时变更；无复权，仅适用于日内周期"

    private let transport: any MarketHTTPTransport
    private let clock: any MarketClock
    private let rateLimitLedger = TransportRateLimitLedger()

    private var symbol = ""
    private var timeframe = ""
    private var resolved = ""
    private var probeHandler: (@Sendable (String) -> Void)?

    private(set) var lastCaptureDelaySeconds: TimeInterval?
    private(set) var lastAdjustmentEpochUTC: Date?

    init(
        transport: any MarketHTTPTransport = URLSessionMarketHTTPTransport(),
        clock: any MarketClock = SystemMarketClock()
    ) {
        self.transport = transport
        self.clock = clock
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

    nonisolated func supportedTimeframes() -> [String] { Self.supportedTimeframes }

    nonisolated func listSymbols() -> [String] { ["sh600519", "sz000001"] }

    func subscribe(symbol: String, timeframe: String) async {
        self.symbol = Self.normalizeSymbol(symbol) ?? symbol
        self.timeframe = timeframe
        self.resolved = Self.venue(for: self.symbol) ?? ""
    }

    func unsubscribe() async {
        symbol = ""
        timeframe = ""
        resolved = ""
    }

    func setExchange(_ exchange: String) async {
        let value = exchange.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if !value.isEmpty { resolved = value }
    }

    var resolvedExchange: String { resolved }

    func setProbeStatusHandler(_ handler: (@Sendable (String) -> Void)?) async {
        probeHandler = handler
    }

    func latestSnapshot(_ n: Int) async throws -> [KlineBar] {
        guard !symbol.isEmpty, !timeframe.isEmpty else {
            throw DataSourceError.transient("新浪财经 未订阅品种/周期")
        }
        try Self.preflight(timeframe: timeframe)
        guard let native = Self.normalizeSymbol(symbol), !native.isEmpty else {
            throw DataSourceError.transient("新浪财经 无法识别标的：\(symbol)")
        }

        probeHandler?("新浪财经 取数 \(native) \(timeframe)…")
        let url = try Self.buildKlineURL(
            nativeSymbol: native,
            timeframe: timeframe,
            limit: max(n + 1, 2)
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
            limit: n
        )
        if bars.isEmpty {
            throw DataSourceError.transient("新浪财经 无 K 线（\(native) \(timeframe)）")
        }
        rateLimitLedger.noteUsableResponse()

        if resolved.isEmpty { resolved = Self.venue(for: native) ?? Self.venueName }
        let newestClosed = bars.first(where: \.closed) ?? bars.first
        if let newestClosed {
            lastCaptureDelaySeconds = Self.captureDelaySeconds(
                newestBar: newestClosed,
                timeframe: timeframe,
                now: clock.now
            )
        } else {
            lastCaptureDelaySeconds = nil
        }
        // All Sina bars are raw as-traded; there is no adjustment epoch to record.
        lastAdjustmentEpochUTC = nil
        return bars
    }

    // MARK: MarketSeriesDiscovering

    /// Sina has no symbol-search endpoint. It can still expose a factual candidate when the
    /// caller supplies a provider-native symbol (or an explicit cross-provider identity).
    func discoverCandidates(query: String, timeframe: String) async throws -> [ProviderCandidateSummary] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return [] }
        guard Self.isSupported(timeframe: timeframe) else { return [] }
        guard let native = Self.normalizeSymbol(q) else { return [] }
        let descriptor = InitialProviderPortfolio.descriptor(id: MarketDataProviderID.sinaAShare)
        return [ProviderCandidateSummary(
            id: "\(MarketDataProviderID.sinaAShare)|\(Self.venueName)|\(native)|\(timeframe)",
            providerID: MarketDataProviderID.sinaAShare,
            providerDisplayName: descriptor?.displayName ?? Self.displayName,
            providerTrustTier: descriptor?.trustTier ?? .unofficial,
            limitationSummary: descriptor?.limitationSummary ?? Self.limitationSummary,
            displayLabel: native,
            exchangeOrVenue: Self.venue(for: native) ?? Self.venueName,
            sourceSymbol: native,
            timeframe: timeframe,
            intervalKind: .native,
            derivationSourceTimeframe: nil,
            latestClosedBarTimeUTC: nil,
            delaySeconds: nil,
            continuity: .unknown,
            requiresCredential: false,
            requiresPaidAccess: false,
            ianaTimeZone: Self.session.ianaTimeZone,
            sessionKey: Self.session.sessionKey,
            priceAdjustmentPolicy: Self.priceAdjustmentPolicy(for: timeframe),
            note: "新浪无复权，仅提供日内原生周期"
        )]
    }

    // MARK: URL and response parsing

    static func buildKlineURL(
        nativeSymbol: String,
        timeframe: String,
        limit: Int
    ) throws -> URL {
        guard let scale = timeframeToScale[timeframe] else {
            throw DataSourceError.transient("新浪财经不支持周期 \(timeframe)")
        }
        var components = URLComponents(
            url: klineBaseURL.appendingPathComponent("cn/api/jsonp_v2.php/x/CN_MarketDataService.getKLineData"),
            resolvingAgainstBaseURL: false
        )!
        components.queryItems = [
            URLQueryItem(name: "symbol", value: nativeSymbol),
            URLQueryItem(name: "scale", value: scale),
            URLQueryItem(name: "ma", value: "no"),
            URLQueryItem(name: "datalen", value: String(max(1, min(limit, 5_000)))),
        ]
        guard let url = components.url else {
            throw DataSourceError.fatal("新浪财经 K 线 URL 构造失败")
        }
        return url
    }

    static func buildQuoteURL(symbols: [String]) throws -> URL {
        let normalized = symbols.compactMap { normalizeSymbol($0) }
        guard !normalized.isEmpty else {
            throw DataSourceError.transient("新浪财经没有可查询的报价标的")
        }
        var components = URLComponents(url: quoteBaseURL, resolvingAgainstBaseURL: false)!
        components.path = "/list=\(normalized.joined(separator: ","))"
        guard let url = components.url else {
            throw DataSourceError.fatal("新浪财经报价 URL 构造失败")
        }
        return url
    }

    func fetchQuotes(symbols: [String]) async throws -> [String: [String]] {
        let url = try Self.buildQuoteURL(symbols: symbols)
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        let (data, response) = try await transport.data(for: request)
        try rateLimitLedger.evaluate(response: response, data: data)
        try Self.throwIfHTTPError(response, data: data)
        let result = try Self.parseQuotes(data)
        rateLimitLedger.noteUsableResponse()
        return result
    }

    /// Parse `x([{"day":...}, ...])` after removing provider prefix scripts and wrapper.
    static func parseKlines(
        data: Data,
        nativeSymbol: String,
        timeframe: String,
        limit: Int
    ) throws -> [KlineBar] {
        guard isSupported(timeframe: timeframe) else {
            throw DataSourceError.transient("新浪财经不支持周期 \(timeframe)")
        }
        guard let text = MarketResponseTextDecoding.string(
            from: data,
            preferred: MarketResponseTextDecoding.gbk18030
        ) else {
            throw DataSourceError.transient("新浪财经 K 线响应无法解码（GBK/UTF-8）")
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw DataSourceError.transient("新浪财经 K 线响应为空")
        }
        if TransportRateLimitClassifier.looksLikeRedirectScript(trimmed) {
            throw DataSourceError.rateLimited(
                reason: "推断限流：新浪响应为跳转脚本",
                retryAfterSeconds: ProviderRateLimitPolicy.localBackoffSeconds(forStrike: 1)
            )
        }
        guard let open = trimmed.firstIndex(of: "("),
              let close = trimmed.lastIndex(of: ")"), close > open else {
            throw DataSourceError.transient("新浪财经 K 线响应不是合法 JSONP")
        }
        let payload = String(trimmed[trimmed.index(after: open)..<close])
        guard let payloadData = payload.data(using: .utf8) else {
            throw DataSourceError.transient("新浪财经 K 线 JSONP 转码失败")
        }
        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: payloadData)
        } catch {
            throw DataSourceError.transient("新浪财经 K 线 JSONP 内部 JSON 畸形")
        }
        guard let rows = object as? [[String: Any]], !rows.isEmpty else {
            throw DataSourceError.transient("新浪财经 K 线数组为空或结构错误")
        }

        let parsedBars: [KlineBar] = rows.compactMap { row in
            guard let rawTime = stringValue(row["day"] ?? row["date"]),
                  let openValue = finiteDouble(row["open"]),
                  let highValue = finiteDouble(row["high"]),
                  let lowValue = finiteDouble(row["low"]),
                  let closeValue = finiteDouble(row["close"]),
                  let tsMs = parseBarTimeMs(rawTime),
                  tsMs > 0
            else { return nil }

            let volume = finiteDouble(row["volume"]) ?? 0
            let amount = finiteDouble(row["amount"]) ?? 0
            return KlineBar(
                seq: 0,
                tsOpen: tsMs,
                open: openValue,
                high: highValue,
                low: lowValue,
                close: closeValue,
                volume: volume,
                amount: amount,
                closed: true
            ).normalized()
        }

        let requestedBarCount = max(limit, 1)

        var bars: [KlineBar] = []
        for (index, parsed) in parsedBars.sorted(by: { $0.tsOpen > $1.tsOpen }).enumerated() {
            var bar = parsed
            bar.seq = index + 1
            if index == 0,
               let left = secondsUntilBarCloses(tsOpenMs: bar.tsOpen, timeframe: timeframe),
               left > 0 {
                bar.closed = false
            }
            bars.append(bar)
            if bars.count >= requestedBarCount { break }
        }
        guard !bars.isEmpty else {
            throw DataSourceError.transient("新浪财经 K 线过滤/解析后为空（\(nativeSymbol)）")
        }
        return bars
    }

    /// Parse Sina realtime quote responses (`hq_str_<symbol>="comma,separated,...";`).
    static func parseQuotes(_ data: Data) throws -> [String: [String]] {
        guard let text = MarketResponseTextDecoding.string(
            from: data,
            preferred: MarketResponseTextDecoding.gbk18030
        ) else {
            throw DataSourceError.transient("新浪财经报价响应无法解码（GBK/UTF-8）")
        }
        var result: [String: [String]] = [:]
        var remainder = text[...]
        while let marker = remainder.range(of: "hq_str_") {
            let afterMarker = remainder[marker.upperBound...]
            guard let equals = afterMarker.firstIndex(of: "=") else { break }
            let key = String(afterMarker[..<equals])
            var value = afterMarker[afterMarker.index(after: equals)...]
            guard value.first == "\"" else {
                remainder = afterMarker
                continue
            }
            value = value.dropFirst()
            guard let end = value.firstIndex(of: "\"") else { break }
            let fields = String(value[..<end]).split(separator: ",", omittingEmptySubsequences: false).map(String.init)
            if !key.isEmpty { result[key] = fields }
            remainder = value[end...].dropFirst()[...]
        }
        guard !result.isEmpty else {
            throw DataSourceError.transient("新浪财经报价响应畸形（无 hq_str 字段）")
        }
        return result
    }

    // MARK: Helpers / policies

    static func preflight(timeframe: String) throws {
        guard supportedTimeframes.contains(timeframe), timeframeToScale[timeframe] != nil else {
            throw DataSourceError.transient(
                "新浪财经·A股 不支持周期 \(timeframe)（无复权，仅适用于日内周期）"
            )
        }
    }

    static func isSupported(timeframe: String) -> Bool {
        supportedTimeframes.contains(timeframe) && timeframeToScale[timeframe] != nil
    }

    static func priceAdjustmentPolicy(for _: String) -> PriceAdjustmentPolicy {
        // Every selectable Sina Market Series is raw as-traded; unsupported daily and higher
        // timeframes never reach this declaration because `preflight` and discovery reject them.
        return .rawAsTraded
    }

    static func normalizeSymbol(_ raw: String) -> String? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        let lower = s.lowercased()
        if lower.hasPrefix("sh") || lower.hasPrefix("sz") {
            guard s.count > 2 else { return nil }
            let prefix = String(lower.prefix(2))
            return prefix + String(s.dropFirst(2))
        }
        if s.contains(".") {
            let parts = s.split(separator: ".", maxSplits: 1).map(String.init)
            if parts.count == 2 {
                if let route = EastmoneyMarketRoute.route(forSecidPrefix: parts[0]), route.market == .aShare {
                    return normalizeSymbol(routeNativeSymbol(route: route, code: parts[1]))
                }
                if let route = EastmoneyMarketRoute.route(forExchange: parts[1]), route.market == .aShare {
                    return normalizeSymbol(routeNativeSymbol(route: route, code: parts[0]))
                }
            }
        }
        return nil
    }

    /// Only ever called for `.sse`/`.szse` — both call sites guard `route.market == .aShare`
    /// first (Sina has no HK/US kline endpoint; ticket 12). A non-A-share route reaching here
    /// would be a caller bug, so fail loudly instead of silently returning a bare, unprefixed
    /// (and therefore wrong) native symbol.
    private static func routeNativeSymbol(route: EastmoneyMarketRoute, code: String) -> String {
        switch route {
        case .sse: return "sh\(code)"
        case .szse: return "sz\(code)"
        case .hkex, .nasdaq, .nyse, .amex:
            preconditionFailure("routeNativeSymbol called for non-A-share route \(route) — caller must guard route.market == .aShare first")
        }
    }

    static func venue(for native: String) -> String? {
        let lower = native.lowercased()
        if lower.hasPrefix("sh") { return "SSE" }
        if lower.hasPrefix("sz") { return "SZSE" }
        return nil
    }

    static func parseBarTimeMs(_ raw: String) -> Double? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: session.ianaTimeZone)
        for format in ["yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm", "yyyy/MM/dd HH:mm:ss", "yyyy/MM/dd HH:mm"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: trimmed) {
                return date.timeIntervalSince1970 * 1000
            }
        }
        return nil
    }

    static func captureDelaySeconds(
        newestBar: KlineBar,
        timeframe: String,
        now: Date
    ) -> TimeInterval? {
        let open = Date(timeIntervalSince1970: newestBar.tsOpen / 1000)
        guard let seconds = timeframeToSeconds(timeframe) else { return nil }
        let delay = now.timeIntervalSince(open.addingTimeInterval(TimeInterval(seconds)))
        return delay >= 0 ? delay : nil
    }

    static func throwIfHTTPError(_ response: HTTPURLResponse, data: Data) throws {
        if let signal = TransportRateLimitClassifier.detectImmediate(statusCode: response.statusCode, data: data) {
            throw DataSourceError.rateLimited(
                reason: signal.inferredReasonZh,
                retryAfterSeconds: ProviderRateLimitPolicy.localBackoffSeconds(forStrike: 1)
            )
        }
        if response.statusCode >= 400 {
            let body = MarketResponseTextDecoding.string(from: data, preferred: .utf8) ?? ""
            throw DataSourceError.transient("新浪财经 HTTP \(response.statusCode)：\(body.prefix(200))")
        }
    }

    private static func stringValue(_ value: Any?) -> String? {
        if let string = value as? String { return string }
        if let number = value as? NSNumber { return number.stringValue }
        return nil
    }

    private static func finiteDouble(_ value: Any?) -> Double? {
        guard let string = stringValue(value), let number = Double(string), number.isFinite else { return nil }
        return number
    }
}
