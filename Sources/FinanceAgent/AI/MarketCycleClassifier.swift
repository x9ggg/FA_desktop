import Foundation

// MARK: - Market Cycle class keys (shared with stage1 / next_cycle_prediction)

/// Market-cycle class labels used by forecasts and the observed classifier.
/// Matches Validator.cycleEnum excluding `unknown` for forecast targets.
enum MarketCycleClass: String, Sendable, Codable, CaseIterable, Equatable {
    case spike
    case microChannel = "micro_channel"
    case tightChannel = "tight_channel"
    case normalChannel = "normal_channel"
    case broadChannel = "broad_channel"
    case trendingTR = "trending_tr"
    case tradingRange = "trading_range"
    case extremeTR = "extreme_tr"

    /// Stable enumeration order (also used for argmax tie-break on model forecasts).
    static let forecastOrder: [MarketCycleClass] = [
        .spike, .microChannel, .tightChannel, .normalChannel,
        .broadChannel, .trendingTR, .tradingRange, .extremeTR,
    ]

    var displayZH: String {
        switch self {
        case .spike: return "尖峰"
        case .microChannel: return "微型通道"
        case .tightChannel: return "窄通道"
        case .normalChannel: return "正常通道"
        case .broadChannel: return "宽通道"
        case .trendingTR: return "趋势型震荡"
        case .tradingRange: return "震荡区间"
        case .extremeTR: return "极端震荡"
        }
    }
}

// MARK: - Market Cycle Forecast horizon (ADR-0031)

/// Market Cycle Forecast is always evaluated exactly 20 closed bars after the analysis snapshot.
enum MarketCycleForecastHorizon {
    /// Fixed target: 20 closed bars after the snapshot K1.
    static let closedBarsAfterSnapshot = 20

    /// Whether `closedBarsSinceSnapshot` has reached the evaluation target.
    static func isTargetReached(closedBarsSinceSnapshot: Int) -> Bool {
        closedBarsSinceSnapshot >= closedBarsAfterSnapshot
    }
}

// MARK: - Versioned Observed Market Cycle classifier (ADR-0032)

/// Versioned deterministic classifier that labels Observed Market Cycle.
///
/// Accuracy is agreement with this classifier version, not absolute market truth.
/// Human Cycle Correction appends a separate label and never rewrites classifier results.
enum MarketCycleClassifier {
    /// Declared classifier identity shown beside Cycle Forecast Accuracy.
    static let version = "market-cycle-classifier-v1"

    /// Minimum closed bars required in the evaluation window.
    static let minimumBars = 8

    /// Classify the market state at the cycle-forecast evaluation point.
    ///
    /// - Parameter barsNewestFirst: Closed bars with index 0 = newest (evaluation bar).
    ///   Callers should supply the series available when the 20th post-snapshot bar has closed
    ///   (historical context + the 20 new bars). Classification uses a lookback of up to 20 bars.
    /// - Returns: Observed class, or `nil` when data is insufficient.
    ///
    /// ## Deterministic rules (`market-cycle-classifier-v1`)
    /// Evaluated in priority order (first match wins) over the lookback window:
    /// 1. **extreme_tr** — high overlap + high doji/inside share, or barbwire-like compression
    ///    in a relatively wide envelope (chaotic two-sided action).
    /// 2. **spike** — very strong recent directional body dominance with expanded range vs ATR.
    /// 3. **micro_channel** — short window of almost-unbroken same-direction closes, tiny counter bars.
    /// 4. **tight_channel** — narrow envelope (width ≤ 1.2×ATR) with clear directional bias.
    /// 5. **normal_channel** — moderate envelope (≤ 2.5×ATR) with clear directional bias.
    /// 6. **broad_channel** — wider envelope with clear directional bias.
    /// 7. **trending_tr** — mixed / two-sided swings but net directional drift remains.
    /// 8. **trading_range** — default non-directional / balanced structure.
    static func classify(barsNewestFirst: [KlineBar]) -> MarketCycleClass? {
        let closed = barsNewestFirst.filter(\.closed)
        guard closed.count >= minimumBars else { return nil }

        let window = Array(closed.prefix(min(20, closed.count)))
        let stats = WindowStats(bars: window)

        // 1) extreme_tr
        if stats.barbwireLike || (stats.overlapMean >= 0.70 && stats.dojiInsideRatio >= 0.45) {
            return .extremeTR
        }

        // 2) spike — last 3–5 bars strong one-way expansion
        if stats.isSpike {
            return .spike
        }

        // 3) micro_channel
        if stats.isMicroChannel {
            return .microChannel
        }

        let directed = abs(stats.directionalBias) >= 0.55
        let mildDirected = abs(stats.directionalBias) >= 0.35

        // 4–6) channels by width × direction
        if directed {
            if let width = stats.rangeWidthAtr {
                if width <= 1.2 { return .tightChannel }
                if width <= 2.5 { return .normalChannel }
                return .broadChannel
            }
            // No ATR: fall through using close-path slope only.
            return stats.closePathSpanRatio <= 0.35 ? .tightChannel : .normalChannel
        }

        // 7) trending trading range
        if mildDirected && stats.twoSidedSwings {
            return .trendingTR
        }

        // 8) default trading range
        return .tradingRange
    }

