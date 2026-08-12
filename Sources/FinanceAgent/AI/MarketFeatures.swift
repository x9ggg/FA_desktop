import Foundation

/// 简单确定性市场结构特征（40 棒窗口）。

struct SwingPivot: Sendable {
    var seq: Int
    var kind: String // high | low
    var price: Double
}

struct BreakoutEvent: Sendable {
    var levelPrice: Double
    var levelKind: String // range_high | range_low
    var event: String     // breakout | failed | test
    var triggerSeq: Int
    var barRange: String
    var note: String
}

struct HLCountState: Sendable {
    var bullCount: Int
    var bearCount: Int
    var lastBullTriggerSeq: Int?
    var lastBearTriggerSeq: Int?
    var bullCandidate: String // none | h1 | h2 | h3
    var bearCandidate: String // none | l1 | l2 | l3
    var barRange: String
}

struct MeasuredMoveCandidate: Sendable {
    var kind: String // range_up | range_down | leg_up | leg_down
    var reference: String
    var height: Double
    var targetPrice: Double
    var barRange: String
}

struct SimpleMarketFeatures: Sendable {
    var lookbackBars: Int
    var rangeHigh: Double?
    var rangeLow: Double?
    var rangeWidthAtr: Double?
    var pricePosition: Double?
    var zone: String
    var distToHighAtr: Double?
    var distToLowAtr: Double?
    var overlapMean10: Double?
    var dojiInsideRatio10: Double?
    var barbwireScore: Double
    var barbwireCandidate: Bool
    var swingStructure: String
    var swings: [SwingPivot]
    var pullbackDepthAtr: Double?
    var pullbackBars: Int?
    var breakoutEvents: [BreakoutEvent]
    var hlCount: HLCountState
    var supports: [Double]
    var resistances: [Double]
    var invalidationLong: Double?
    var invalidationShort: Double?
    var measuredMoves: [MeasuredMoveCandidate]
}

enum MarketFeatures {
    static let sectionPrefix = "## 程序结构辅助特征"
    private static let defaultLookback = 40
    private static let recentBreakoutMaxSeq = 12
    private static let maxBreakoutEvents = 6
    private static let eventPriority: [String: Int] = ["failed": 0, "breakout": 1, "test": 2]
    private static let overlapWindow = 10
    private static let barbwireOverlapThreshold = 0.65
    private static let barbwireWidthAtrMax = 3.0
    private static let barbwireScoreThreshold = 0.6
    private static let breakoutReclaimBars = 5
    private static let breakoutTestToleranceAtr = 0.15

    // MARK: - 计算

    static func computeSimpleMarketFeatures(_ frame: KlineFrame, lookback: Int = 40) -> SimpleMarketFeatures {
        let bars = frame.bars
        let n = bars.count
        if n == 0 { return emptyFeatures(lookback: lookback) }

        let window = Array(bars.prefix(min(lookback, n)))
        let atrVal = currentATR(frame)
        let close = window[0].close

        let (rangeHigh, rangeLow) = rangeEnvelope(window)
        var rangeWidthAtr: Double?
        var pricePosition: Double?
        var zone = "unknown"
        var distHigh: Double?
        var distLow: Double?

        if let rh = rangeHigh, let rl = rangeLow, rh > rl {
            let width = rh - rl
            if let atr = atrVal, atr > 0 {
                rangeWidthAtr = round3(width / atr)
                distHigh = round3((rh - close) / atr)
                distLow = round3((close - rl) / atr)
            }
            pricePosition = round3((close - rl) / width)
            zone = zoneFromPosition(pricePosition!)
        }

        let overlapMean = meanOverlapRatio(window, window: min(overlapWindow, window.count))
        let dojiRatio = dojiInsideRatio(window, window: min(overlapWindow, window.count))
        let bwScore = barbwireScore(
            overlapMean: overlapMean, dojiRatio: dojiRatio,
            rangeWidthAtr: rangeWidthAtr, bars: window, atr: atrVal
        )

        let swings = findSwingsWithSeq(window)
        let swingStructure = labelSwingStructure(swings)
        let (pullbackDepth, pullbackBars) = pullbackMetrics(swings: swings, atr: atrVal, close: close)

        let tick = inferPriceTick(frame) ?? 0.0
        let rawEvents = detectBreakoutEvents(window, tick: tick, atr: atrVal)
        let events = dedupeBreakoutEvents(rawEvents)

        let hlCount = computeHLCount(window, atr: atrVal)
        let (supports, resistances) = structureLevels(close: close, swings: swings)
        let mm = measuredMoveCandidates(
            rangeHigh: rangeHigh, rangeLow: rangeLow, swings: swings,
            close: close, lookback: min(lookback, n)
        )

        return SimpleMarketFeatures(
            lookbackBars: min(lookback, n),
            rangeHigh: rangeHigh,
            rangeLow: rangeLow,
            rangeWidthAtr: rangeWidthAtr,
            pricePosition: pricePosition,
            zone: zone,
            distToHighAtr: distHigh,
            distToLowAtr: distLow,
            overlapMean10: overlapMean,
            dojiInsideRatio10: dojiRatio,
            barbwireScore: round3(bwScore),
            barbwireCandidate: bwScore >= barbwireScoreThreshold,
            swingStructure: swingStructure,
            swings: swings,
            pullbackDepthAtr: pullbackDepth,
            pullbackBars: pullbackBars,
            breakoutEvents: events,
            hlCount: hlCount,
            supports: supports,
            resistances: resistances,
            invalidationLong: supports.first,
            invalidationShort: resistances.first,
            measuredMoves: mm
        )
    }

