import Foundation

/// 指标计算（EMA20 / ATR14，Wilder）。
/// 约束：输入 oldest-first，输出与输入等长；前 period-1 项为 NaN，
/// 第 period-1 项为简单均值种子，之后按递推公式计算。
enum Indicators {
    /// EMA：种子 = 前 period 个值的简单平均；之后 α = 2/(period+1) 标准递推。
    static func emaFull(_ values: [Double], period: Int) -> [Double] {
        precondition(period >= 1, "period must be >= 1")
        let n = values.count
        var result = [Double](repeating: .nan, count: n)
        guard n >= period else { return result }

        let alpha = 2.0 / Double(period + 1)
        let seed = values[0..<period].reduce(0, +) / Double(period)
        result[period - 1] = seed
        var prev = seed
        for i in period..<n {
            prev = values[i] * alpha + prev * (1.0 - alpha)
            result[i] = prev
        }
        return result
    }

    /// ATR(Wilder)：TR = max(h-l, |h-pc|, |l-pc|)，首根 TR = h-l；
    /// 种子 = 前 period 个 TR 的简单平均；之后 ATR_t = (ATR_{t-1}*(period-1) + TR_t) / period。
    static func atrFull(highs: [Double], lows: [Double], closes: [Double], period: Int) -> [Double] {
        precondition(period >= 1, "period must be >= 1")
        precondition(highs.count == lows.count && highs.count == closes.count,
                     "highs/lows/closes must have the same length")
        let n = highs.count
        var result = [Double](repeating: .nan, count: n)
        guard n >= period else { return result }

        var trs = [Double](repeating: 0, count: n)
        for i in 0..<n {
            let hl = abs(highs[i] - lows[i])
            if i == 0 {
                trs[i] = hl
            } else {
                let pc = closes[i - 1]
                trs[i] = max(hl, abs(highs[i] - pc), abs(lows[i] - pc))
            }
        }

        let seed = trs[0..<period].reduce(0, +) / Double(period)
        result[period - 1] = seed
        var prev = seed
        for i in period..<n {
            prev = (prev * Double(period - 1) + trs[i]) / Double(period)
            result[i] = prev
        }
        return result
    }
}

/// 对 newest-first 的 bars 计算 EMA20/ATR14。
/// 内部反转为 oldest-first 计算后再反转回，保证 indicators[i] 对应 bars[i]。
func computeIndicators(bars: [KlineBar]) -> IndicatorBundle {
    let asc = Array(bars.reversed())
    let closes = asc.map(\.close)
    let highs = asc.map(\.high)
    let lows = asc.map(\.low)

    let ema20Asc = Indicators.emaFull(closes, period: 20)
    let atr14Asc = Indicators.atrFull(highs: highs, lows: lows, closes: closes, period: 14)

    return IndicatorBundle(
        ema20: Array(ema20Asc.reversed()),
        atr14: Array(atr14Asc.reversed())
    )
}