    /// Observed Market Cycle for a forecast issued at snapshot K1, once 20 later bars closed.
    ///
    /// - Parameters:
    ///   - barsNewestFirst: Full closed series at evaluation time (newest first).
    ///   - snapshotK1OpenTimeUTCMs: Canonical open time of the analysis snapshot's newest closed bar.
    /// - Returns: Classification of the market at the +20-bar target, or `nil` if the target
    ///   has not been reached or data is insufficient.
    static func observedCycleAtHorizon(
        barsNewestFirst: [KlineBar],
        snapshotK1OpenTimeUTCMs: Double
    ) -> MarketCycleClass? {
        let closed = barsNewestFirst.filter(\.closed)
        // Freeze the observation at exactly the 20th later bar. If evaluation is delayed,
        // bars 21+ must not move the target or silently relabel historical accuracy.
        let newerChronological = closed
            .filter { $0.tsOpen > snapshotK1OpenTimeUTCMs }
            .sorted { $0.tsOpen < $1.tsOpen }
        guard MarketCycleForecastHorizon.isTargetReached(
            closedBarsSinceSnapshot: newerChronological.count
        ) else {
            return nil
        }
        let target = newerChronological[MarketCycleForecastHorizon.closedBarsAfterSnapshot - 1]
        let evidenceAtTarget = closed
            .filter { $0.tsOpen <= target.tsOpen }
            .sorted { $0.tsOpen > $1.tsOpen }
        return classify(barsNewestFirst: evidenceAtTarget)
    }
}

// MARK: - Window statistics (internal, deterministic)

private struct WindowStats {
    var rangeWidthAtr: Double?
    var overlapMean: Double
    var dojiInsideRatio: Double
    var barbwireLike: Bool
    var directionalBias: Double // -1...+1, positive = bullish closes dominate
    var isSpike: Bool
    var isMicroChannel: Bool
    var twoSidedSwings: Bool
    /// (maxClose - minClose) / max(high-low envelope, ε) over the window.
    var closePathSpanRatio: Double

