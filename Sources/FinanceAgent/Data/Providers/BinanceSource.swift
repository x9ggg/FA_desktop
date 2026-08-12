import Foundation

/// Official Binance spot market-data adapter (ADR-0046). Public endpoints; no API key required.
actor BinanceSource: MarketDataSource, MarketSeriesDiscovering, HistoricalMarketDataPaging {
    static let providerID = MarketDataProviderID.binance
    static let adapterVersion = "binance-v1"
    static let baseURL = URL(string: "https://api.binance.com")!

    private let transport: any MarketHTTPTransport
    private var symbol = ""
    private var timeframe = ""
    private var exchange = "BINANCE"
    private var resolved = "BINANCE"
    private var probeHandler: (@Sendable (String) -> Void)?
    /// Cached exchange symbols for discovery (filled on connect / first search).
    private var symbolCatalog: [String] = []

    /// Product timeframe → Binance kline interval.
    static let timeframeMap: [String: String] = [
        "1m": "1m", "3m": "3m", "5m": "5m", "15m": "15m", "30m": "30m",
        "1h": "1h", "2h": "2h", "4h": "4h", "1d": "1d", "1w": "1w", "1M": "1M",
    ]

    init(transport: any MarketHTTPTransport = URLSessionMarketHTTPTransport()) {
        self.transport = transport
    }

    func connect() async throws {
        // Public ping
        let url = Self.baseURL.appendingPathComponent("api/v3/ping")
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        let (data, response) = try await transport.data(for: request)
        try Self.throwIfHTTPError(response, data: data)
        // Warm symbol catalog (best-effort)
        if let symbols = try? await loadExchangeSymbols() {
            symbolCatalog = symbols
        }
    }

    func disconnect() async {
        symbolCatalog = []
    }

    nonisolated func supportedTimeframes() -> [String] {
        ["1m", "3m", "5m", "15m", "30m", "1h", "2h", "4h", "1d", "1w", "1M"]
    }

    nonisolated func listSymbols() -> [String] {
        ["BTCUSDT", "ETHUSDT", "BNBUSDT", "SOLUSDT"]
    }

    func subscribe(symbol: String, timeframe: String) async {
        self.symbol = Self.normalizeSymbol(symbol)
        self.timeframe = timeframe
        resolved = "BINANCE"
    }

    func unsubscribe() async {
        symbol = ""
        timeframe = ""
    }

    func setExchange(_ exchange: String) async {
        let e = exchange.trimmingCharacters(in: .whitespaces).uppercased()
        if e.isEmpty || e == "BINANCE" || e == "AUTO" {
            self.exchange = "BINANCE"
            resolved = "BINANCE"
        } else {
            self.exchange = e
            resolved = e
        }
    }

    var resolvedExchange: String { resolved }

    func setProbeStatusHandler(_ handler: (@Sendable (String) -> Void)?) async {
        probeHandler = handler
    }

    func latestSnapshot(_ n: Int) async throws -> [KlineBar] {
        try await fetchKlines(limit: n, endingBeforeOpenTimeUTCMs: nil)
    }

    func historicalSnapshot(
        endingBeforeOpenTimeUTCMs before: Double,
        limit: Int
    ) async throws -> [KlineBar] {
        try await fetchKlines(limit: limit, endingBeforeOpenTimeUTCMs: before)
    }

    private func fetchKlines(
        limit requestedLimit: Int,
        endingBeforeOpenTimeUTCMs before: Double?
    ) async throws -> [KlineBar] {
        guard !symbol.isEmpty, !timeframe.isEmpty else {
            throw DataSourceError.transient("Binance 未订阅品种/周期")
        }
        guard let interval = Self.timeframeMap[timeframe] else {
            throw DataSourceError.transient("Binance 不支持周期 \(timeframe)")
        }
        probeHandler?("Binance 取数 \(symbol) \(timeframe)…")
        var components = URLComponents(
            url: Self.baseURL.appendingPathComponent("api/v3/klines"),
            resolvingAgainstBaseURL: false
        )!
        var queryItems = [
            URLQueryItem(name: "symbol", value: symbol),
            URLQueryItem(name: "interval", value: interval),
            URLQueryItem(name: "limit", value: String(min(max(requestedLimit, 2), 1000))),
        ]
        if let before {
            queryItems.append(URLQueryItem(name: "endTime", value: String(Int64(before) - 1)))
        }
        components.queryItems = queryItems
        guard let url = components.url else {
            throw DataSourceError.fatal("Binance URL 构造失败")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        let (data, response) = try await transport.data(for: request)
        try Self.throwIfHTTPError(response, data: data)
        let bars = try Self.parseKlines(data: data, timeframe: timeframe, limit: requestedLimit)
        if bars.isEmpty {
            throw DataSourceError.transient("Binance 无 K 线（\(symbol) \(timeframe)）")
        }
        return bars
    }

    func discoverCandidates(query: String, timeframe: String) async throws -> [ProviderCandidateSummary] {
        let q = Self.normalizeSymbol(query)
        guard !q.isEmpty else { return [] }
        if symbolCatalog.isEmpty {
            symbolCatalog = (try? await loadExchangeSymbols()) ?? []
        }
        let desc = InitialProviderPortfolio.descriptor(id: Self.providerID)!
        let session = MarketSessionRules(sessionKey: "crypto_24x7", ianaTimeZone: "UTC")
        let matches: [String]
        if symbolCatalog.isEmpty {
            // Offline / catalog unavailable: still offer normalized query as candidate.
            matches = [q]
        } else {
            matches = symbolCatalog.filter { $0.contains(q) }.prefix(20).map { $0 }
            if matches.isEmpty, symbolCatalog.contains(q) {
                return []
            }
        }
        let symbols = matches.isEmpty ? [q] : matches
        return symbols.map { sym in
            ProviderCandidateSummary(
                id: "\(Self.providerID)|BINANCE|\(sym)|\(timeframe)",
                providerID: Self.providerID,
                providerDisplayName: desc.displayName,
                providerTrustTier: desc.trustTier,
                limitationSummary: desc.limitationSummary,
                displayLabel: sym,
                exchangeOrVenue: "BINANCE",
                sourceSymbol: sym,
                timeframe: timeframe,
                intervalKind: Self.timeframeMap[timeframe] != nil ? .native : .derived,
                derivationSourceTimeframe: nil,
                latestClosedBarTimeUTC: nil,
                delaySeconds: nil,
                continuity: .continuous,
                requiresCredential: false,
                requiresPaidAccess: false,
                ianaTimeZone: session.ianaTimeZone,
                sessionKey: session.sessionKey,
                priceAdjustmentPolicy: .rawAsTraded,
                note: "24×7 crypto"
            )
        }
    }

    // MARK: - Parsing

    static func parseKlines(data: Data, timeframe: String, limit: Int) throws -> [KlineBar] {
        // Binance returns oldest-first arrays:
        // [ openTime, open, high, low, close, volume, closeTime, ... ]
        let arr = try MarketHTTPJSON.decodeArray(data)
        let newestFirst = arr.reversed()
        var bars: [KlineBar] = []
        for (i, item) in newestFirst.enumerated() {
            guard let row = item as? [Any], row.count >= 6,
                  let openTime = int64(row[0]),
                  let o = double(row[1]),
                  let h = double(row[2]),
                  let l = double(row[3]),
                  let c = double(row[4]),
                  let v = double(row[5])
            else { continue }
            let tsMs = Double(openTime)
            var closed = true
            if i == 0, let left = secondsUntilBarCloses(tsOpenMs: tsMs, timeframe: timeframe), left > 0 {
                closed = false
            }
            bars.append(
                KlineBar(seq: i + 1, tsOpen: tsMs, open: o, high: h, low: l, close: c, volume: v, closed: closed)
                    .normalized()
            )
            if bars.count >= limit { break }
        }
        return bars
    }

    static func parseExchangeInfoSymbols(_ data: Data) throws -> [String] {
        let obj = try MarketHTTPJSON.decodeObject(data)
        let symbols = (obj["symbols"] as? [[String: Any]]) ?? []
        return symbols.compactMap { row in
            guard let status = row["status"] as? String, status == "TRADING",
                  let sym = row["symbol"] as? String
            else { return nil }
            return sym
        }
    }

    static func throwIfHTTPError(_ response: HTTPURLResponse, data: Data) throws {
        if response.statusCode == 429 || response.statusCode == 418 {
            throw DataSourceError.rateLimited(
                reason: "Binance 请求频率超限（HTTP \(response.statusCode)）",
                retryAfterSeconds: response.retryAfterSeconds() ?? 60
            )
        }
        if response.statusCode == 401 || response.statusCode == 403 {
            throw DataSourceError.fatal("Binance 权限错误（HTTP \(response.statusCode)）")
        }
        if response.statusCode >= 400 {
            // Try JSON error body
            if let obj = try? MarketHTTPJSON.decodeObject(data),
               let msg = obj["msg"] as? String {
                if msg.lowercased().contains("invalid symbol") {
                    throw DataSourceError.transient("Binance 无效交易对：\(msg)")
                }
                throw DataSourceError.transient("Binance：\(msg)")
            }
            let body = String(data: data, encoding: .utf8) ?? ""
            throw DataSourceError.transient("Binance HTTP \(response.statusCode)：\(body.prefix(200))")
        }
    }

    static func normalizeSymbol(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased()
            .replacingOccurrences(of: "/", with: "")
            .replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: "USDT", with: "USDT") // identity
    }

    private func loadExchangeSymbols() async throws -> [String] {
        let url = Self.baseURL.appendingPathComponent("api/v3/exchangeInfo")
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        let (data, response) = try await transport.data(for: request)
        try Self.throwIfHTTPError(response, data: data)
        return try Self.parseExchangeInfoSymbols(data)
    }

    private static func double(_ any: Any?) -> Double? {
        if let d = any as? Double { return d }
        if let i = any as? Int { return Double(i) }
        if let i64 = any as? Int64 { return Double(i64) }
        if let s = any as? String { return Double(s) }
        if let n = any as? NSNumber { return n.doubleValue }
        return nil
    }

    private static func int64(_ any: Any?) -> Int64? {
        if let i = any as? Int64 { return i }
        if let i = any as? Int { return Int64(i) }
        if let d = any as? Double { return Int64(d) }
        if let s = any as? String { return Int64(s) }
        if let n = any as? NSNumber { return n.int64Value }
        return nil
    }
}
