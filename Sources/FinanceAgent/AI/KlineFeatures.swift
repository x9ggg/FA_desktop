import Foundation

/// 单棒几何特征（数值 round 3 位，缺失为 nil）。
struct KlineGeometryFeature: Sendable {
    var seq: Int
    var barType: String
    var bodyRatio: Double?
    var upperWickRatio: Double?
    var lowerWickRatio: Double?
    var closePosition: Double?
    var rangeAtrRatio: Double?
    var emaRelation: String
    var overlapPrevRatio: Double?
    var insideSequence: String
    var ioiPattern: Bool
    var microDouble: String
    var gapBar: String
    var emaGapCount: Int
    var breakoutPrev: String
    var followThrough12: String
}

enum KlineFeatures {
    /// 阳线/阴线/平（收盘 vs 开盘）
    static func barCandleDirectionLabel(_ bar: KlineBar) -> String {
        if bar.close > bar.open { return "阳线" }
        if bar.close < bar.open { return "阴线" }
        return "平"
    }

    /// 总是在全量 frame 上计算（多棒特征需要前棒上下文），再截取最新 limit 行。
    static func computeKlineGeometryFeatures(_ frame: KlineFrame, limit: Int? = nil) -> [KlineGeometryFeature] {
        let bars = frame.bars
        var features: [KlineGeometryFeature] = []
        features.reserveCapacity(bars.count)
        for idx in bars.indices {
            let atr = idx < frame.indicators.atr14.count ? frame.indicators.atr14[idx] : Double.nan
            let ema = idx < frame.indicators.ema20.count ? frame.indicators.ema20[idx] : Double.nan
            let bar = bars[idx]
            let prev = idx + 1 < bars.count ? bars[idx + 1] : nil
            let prev2 = idx + 2 < bars.count ? bars[idx + 2] : nil
            let prev3 = idx + 3 < bars.count ? bars[idx + 3] : nil
            features.append(featureForBar(
                bar, prev: prev, prev2: prev2, prev3: prev3,
                bars: bars, idx: idx, atr: atr, ema: ema, emaValues: frame.indicators.ema20
            ))
        }
        if let limit { return Array(features.prefix(limit)) }
        return features
    }

    /// 渲染几何特征表，列顺序与格式保持稳定。
    static func renderKlineFeatureTable(_ frame: KlineFrame, limit: Int? = nil) -> String {
        let features = computeKlineGeometryFeatures(frame, limit: limit)
        let shown = features.count
        var lines = [
            "（几何特征：最近 \(shown) 根已收盘 K 线；「类型」= 单字段 bar_type，优先级 inside/outside > doji/trend/flat/other；多棒形态已用完整窗口计算）",
            "序号 | 类型          | 实体比 | 上影比 | 下影比 | 收盘位置 | Range/ATR | EMA关系 | 与前棒重叠 | ii/iii | ioi | 微双 | 缺口 | EMA缺口数 | 近5突破 | 后续",
            "-----+---------------+--------+--------+--------+----------+-----------+---------+------------+--------+-----+------+-------+-----------+---------+------",
        ]
        for f in features {
            let row = pad("\(f.seq)", 4) + " | "
                + pad(f.barType, 13) + " | "
                + pad(fmtFeature(f.bodyRatio), 6) + " | "
                + pad(fmtFeature(f.upperWickRatio), 6) + " | "
                + pad(fmtFeature(f.lowerWickRatio), 6) + " | "
                + pad(fmtFeature(f.closePosition), 8) + " | "
                + pad(fmtFeature(f.rangeAtrRatio), 9) + " | "
                + pad(f.emaRelation, 7) + " | "
                + pad(fmtFeature(f.overlapPrevRatio), 10) + " | "
                + pad(f.insideSequence, 6) + " | "
                + pad(f.ioiPattern ? "True" : "False", 3) + " | "
                + pad(f.microDouble, 4) + " | "
                + pad(f.gapBar, 5) + " | "
                + pad("\(f.emaGapCount)", 9) + " | "
                + pad(f.breakoutPrev, 7) + " | "
                + f.followThrough12
            lines.append(row)
        }
        lines.append(PromptLibrary.shared.internalText("_KLINE_INDICATOR_NOTE"))
        return lines.joined(separator: "\n")
    }