    // MARK: - 渲染（中文 Markdown 块，对照 render_simple_market_features）

    static func renderSimpleMarketFeatures(_ f: SimpleMarketFeatures) -> String {
        var lines = [
            "## 程序结构辅助特征（简单预计算，客观参考；楔形/MTR 等复杂形态仍由你判断）",
            "",
            "### 区间位置",
        ]
        if let rh = f.rangeHigh, let rl = f.rangeLow {
            lines.append("- 近\(f.lookbackBars)棒包络：高 **\(num(rh))** / 低 **\(num(rl))**")
            if let w = f.rangeWidthAtr { lines.append("- 区间宽度：\(num(w))×ATR") }
            if let pp = f.pricePosition {
                let zoneZH: String
                switch f.zone {
                case "upper_third": zoneZH = "上三分之一（偏阻力/上沿）"
                case "middle_third": zoneZH = "中部（区间中部风险高）"
                case "lower_third": zoneZH = "下三分之一（偏支撑/下沿）"
                case "unknown": zoneZH = "未知"
                default: zoneZH = f.zone
                }
                lines.append("- 收盘位置分位：**\(String(format: "%.2f", pp))** → \(zoneZH)")
            }
            if let dh = f.distToHighAtr, let dl = f.distToLowAtr {
                lines.append("- 距上沿 \(num(dh))×ATR / 距下沿 \(num(dl))×ATR")
            }
        } else {
            lines.append("- 数据不足，未计算区间包络")
        }

        lines.append(contentsOf: ["", "### 重叠 / 铁丝网"])
        if let om = f.overlapMean10 { lines.append("- 近10棒平均重叠：\(String(format: "%.2f", om))") }
        if let dr = f.dojiInsideRatio10 { lines.append("- 近10棒十字星+内包占比：\(String(format: "%.0f%%", dr * 100))") }
        lines.append(
            "- 铁丝网分数：**\(String(format: "%.2f", f.barbwireScore))**"
            + "（\(f.barbwireCandidate ? "≥阈值，候选铁丝网/TTR" : "未达铁丝网阈值")）"
        )

        lines.append(contentsOf: ["", "### 波段结构"])
        lines.append("- 结构标签：**\(f.swingStructure)**")
        if !f.swings.isEmpty {
            let swingText = f.swings.prefix(6)
                .map { "K\($0.seq)\($0.kind == "high" ? "高" : "低")\(num($0.price))" }
                .joined(separator: ", ")
            lines.append("- 最近枢轴（新→旧）：\(swingText)")
        }
        if let depth = f.pullbackDepthAtr {
            let barsPart = (f.pullbackBars ?? 0) != 0 ? "，持续\(f.pullbackBars!)棒" : ""
            lines.append("- 自最近极点回撤：\(num(depth))×ATR\(barsPart)")
        }

        lines.append(contentsOf: ["", "### 突破 / 收回 / 回测"])
        if !f.breakoutEvents.isEmpty {
            for ev in f.breakoutEvents.prefix(4) {
                let kindZH = ev.levelKind == "range_high" ? "区间上沿"
                    : (ev.levelKind == "range_low" ? "区间下沿" : ev.levelKind)
                let eventZH: String
                switch ev.event {
                case "breakout": eventZH = "突破"
                case "failed": eventZH = "突破失败/收回"
                case "test": eventZH = "突破回测"
                default: eventZH = ev.event
                }
                lines.append("- \(eventZH) \(kindZH) **\(num(ev.levelPrice))** @ K\(ev.triggerSeq)（\(ev.barRange)）\(ev.note)")
            }
        } else {
            lines.append("- 近窗口内无显著区间突破/收回事件")
        }

        let hc = f.hlCount
        lines.append(contentsOf: ["", "### H/L 计数触发（突破前一棒极点）"])
        lines.append(
            "- 多头计数：**\(hc.bullCount)**（候选 \(hc.bullCandidate.uppercased())）"
            + (hc.lastBullTriggerSeq.map { "，最近触发 K\($0)" } ?? "")
        )
        lines.append(
            "- 空头计数：**\(hc.bearCount)**（候选 \(hc.bearCandidate.uppercased())）"
            + (hc.lastBearTriggerSeq.map { "，最近触发 K\($0)" } ?? "")
        )
        lines.append("- 计数窗口：\(hc.barRange)")

        lines.append(contentsOf: ["", "### 结构价位候选"])
        if !f.supports.isEmpty {
            lines.append("- 下方支撑（近→远）：\(f.supports.prefix(3).map(num).joined(separator: ", "))")
        }
        if !f.resistances.isEmpty {
            lines.append("- 上方阻力（近→远）：\(f.resistances.prefix(3).map(num).joined(separator: ", "))")
        }
        if let il = f.invalidationLong { lines.append("- 做多结构失效参考：跌破 **\(num(il))**") }
        if let ish = f.invalidationShort { lines.append("- 做空结构失效参考：升破 **\(num(ish))**") }

        lines.append(contentsOf: ["", "### Measured Move 候选（算术投影，非下单依据）"])
        if !f.measuredMoves.isEmpty {
            for mm in f.measuredMoves.prefix(4) {
                lines.append("- \(mm.kind)：高度 \(num(mm.height)) → 目标 **\(num(mm.targetPrice))**（\(mm.reference)，\(mm.barRange)）")
            }
        } else {
            lines.append("- 无足够结构计算 MM")
        }

        lines.append("")
        lines.append("说明：以上为程序客观计算；`detected_patterns` / 三价仍须你结合 playbook 综合判断。")
        return lines.joined(separator: "\n")
    }