    init(bars: [KlineBar]) {
        // bars newest-first
        let n = bars.count
        let highs = bars.map(\.high)
        let lows = bars.map(\.low)
        let rh = highs.max() ?? 0
        let rl = lows.min() ?? 0
        let envelope = max(0, rh - rl)

        // True range proxy for ATR-like width (mean TR of window).
        var trs: [Double] = []
        for i in 0..<n {
            let b = bars[i]
            let tr1 = b.high - b.low
            if i + 1 < n {
                let prevClose = bars[i + 1].close
                let tr = max(tr1, abs(b.high - prevClose), abs(b.low - prevClose))
                trs.append(tr)
            } else {
                trs.append(tr1)
            }
        }
        let atr = trs.isEmpty ? 0 : trs.reduce(0, +) / Double(trs.count)
        if atr > 0 && envelope > 0 {
            rangeWidthAtr = envelope / atr
        } else {
            rangeWidthAtr = nil
        }

        // Pairwise overlap of consecutive bars (mean of min(high)-max(low) / ranges).
        var overlaps: [Double] = []
        for i in 0..<(n - 1) {
            let a = bars[i], b = bars[i + 1]
            let overlap = max(0, min(a.high, b.high) - max(a.low, b.low))
            let denom = max(a.high - a.low, b.high - b.low, 1e-12)
            overlaps.append(overlap / denom)
        }
        overlapMean = overlaps.isEmpty ? 0 : overlaps.reduce(0, +) / Double(overlaps.count)

        // Doji / inside-ish share: body ≤ 25% of range, or inside previous bar.
        var dojiInside = 0
        for i in 0..<n {
            let b = bars[i]
            let range = b.high - b.low
            let body = abs(b.close - b.open)
            let isDoji = range <= 0 || body / max(range, 1e-12) <= 0.25
            var isInside = false
            if i + 1 < n {
                let p = bars[i + 1]
                isInside = b.high <= p.high && b.low >= p.low
            }
            if isDoji || isInside { dojiInside += 1 }
        }
        dojiInsideRatio = Double(dojiInside) / Double(max(n, 1))

        barbwireLike = overlapMean >= 0.65 && dojiInsideRatio >= 0.40
            && (rangeWidthAtr ?? 99) <= 3.5

        // Directional bias from close vs open
        var bull = 0, bear = 0
        for b in bars {
            if b.close > b.open { bull += 1 }
            else if b.close < b.open { bear += 1 }
        }
        let signed = bull - bear
        directionalBias = Double(signed) / Double(max(n, 1))

        // Spike: among last min(5,n) bars, ≥70% same direction and mean body/range ≥ 0.55
        let spikeWindow = Array(bars.prefix(min(5, n)))
        var sBull = 0, sBear = 0
        var bodyRatios: [Double] = []
        for b in spikeWindow {
            if b.close > b.open { sBull += 1 }
            if b.close < b.open { sBear += 1 }
            let r = b.high - b.low
            if r > 0 { bodyRatios.append(abs(b.close - b.open) / r) }
        }
        let spikeDirRatio = Double(max(sBull, sBear)) / Double(max(spikeWindow.count, 1))
        let meanBody = bodyRatios.isEmpty ? 0 : bodyRatios.reduce(0, +) / Double(bodyRatios.count)
        let widthForSpike = rangeWidthAtr
        let spikeRangeExpand: Bool
        if let width = widthForSpike {
            spikeRangeExpand = width >= 1.5
        } else {
            spikeRangeExpand = meanBody >= 0.6
        }
        isSpike = spikeWindow.count >= 3 && spikeDirRatio >= 0.7 && meanBody >= 0.55 && spikeRangeExpand

        // Micro channel: last 6 bars, ≥5 same direction closes, very small counter-move bodies
        let micro = Array(bars.prefix(min(6, n)))
        var mBull = 0, mBear = 0
        for b in micro {
            if b.close > b.open { mBull += 1 }
            if b.close < b.open { mBear += 1 }
        }
        let majority = max(mBull, mBear)
        isMicroChannel = micro.count >= 5 && majority >= micro.count - 1
            && (rangeWidthAtr ?? 0) > 0 && (rangeWidthAtr ?? 99) <= 1.0

        // Two-sided swings: both higher-high and lower-low appear in window halves
        let mid = n / 2
        let recent = Array(bars.prefix(max(mid, 1)))
        let older = Array(bars.suffix(max(n - mid, 1)))
        let recentHH = (recent.map(\.high).max() ?? 0) > (older.map(\.high).max() ?? 0)
        let recentLL = (recent.map(\.low).min() ?? 0) < (older.map(\.low).min() ?? 0)
        twoSidedSwings = recentHH && recentLL

        let closes = bars.map(\.close)
        let cMax = closes.max() ?? 0
        let cMin = closes.min() ?? 0
        closePathSpanRatio = envelope > 0 ? (cMax - cMin) / envelope : 0
    }
}