    /// 缺失值使用 N/A，其余值保留三位小数。
    static func fmtFeature(_ v: Double?) -> String {
        guard let v else { return "N/A" }
        return String(format: "%.3f", v)
    }

    /// 左对齐填充：不足补空格，超出不截断。
    static func pad(_ s: String, _ width: Int) -> String {
        s.count >= width ? s : s + String(repeating: " ", count: width - s.count)
    }

    // MARK: - 内部

    private static func featureForBar(
        _ bar: KlineBar, prev: KlineBar?, prev2: KlineBar?, prev3: KlineBar?,
        bars: [KlineBar], idx: Int, atr: Double, ema: Double, emaValues: [Double]
    ) -> KlineGeometryFeature {
        let high = max(bar.high, bar.low)
        let low = min(bar.high, bar.low)
        let fullRange = high - low
        let body = abs(bar.close - bar.open)

        var bodyRatio: Double?
        var upperWickRatio: Double?
        var lowerWickRatio: Double?
        var closePosition: Double?
        if fullRange > 0 {
            bodyRatio = body / fullRange
            upperWickRatio = (high - max(bar.open, bar.close)) / fullRange
            lowerWickRatio = (min(bar.open, bar.close) - low) / fullRange
            closePosition = min(1.0, max(0.0, (bar.close - low) / fullRange))
        }

        var rangeAtrRatio: Double?
        if fullRange > 0 && !atr.isNaN && atr > 0 { rangeAtrRatio = fullRange / atr }

        var emaRelation = "unknown"
        if !ema.isNaN {
            if bar.close > ema { emaRelation = "above" }
            else if bar.close < ema { emaRelation = "below" }
            else { emaRelation = "touch" }
        }

        return KlineGeometryFeature(
            seq: bar.seq,
            barType: classifyBar(bar, prev: prev, bodyRatio: bodyRatio, closePosition: closePosition),
            bodyRatio: roundOrNil(bodyRatio),
            upperWickRatio: roundOrNil(upperWickRatio),
            lowerWickRatio: roundOrNil(lowerWickRatio),
            closePosition: roundOrNil(closePosition),
            rangeAtrRatio: roundOrNil(rangeAtrRatio),
            emaRelation: emaRelation,
            overlapPrevRatio: roundOrNil(overlapRatio(bar, prev)),
            insideSequence: insideSequence(bar, prev, prev2, prev3),
            ioiPattern: isIOI(bar, prev, prev2, prev3),
            microDouble: microDouble(bar, prev, atr: atr),
            gapBar: gapBar(bar, ema: ema),
            emaGapCount: emaGapCount(bars, idx: idx, emaValues: emaValues),
            breakoutPrev: breakoutPrevRange(bars, idx: idx),
            followThrough12: followThrough12(bars, idx: idx)
        )
    }

    /// 分类优先级：inside → outside_bull/bear → flat → doji(≤0.25) → trend_bull(阳且≥0.65)
    /// → trend_bear(阴且≤0.35) → other（与 _classify_bar 一致）。
    static func classifyBar(_ bar: KlineBar, prev: KlineBar?, bodyRatio: Double?, closePosition: Double?) -> String {
        if let prev {
            if bar.high <= prev.high && bar.low >= prev.low { return "inside" }
            if bar.high >= prev.high && bar.low <= prev.low {
                return bar.close >= bar.open ? "outside_bull" : "outside_bear"
            }
        }
        guard let bodyRatio, let closePosition else { return "flat" }
        if bodyRatio <= 0.25 { return "doji" }
        if bar.close > bar.open && closePosition >= 0.65 { return "trend_bull" }
        if bar.close < bar.open && closePosition <= 0.35 { return "trend_bear" }
        return "other"
    }

    private static func isInside(_ bar: KlineBar?, _ prev: KlineBar?) -> Bool {
        guard let bar, let prev else { return false }
        return bar.high <= prev.high && bar.low >= prev.low
    }