    /// stage1_json["program_features"] 的 6 键字典。
    static func buildProgramFeaturesDict(_ frame: KlineFrame) -> JSONValue {
        let f = computeSimpleMarketFeatures(frame)
        return .object([
            "barbwire_score": .number(f.barbwireScore),
            "barbwire_candidate": .bool(f.barbwireCandidate),
            "overlap_mean_10": f.overlapMean10.map { .number($0) } ?? .null,
            "price_position": f.pricePosition.map { .number($0) } ?? .null,
            "zone": .string(f.zone),
            "swing_structure": .string(f.swingStructure),
        ])
    }

    // MARK: - 最小跳动推断

    static func inferPriceTick(_ frame: KlineFrame) -> Double? {
        guard !frame.bars.isEmpty else { return nil }
        var maxDecimals = 0
        for bar in frame.bars {
            for value in [bar.open, bar.high, bar.low, bar.close] {
                var text = String(format: "%.12f", value)
                while text.hasSuffix("0") { text.removeLast() }
                if let dot = text.firstIndex(of: ".") {
                    maxDecimals = max(maxDecimals, text.distance(from: text.index(after: dot), to: text.endIndex))
                }
            }
        }
        if maxDecimals <= 0 { return 1.0 }
        return pow(10.0, -Double(min(maxDecimals, 6)))
    }

