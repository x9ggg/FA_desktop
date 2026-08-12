import Foundation

/// 数据层对外契约。TradingViewSource 实现它；ViewModel 只依赖此协议。
/// 拉模型：subscribe 只登记品种/周期，latestSnapshot 才真正取数。
protocol MarketDataSource: AnyObject, Sendable {
    func connect() async throws
    func disconnect() async
    func supportedTimeframes() -> [String]
    func listSymbols() -> [String]
    /// 登记品种/周期；实现应中断在飞请求（切换立即生效）
    func subscribe(symbol: String, timeframe: String) async
    func unsubscribe() async
    /// newest-first；index 0 可能是未收盘棒。网络类失败抛 DataSourceError.transient
    func latestSnapshot(_ n: Int) async throws -> [KlineBar]
    /// 交易所（"" = 自动探测）
    func setExchange(_ exchange: String) async
    var resolvedExchange: String { get async }
    /// 自动探测进度回调（如 "正在尝试 OANDA:XAUUSD…"）
    func setProbeStatusHandler(_ handler: (@Sendable (String) -> Void)?) async
}

/// Optional capability for providers whose latest-window endpoint has a page-size ceiling.
/// The coordinator uses this to walk backward on the same active adapter/binding; it never
/// substitutes another provider. Returned bars are newest-first and strictly older than `before`.
protocol HistoricalMarketDataPaging: MarketDataSource {
    func historicalSnapshot(
        endingBeforeOpenTimeUTCMs before: Double,
        limit: Int
    ) async throws -> [KlineBar]
}

/// Optional metadata from the last successful bar fetch (ADR-0058).
/// Adapters that know capture delay or forward-adjustment epoch expose it here;
/// the coordinator copies values into Snapshot Provenance. Unknown → nil (never invent 0).
protocol MarketFetchMetadataProviding: AnyObject, Sendable {
    var lastCaptureDelaySeconds: TimeInterval? { get async }
    var lastAdjustmentEpochUTC: Date? { get async }
}

enum RefreshEvent: Sendable {
    case frame([KlineBar]) // 成功 tick：原始 bar 列表（newest-first）
    case status(String) // 人类可读状态；"" = 清除
}

/// 指标预热常量：每 tick 抓 n + 50 + 5 根。
let indicatorWarmupBars = 50