    private static func isOutside(_ bar: KlineBar?, _ prev: KlineBar?) -> Bool {
        guard let bar, let prev else { return false }
        return bar.high >= prev.high && bar.low <= prev.low
    }

    private static func insideSequence(_ bar: KlineBar, _ prev: KlineBar?, _ prev2: KlineBar?, _ prev3: KlineBar?) -> String {
        if isInside(bar, prev) && isInside(prev, prev2) && isInside(prev2, prev3) { return "iii" }
        if isInside(bar, prev) && isInside(prev, prev2) { return "ii" }
        return "none"
    }

    private static func isIOI(_ bar: KlineBar, _ prev: KlineBar?, _ prev2: KlineBar?, _ prev3: KlineBar?) -> Bool {
        isInside(prev2, prev3) && isOutside(prev, prev2) && isInside(bar, prev)
    }

    private static func microDouble(_ bar: KlineBar, _ prev: KlineBar?, atr: Double) -> String {
        guard let prev else { return "none" }
        var tolerance = 0.0
        if !atr.isNaN && atr > 0 { tolerance = atr * 0.02 }
        if abs(bar.low - prev.low) <= tolerance { return "MDB" }
        if abs(bar.high - prev.high) <= tolerance { return "MDT" }
        return "none"
    }

    private static func gapBar(_ bar: KlineBar, ema: Double) -> String {
        if ema.isNaN { return "none" }
        if bar.low > ema { return "bull_gap" }
        if bar.high < ema { return "bear_gap" }
        return "none"
    }

    private static func emaGapCount(_ bars: [KlineBar], idx: Int, emaValues: [Double]) -> Int {
        guard idx < emaValues.count else { return 0 }
        let ema = emaValues[idx]
        if ema.isNaN { return 0 }
        let side = gapBar(bars[idx], ema: ema)
        if side == "none" { return 0 }
        var count = 0
        for j in idx..<bars.count {
            if j >= emaValues.count || emaValues[j].isNaN { break }
            if gapBar(bars[j], ema: emaValues[j]) != side { break }
            count += 1
        }
        return count
    }

    private static func breakoutPrevRange(_ bars: [KlineBar], idx: Int, lookback: Int = 5) -> String {
        let start = idx + 1
        let end = min(bars.count, idx + 1 + lookback)
        guard start < end else { return "none" }
        let prevBars = bars[start..<end]
        let brokeHigh = bars[idx].high > prevBars.map(\.high).max()!
        let brokeLow = bars[idx].low < prevBars.map(\.low).min()!
        if brokeHigh && brokeLow { return "both" }
        if brokeHigh { return "up" }
        if brokeLow { return "down" }
        return "none"
    }

    private static func followThrough12(_ bars: [KlineBar], idx: Int) -> String {
        if idx == 0 { return "pending" }
        let bar = bars[idx]
        let newer = bars[max(0, idx - 2)..<idx]
        if newer.isEmpty { return "pending" }
        let direction = bar.close > bar.open ? 1 : (bar.close < bar.open ? -1 : 0)
        if direction == 0 { return "pending" }
        var same = 0
        var opposite = 0
        for nbar in newer {
            if direction > 0 {
                if nbar.close > bar.close { same += 1 }
                if nbar.close < bar.open { opposite += 1 }
            } else {
                if nbar.close < bar.close { same += 1 }
                if nbar.close > bar.open { opposite += 1 }
            }
        }
        if same > 0 { return "yes" }
        if opposite > 0 { return "failed" }
        return "no"
    }

    static func overlapRatio(_ bar: KlineBar, _ prev: KlineBar?) -> Double? {
        guard let prev else { return nil }
        let high = min(bar.high, prev.high)
        let low = max(bar.low, prev.low)
        let overlap = max(0.0, high - low)
        let denominator = max(bar.high, prev.high) - min(bar.low, prev.low)
        guard denominator > 0 else { return nil }
        return overlap / denominator
    }

    static func roundOrNil(_ v: Double?) -> Double? {
        guard let v, !v.isNaN else { return nil }
        return (v * 1000).rounded() / 1000
    }
}