    /// 阶段二突破单跳动提示。
    static func formatBreakoutTickHint(_ frame: KlineFrame) -> String {
        guard let tick = inferPriceTick(frame) else { return "" }
        let tickS = String(format: "%g", tick)
        return "**突破单定价（程序推断最小跳动 ≈ \(tickS)）**：做多时 "
            + "`entry_price` 必须 **严格大于** `entry_basis_bar` 的 high，"
            + "推荐 `entry_price = 该 K 线 high + \(tickS)`（禁止等于 high）；"
            + "做空时 `entry_price` 必须 **严格低于** low，推荐 `low - \(tickS)`。"
            + "`entry_rule` 必须写明：`K{n} low/high = {实际价格}，entry = {实际价格} ± \(tickS)`，"
            + "勿重复 order_type/方向长句。"
            + "**程序会用 entry_basis_bar 对应棒的极点重算 entry_price，忽略你给的数值——"
            + "请确保 entry_basis_bar 序号与你实际引用的 K 线一致。**"
    }

    // MARK: - 私有辅助

    private static func emptyFeatures(lookback: Int) -> SimpleMarketFeatures {
        SimpleMarketFeatures(
            lookbackBars: 0, rangeHigh: nil, rangeLow: nil, rangeWidthAtr: nil,
            pricePosition: nil, zone: "unknown", distToHighAtr: nil, distToLowAtr: nil,
            overlapMean10: nil, dojiInsideRatio10: nil, barbwireScore: 0.0,
            barbwireCandidate: false, swingStructure: "insufficient", swings: [],
            pullbackDepthAtr: nil, pullbackBars: nil, breakoutEvents: [],
            hlCount: HLCountState(bullCount: 0, bearCount: 0, lastBullTriggerSeq: nil,
                                  lastBearTriggerSeq: nil, bullCandidate: "none",
                                  bearCandidate: "none", barRange: "不适用"),
            supports: [], resistances: [], invalidationLong: nil, invalidationShort: nil,
            measuredMoves: []
        )
    }

    private static func currentATR(_ frame: KlineFrame) -> Double? {
        guard let val = frame.indicators.atr14.first, !val.isNaN, val > 0 else { return nil }
        return val
    }

    private static func rangeEnvelope(_ bars: [KlineBar]) -> (Double?, Double?) {
        guard !bars.isEmpty else { return (nil, nil) }
        return (bars.map(\.high).max(), bars.map(\.low).min())
    }

    private static func zoneFromPosition(_ position: Double) -> String {
        if position < 1.0 / 3.0 { return "lower_third" }
        if position > 2.0 / 3.0 { return "upper_third" }
        return "middle_third"
    }

    private static func meanOverlapRatio(_ bars: [KlineBar], window: Int) -> Double? {
        guard bars.count >= 2, window >= 2 else { return nil }
        var vals: [Double] = []
        let limit = min(window, bars.count - 1)
        for idx in 0..<limit {
            if let ratio = KlineFeatures.overlapRatio(bars[idx], bars[idx + 1]) {
                vals.append(ratio)
            }
        }
        guard !vals.isEmpty else { return nil }
        return round3(vals.reduce(0, +) / Double(vals.count))
    }

    private static func dojiInsideRatio(_ bars: [KlineBar], window: Int) -> Double? {
        guard !bars.isEmpty else { return nil }
        let sample = Array(bars.prefix(window))
        guard !sample.isEmpty else { return nil }
        var count = 0
        for (idx, bar) in sample.enumerated() {
            let prev = idx + 1 < sample.count ? sample[idx + 1] : nil
            let fullRange = max(bar.high, bar.low) - min(bar.high, bar.low)
            let body = abs(bar.close - bar.open)
            let isDoji = fullRange > 0 && body / fullRange <= 0.25
            var isInside = false
            if let prev { isInside = bar.high <= prev.high && bar.low >= prev.low }
            if isDoji || isInside { count += 1 }
        }
        return round3(Double(count) / Double(sample.count))
    }

