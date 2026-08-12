import Foundation

/// MarketDataSource 的 TradingView 实现（actor，拉模型）。
/// subscribe 只登记品种/周期并打断在飞请求；latestSnapshot 才真正取数。
actor TradingViewSource: MarketDataSource {
    private let client: TradingViewClient
    private var symbol = ""
    private var timeframe = ""
    private var exchange = ""        // 用户配置（"" / "AUTO" = 自动探测）
    private var resolved = ""        // 探测胜出（或用户指定）的交易所
    private var probeHandler: (@Sendable (String) -> Void)?
    private var inflight: Task<([TVHistRow], String), Error>?

    /// 周期 → TradingView resolution（顺序即 supportedTimeframes 顺序）。
    static let timeframeResolutions: [(tf: String, resolution: String)] = [
        ("1m", "1"), ("3m", "3"), ("5m", "5"), ("15m", "15"), ("30m", "30"), ("45m", "45"),
        ("1h", "1H"), ("2h", "2H"), ("3h", "3H"), ("4h", "4H"),
        ("1d", "1D"), ("1w", "1W"), ("1M", "1M"),
    ]
    private static let resolutionMap: [String: String] =
        Dictionary(uniqueKeysWithValues: timeframeResolutions.map { ($0.tf, $0.resolution) })

    init(authToken: String = "unauthorized_user_token") {
        client = TradingViewClient(authToken: authToken)
    }

    // ── 生命周期 ─────────────────────────────────────────────────────────

    /// 连通性探测：匿名拉 OANDA:XAUUSD 1 分钟 2 根；失败重试 3 次、间隔 3s。
    func connect() async throws {
        var lastMessage = ""
        for attempt in 1...3 {
            do {
                _ = try await client.fetchHist(
                    symbol: "XAUUSD", exchange: "OANDA", resolution: "1", nBars: 2)
                return
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastMessage = (error as? LocalizedError)?.errorDescription
                    ?? error.localizedDescription
                if attempt < 3 {
                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                }
            }
        }
        throw DataSourceError.transient(
            "TradingView 连接失败：\(lastMessage)。请检查网络或代理能否访问 data.tradingview.com")
    }

    func disconnect() async {
        inflight?.cancel()
        inflight = nil
    }

    // ── 发现 ─────────────────────────────────────────────────────────────

    nonisolated func supportedTimeframes() -> [String] {
        Self.timeframeResolutions.map(\.tf)
    }

    nonisolated func listSymbols() -> [String] {
        ["XAUUSD", "GOLD", "600519", "000001", "1810", "700", "小米集团", "腾讯控股", "EURUSD", "GBPUSD"]
    }

    // ── 订阅 ─────────────────────────────────────────────────────────────

    func subscribe(symbol: String, timeframe: String) async {
        self.symbol = symbol.trimmingCharacters(in: .whitespacesAndNewlines)
        self.timeframe = timeframe
        // 换品种即清掉粘性交易所：上一品种探出的 NASDAQ 不能套用到新品种上
        resolved = isTvExchangeAuto(exchange) ? "" : exchange
        // 打断在飞请求（socket 随 Task 取消关闭），切换立即生效
        inflight?.cancel()
        inflight = nil
    }

    func unsubscribe() async {
        symbol = ""
        timeframe = ""
        inflight?.cancel()
        inflight = nil
    }

    func setExchange(_ exchange: String) async {
        self.exchange = exchange.trimmingCharacters(in: .whitespaces).uppercased()
        resolved = isTvExchangeAuto(self.exchange) ? "" : self.exchange
    }

    var resolvedExchange: String { resolved }

    func setProbeStatusHandler(_ handler: (@Sendable (String) -> Void)?) async {
        probeHandler = handler
    }

    // ── 取数 ─────────────────────────────────────────────────────────────

    func latestSnapshot(_ n: Int) async throws -> [KlineBar] {
        guard !symbol.isEmpty, !timeframe.isEmpty else {
            throw DataSourceError.transient("TradingView 未订阅品种/周期")
        }
        guard let resolution = Self.resolutionMap[timeframe] else {
            throw DataSourceError.transient(
                "不支持的周期 \(timeframe)（可用：\(supportedTimeframes().joined(separator: ", "))）")
        }

        let userSymbol = symbol
        let requestedExchange = exchange
        let tf = timeframe
        let client = self.client
        let handler = probeHandler

        // 请求 n+1 根：index 0 可能是未收盘棒
        let sticky = resolved
        let task = Task { () throws -> ([TVHistRow], String) in
            if isTvExchangeAuto(requestedExchange) {
                // 粘住上次胜出的交易所：否则每秒都要把整条候选链（最多 9 个交易所）
                // 重放一遍握手，首图迟迟不出且把自己送进匿名限流
                if !sticky.isEmpty {
                    let pair = resolveTvFetchPair(exchange: sticky, symbol: userSymbol)
                    do {
                        let rows = try await client.fetchHist(
                            symbol: pair.code, exchange: pair.exchange,
                            resolution: resolution, nBars: n + 1)
                        if !rows.isEmpty { return (rows, sticky) }
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        // 落回全量探测（自愈：粘错了也能恢复）
                    }
                    try Task.checkCancellation()
                    handler?("自动交易所 \(sticky) 取数失败，重新探测…")
                }
                return try await Self.fetchAutoProbe(
                    client: client, userSymbol: userSymbol,
                    resolution: resolution, nBars: n + 1, probeStatus: handler)
            }
            let pair = resolveTvFetchPair(exchange: requestedExchange, symbol: userSymbol)
            do {
                let rows = try await client.fetchHist(
                    symbol: pair.code, exchange: pair.exchange,
                    resolution: resolution, nBars: n + 1)
                if rows.isEmpty {
                    throw DataSourceError.transient(formatTradingViewFetchError(
                        symbol: userSymbol,
                        exchange: pair.exchange.isEmpty ? requestedExchange : pair.exchange,
                        emptyData: true))
                }
                return (rows, pair.exchange)
            } catch let e as DataSourceError {
                throw e
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw Self.mapClientError(error, symbol: userSymbol, exchange: pair.exchange)
            }
        }
        inflight = task
        defer { if inflight == task { inflight = nil } }

        let (rows, winner) = try await task.value
        if !winner.isEmpty { resolved = winner }
        return Self.makeBars(rows: rows, n: n, timeframe: tf)
    }

    /// 按 tvAutoProbePlan 顺序探测；第一个非空结果胜出。
    private static func fetchAutoProbe(
        client: TradingViewClient,
        userSymbol: String,
        resolution: String,
        nBars: Int,
        probeStatus: (@Sendable (String) -> Void)?
    ) async throws -> ([TVHistRow], String) {
        let plan = tvAutoProbePlan(userSymbol)
        guard !plan.isEmpty else {
            throw DataSourceError.transient(
                "TradingView 无法识别品种「\(userSymbol)」；"
                + "请用 A 股 6 位代码、港股代码（如 1810）、指数代码（如 SPX、NDX、VIX）、"
                + "外汇/黄金代码或已支持的股票名称")
        }
        var lastError: Error?
        var tried: [String] = []
        for (ex, code) in plan {
            try Task.checkCancellation()
            let label = "\(ex):\(code)"
            tried.append(label)
            probeStatus?("正在尝试 \(label)…")
            do {
                let rows = try await client.fetchHist(
                    symbol: code, exchange: ex, resolution: resolution, nBars: nBars)
                if !rows.isEmpty { return (rows, ex) }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
            }
        }
        if let lastError {
            throw mapClientError(lastError, symbol: userSymbol, exchange: "自动")
        }
        throw DataSourceError.transient(
            "TradingView 自动探测失败（\(userSymbol)）：已尝试 \(tried.joined(separator: ", ")) 均无 K 线")
    }

    /// 客户端错误 → 中文文案的 DataSourceError.transient。
    private static func mapClientError(_ error: Error, symbol: String, exchange: String) -> Error {
        if error is CancellationError { return error }
        if let e = error as? DataSourceError { return e }
        if let e = error as? TradingViewClientError {
            switch e {
            case .timeout:
                return DataSourceError.transient(formatTradingViewFetchError(
                    symbol: symbol, exchange: exchange, isTimeout: true))
            case .symbolError(let m), .protocolError(let m), .network(let m):
                return DataSourceError.transient(formatTradingViewFetchError(
                    symbol: symbol, exchange: exchange, causeText: m))
            }
        }
        return DataSourceError.transient(formatTradingViewFetchError(
            symbol: symbol, exchange: exchange, causeText: error.localizedDescription))
    }

    /// oldest-first 行 → newest-first KlineBar，seq = i+1，ts 秒×1000 不做时区换算。
    /// 仅对 index 0 用取模收盘算法判定 closed；拿满 n 根截断。
    private static func makeBars(rows: [TVHistRow], n: Int, timeframe: String) -> [KlineBar] {
        var bars: [KlineBar] = []
        bars.reserveCapacity(min(n, rows.count))
        for (i, row) in rows.reversed().enumerated() {
            let tsMs = row.ts * 1000
            var closed = true
            if i == 0 {
                if let left = secondsUntilBarCloses(tsOpenMs: tsMs, timeframe: timeframe), left > 0 {
                    closed = false
                }
            }
            bars.append(
                KlineBar(
                    seq: i + 1,
                    tsOpen: tsMs,
                    open: row.o,
                    high: row.h,
                    low: row.l,
                    close: row.c,
                    volume: row.v,
                    closed: closed
                ).normalized())
            if bars.count >= n { break }
        }
        return bars
    }
}
