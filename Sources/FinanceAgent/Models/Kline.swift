import Foundation

/// 单根 K 线。全项目约定：数组 newest-first（bars[0] = 最新）。
/// seq: 1 = 最新已收盘，N = 最旧；0 = 正在形成（不计入分析）。
struct KlineBar: Equatable, Codable, Sendable {
    var seq: Int
    var tsOpen: Double // Canonical Bar Time: Unix epoch milliseconds (UTC identity)
    var open: Double
    var high: Double
    var low: Double
    var close: Double
    var volume: Double
    var amount: Double = 0
    var pctChg: Double? = nil
    var closed: Bool = true

    enum CodingKeys: String, CodingKey {
        case seq, open, high, low, close, volume, amount, closed
        case tsOpen = "ts_open"
        case pctChg = "pct_chg"
    }

    var isBull: Bool { close >= open }

    /// 对 K 线字段做统一净化。
    func normalized() -> KlineBar {
        var b = self
        if b.tsOpen > 0 && b.tsOpen < 1e10 { b.tsOpen *= 1000 } // 秒 → 毫秒
        let hi = max(b.high, b.low), lo = min(b.high, b.low)
        b.high = hi
        b.low = lo
        b.close = min(max(b.close, lo), hi)
        return b
    }
}

struct IndicatorBundle: Equatable, Codable, Sendable {
    /// 与 bars 等长同序（newest-first），预热期为 NaN
    var ema20: [Double]
    var atr14: [Double]

    static func == (lhs: IndicatorBundle, rhs: IndicatorBundle) -> Bool {
        eqNaN(lhs.ema20, rhs.ema20) && eqNaN(lhs.atr14, rhs.atr14)
    }
    private static func eqNaN(_ a: [Double], _ b: [Double]) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { $0.isNaN && $1.isNaN || $0 == $1 }
    }
}

struct KlineFrame: Equatable, Sendable {
    var symbol: String
    var timeframe: String
    var bars: [KlineBar] // newest-first
    var indicators: IndicatorBundle
    var snapshotTsLocalMs: Int

    /// 所有 bar 均已收盘
    var isPureClosed: Bool { bars.allSatisfy(\.closed) }

    /// 图表等价比较：忽略 snapshotTsLocalMs
    func equalsForChart(_ other: KlineFrame) -> Bool {
        symbol == other.symbol && timeframe == other.timeframe
            && bars == other.bars && indicators == other.indicators
    }
}

enum DataSourceError: Error, LocalizedError {
    case transient(String) // 网络类，可重试（触发退避）
    case fatal(String)
    /// Provider Rate-Limit Pause (ADR-0052 / ADR-0055): honor wait / local ladder; do not failover.
    case rateLimited(reason: String, retryAfterSeconds: TimeInterval?)

    var errorDescription: String? { message }
    var message: String {
        switch self {
        case .transient(let m), .fatal(let m): return m
        case .rateLimited(let reason, let seconds):
            if let seconds {
                return "\(reason)（约 \(Int(seconds.rounded(.up)))s 后可恢复）"
            }
            return reason
        }
    }

    var isRateLimited: Bool {
        if case .rateLimited = self { return true }
        return false
    }

    var retryAfterSeconds: TimeInterval? {
        if case .rateLimited(_, let s) = self { return s }
        return nil
    }
}