    /// 四项加权：overlap≥0.65→+0.4；doji≥0.4→+0.2；宽度≤3ATR→+0.2；平坦→+0.2。
    private static func barbwireScore(
        overlapMean: Double?, dojiRatio: Double?, rangeWidthAtr: Double?,
        bars: [KlineBar], atr: Double?
    ) -> Double {
        var score = 0.0
        if let om = overlapMean, om >= barbwireOverlapThreshold { score += 0.4 }
        if let dr = dojiRatio, dr >= 0.4 { score += 0.2 }
        if let rw = rangeWidthAtr, rw <= barbwireWidthAtrMax { score += 0.2 }
        if !bars.isEmpty, let atr, atr > 0 {
            let sample = Array(bars.prefix(overlapWindow))
            let avgBar = sample.map { $0.high - $0.low }.reduce(0, +) / Double(min(bars.count, overlapWindow))
            let (rh, rl) = rangeEnvelope(sample)
            if let rh, let rl, avgBar > 0, (rh - rl) / avgBar < 0.3 { score += 0.2 }
        }
        return min(score, 1.0)
    }

    /// 1 邻棒局部枢轴（与 structure_levels 对齐），按 seq 升序返回。
    private static func findSwingsWithSeq(_ bars: [KlineBar]) -> [SwingPivot] {
        guard bars.count >= 3 else { return [] }
        var pivots: [SwingPivot] = []
        for i in bars.indices {
            let h = bars[i].high
            let lo = bars[i].low
            var isHigh = true
            var isLow = true
            if i > 0 {
                if h <= bars[i - 1].high { isHigh = false }
                if lo >= bars[i - 1].low { isLow = false }
            }
            if i + 1 < bars.count {
                if h <= bars[i + 1].high { isHigh = false }
                if lo >= bars[i + 1].low { isLow = false }
            }
            if isHigh { pivots.append(SwingPivot(seq: bars[i].seq, kind: "high", price: round6(h))) }
            if isLow { pivots.append(SwingPivot(seq: bars[i].seq, kind: "low", price: round6(lo))) }
        }
        pivots.sort { $0.seq < $1.seq }
        return pivots
    }

    private static func labelSwingStructure(_ swings: [SwingPivot]) -> String {
        let highs = swings.filter { $0.kind == "high" }
        let lows = swings.filter { $0.kind == "low" }
        guard highs.count >= 2, lows.count >= 2 else { return "insufficient" }
        // seq 升序：index 0 = 最新枢轴（K1 侧）
        let hh = highs[0].price > highs[1].price
        let hl = lows[0].price > lows[1].price
        let ll = lows[0].price < lows[1].price
        let lh = highs[0].price < highs[1].price
        if hh && hl { return "HH+HL" }
        if ll && lh { return "LL+LH" }
        return "mixed"
    }

    private static func pullbackMetrics(swings: [SwingPivot], atr: Double?, close: Double) -> (Double?, Int?) {
        guard !swings.isEmpty, let atr, atr > 0 else { return (nil, nil) }
        let highs = swings.filter { $0.kind == "high" }
        let lows = swings.filter { $0.kind == "low" }
        if highs.isEmpty && lows.isEmpty { return (nil, nil) }

        let useHigh = !highs.isEmpty && (lows.isEmpty || highs.last!.seq >= lows.last!.seq)
        let depth: Double
        let pivotSeq: Int
        if useHigh {
            depth = max(0.0, highs.last!.price - close)
            pivotSeq = highs.last!.seq
        } else {
            depth = max(0.0, close - lows.last!.price)
            pivotSeq = lows.last!.seq
        }
        return (round3(depth / atr), max(0, pivotSeq - 1))
    }

    /// ±1tick 收盘越过记 breakout；5 棒内收回记 failed；回测容差 atr*0.15 记 test。
    private static func detectBreakoutEvents(_ bars: [KlineBar], tick tickIn: Double, atr: Double?) -> [BreakoutEvent] {
        guard !bars.isEmpty else { return [] }
        let tolerance = (atr ?? 0.0) * breakoutTestToleranceAtr
        let tick = tickIn <= 0 ? 0.01 : tickIn
        let chronological = bars.reversed()
        var events: [BreakoutEvent] = []

        var runningHigh: Double?
        var runningLow: Double?
        var brokeUpSeq: Int?
        var brokeUpLevel: Double?
        var brokeDownSeq: Int?
        var brokeDownLevel: Double?

        for bar in chronological {
            let seq = bar.seq
            let close = bar.close
            let low = bar.low
            let high = bar.high

            if let rh = runningHigh, runningLow != nil {
                if close > rh + tick {
                    brokeUpSeq = seq
                    brokeUpLevel = rh
                    events.append(BreakoutEvent(
                        levelPrice: rh, levelKind: "range_high", event: "breakout",
                        triggerSeq: seq, barRange: "K\(seq)", note: "收盘突破当时区间上沿"
                    ))
                } else if let upSeq = brokeUpSeq, let upLevel = brokeUpLevel {
                    let barsAfter = seq < upSeq ? upSeq - seq : 0
                    if close < upLevel - tick && barsAfter <= breakoutReclaimBars {
                        events.append(BreakoutEvent(
                            levelPrice: upLevel, levelKind: "range_high", event: "failed",
                            triggerSeq: seq, barRange: "K\(upSeq)-K\(seq)", note: "突破后收回区间内"
                        ))
                        brokeUpSeq = nil
                        brokeUpLevel = nil
                    } else if low <= upLevel + tolerance && close > upLevel && barsAfter <= breakoutReclaimBars {
                        events.append(BreakoutEvent(
                            levelPrice: upLevel, levelKind: "range_high", event: "test",
                            triggerSeq: seq, barRange: "K\(upSeq)-K\(seq)", note: "回测上沿后仍收上沿之上"
                        ))
                    }
                }

                if let rl = runningLow, close < rl - tick {
                    brokeDownSeq = seq
                    brokeDownLevel = rl
                    events.append(BreakoutEvent(
                        levelPrice: rl, levelKind: "range_low", event: "breakout",
                        triggerSeq: seq, barRange: "K\(seq)", note: "收盘跌破当时区间下沿"
                    ))
                } else if let dnSeq = brokeDownSeq, let dnLevel = brokeDownLevel {
                    let barsAfter = seq < dnSeq ? dnSeq - seq : 0
                    if close > dnLevel + tick && barsAfter <= breakoutReclaimBars {
                        events.append(BreakoutEvent(
                            levelPrice: dnLevel, levelKind: "range_low", event: "failed",
                            triggerSeq: seq, barRange: "K\(dnSeq)-K\(seq)", note: "跌破后收回区间内"
                        ))
                        brokeDownSeq = nil
                        brokeDownLevel = nil
                    } else if high >= dnLevel - tolerance && close < dnLevel && barsAfter <= breakoutReclaimBars {
                        events.append(BreakoutEvent(
                            levelPrice: dnLevel, levelKind: "range_low", event: "test",
                            triggerSeq: seq, barRange: "K\(dnSeq)-K\(seq)", note: "回测下沿后仍收下沿之下"
                        ))
                    }
                }
            }

            runningHigh = runningHigh.map { max($0, high) } ?? high
            runningLow = runningLow.map { min($0, low) } ?? low
        }
        return events
    }

    /// 只留近端（trigger_seq≤12），每价位保留最新，同 seq 时 failed>breakout>test，最多 6 条。
    private static func dedupeBreakoutEvents(_ events: [BreakoutEvent]) -> [BreakoutEvent] {
        guard !events.isEmpty else { return [] }
        let recent = events.filter { $0.triggerSeq <= recentBreakoutMaxSeq }
        let pool = recent.isEmpty ? Array(events.suffix(maxBreakoutEvents)) : recent
        var byLevel: [String: BreakoutEvent] = [:]
        for event in pool {
            let key = "\(event.levelKind)|\(round6(event.levelPrice))"
            guard let prev = byLevel[key] else {
                byLevel[key] = event
                continue
            }
            let winner: BreakoutEvent
            if event.triggerSeq < prev.triggerSeq {
                winner = event
            } else if event.triggerSeq > prev.triggerSeq {
                winner = prev
            } else if (eventPriority[event.event] ?? 9) < (eventPriority[prev.event] ?? 9) {
                winner = event
            } else {
                winner = prev
            }
            byLevel[key] = winner
        }
        return Array(byLevel.values.sorted { $0.triggerSeq < $1.triggerSeq }.prefix(maxBreakoutEvents))
    }

    private static func computeHLCount(_ bars: [KlineBar], atr: Double?) -> HLCountState {
        guard bars.count >= 2 else {
            return HLCountState(bullCount: 0, bearCount: 0, lastBullTriggerSeq: nil,
                                lastBearTriggerSeq: nil, bullCandidate: "none",
                                bearCandidate: "none", barRange: "不适用")
        }
        var bull = 0
        var bear = 0
        var lastBull: Int?
        var lastBear: Int?
        let newest = bars[0].seq
        let oldest = bars[bars.count - 1].seq
        let resetRange = (atr ?? 0.0) * 1.2

        var olderIdx = bars.count - 1
        while olderIdx > 0 {
            let newer = bars[olderIdx - 1]
            let older = bars[olderIdx]
            let newerRange = newer.high - newer.low

            if newer.high > older.high {
                bull += 1
                lastBull = newer.seq
            } else if newer.close < older.low && resetRange > 0 && newerRange >= resetRange {
                bull = 0
            }

            if newer.low < older.low {
                bear += 1
                lastBear = newer.seq
            } else if newer.close > older.high && resetRange > 0 && newerRange >= resetRange {
                bear = 0
            }
            olderIdx -= 1
        }

        func tag(_ count: Int, _ prefix: String) -> String {
            if count <= 0 { return "none" }
            if count == 1 { return "\(prefix)1" }
            if count == 2 { return "\(prefix)2" }
            return "\(prefix)3"
        }

        return HLCountState(
            bullCount: bull, bearCount: bear,
            lastBullTriggerSeq: lastBull, lastBearTriggerSeq: lastBear,
            bullCandidate: tag(bull, "h"), bearCandidate: tag(bear, "l"),
            barRange: newest != oldest ? "K\(newest)-K\(oldest)" : "K\(newest)"
        )
    }

    /// swing 相对 close 筛选：支撑降序、阻力升序，各≤3。
    private static func structureLevels(close: Double, swings: [SwingPivot]) -> ([Double], [Double]) {
        var supports: [Double] = []
        var resistances: [Double] = []
        var seen: Set<Double> = []
        for pivot in swings.reversed() {
            let key = round8(pivot.price)
            if seen.contains(key) { continue }
            seen.insert(key)
            if pivot.kind == "low" && pivot.price < close {
                supports.append(pivot.price)
            } else if pivot.kind == "high" && pivot.price > close {
                resistances.append(pivot.price)
            }
        }
        supports.sort(by: >)
        resistances.sort()
        return (Array(supports.prefix(3)), Array(resistances.prefix(3)))
    }

    private static func measuredMoveCandidates(
        rangeHigh: Double?, rangeLow: Double?, swings: [SwingPivot],
        close: Double, lookback: Int
    ) -> [MeasuredMoveCandidate] {
        var out: [MeasuredMoveCandidate] = []
        if let rh = rangeHigh, let rl = rangeLow, rh > rl {
            let height = round6(rh - rl)
            out.append(MeasuredMoveCandidate(
                kind: "range_up", reference: "区间高度向上翻测", height: height,
                targetPrice: round6(rh + height), barRange: "K\(lookback)-K1"
            ))
            out.append(MeasuredMoveCandidate(
                kind: "range_down", reference: "区间高度向下翻测", height: height,
                targetPrice: round6(rl - height), barRange: "K\(lookback)-K1"
            ))
        }
        let highs = swings.filter { $0.kind == "high" }
        let lows = swings.filter { $0.kind == "low" }
        if let h0 = highs.first, let l0 = lows.first {
            let legUp = round6(h0.price - l0.price)
            if legUp > 0 {
                out.append(MeasuredMoveCandidate(
                    kind: "leg_up", reference: "最近leg K\(l0.seq)-K\(h0.seq)", height: legUp,
                    targetPrice: round6(close + legUp), barRange: "K\(h0.seq)-K\(l0.seq)"
                ))
                out.append(MeasuredMoveCandidate(
                    kind: "leg_down", reference: "最近leg K\(h0.seq)-K\(l0.seq)", height: legUp,
                    targetPrice: round6(close - legUp), barRange: "K\(h0.seq)-K\(l0.seq)"
                ))
            }
        }
        return out
    }

    // MARK: - 数值辅助

    private static func round3(_ v: Double) -> Double { (v * 1e3).rounded() / 1e3 }
    private static func round6(_ v: Double) -> Double { (v * 1e6).rounded() / 1e6 }
    private static func round8(_ v: Double) -> Double { (v * 1e8).rounded() / 1e8 }

    /// 数字文本化：整数值带 .0，其余使用最短表示。
    static func num(_ v: Double) -> String { "\(v)" }
}
