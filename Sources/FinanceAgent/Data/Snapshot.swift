import Foundation

/// 快照构建：barsRaw 恒为 newest-first；AI 分析帧永远只含已收盘棒。

/// 取最新的 n 根已收盘棒（仅当 index 0 真在形成中才跳过它）。
private func newestClosedSlice(_ barsRaw: [KlineBar], n: Int, forming: Bool) -> [KlineBar]? {
    guard !barsRaw.isEmpty, n >= 1 else { return nil }
    if forming {
        guard barsRaw.count >= n + 1 else { return nil }
        return Array(barsRaw[1..<(n + 1)])
    }
    guard barsRaw.count >= n else { return nil }
    return Array(barsRaw[0..<n])
}

/// 已收盘棒重编号：seq = 1..（1 = 最新已收盘），closed = true，并 normalize。
private func rebaseClosedBars(_ closedRaw: [KlineBar]) -> [KlineBar] {
    closedRaw.enumerated().map { i, b in
        KlineBar(
            seq: i + 1,
            tsOpen: b.tsOpen,
            open: b.open,
            high: b.high,
            low: b.low,
            close: b.close,
            volume: b.volume,
            closed: true
        ).normalized()
    }
}

/// AI 分析帧：n 根最新**已收盘**棒。
/// 指标用 min(n + indicatorWarmupBars, 可用已收盘数) 根预热计算，但只返回前 n 根。
/// 已收盘棒不足 n 根返回 nil。
func buildAnalysisFrame(
    barsRaw: [KlineBar],
    n: Int,
    symbol: String,
    timeframe: String,
    nowMs: Int? = nil
) -> KlineFrame? {
    let forming = hasFormingBarAtHead(barsRaw, timeframe: timeframe.isEmpty ? nil : timeframe, nowMs: nowMs)
    let availClosed = barsRaw.count - (forming ? 1 : 0)
    guard availClosed >= n else { return nil }

    let fetchN = min(n + indicatorWarmupBars, availClosed)
    guard let closedRaw = newestClosedSlice(barsRaw, n: fetchN, forming: forming),
          closedRaw.count >= n
    else { return nil }

    let rebasedAll = rebaseClosedBars(closedRaw)
    let indicatorsAll = computeIndicators(bars: rebasedAll)
    let rebased = Array(rebasedAll.prefix(n))
    let indicators = IndicatorBundle(
        ema20: Array(indicatorsAll.ema20.prefix(n)),
        atr14: Array(indicatorsAll.atr14.prefix(n))
    )
    return KlineFrame(
        symbol: symbol,
        timeframe: timeframe,
        bars: rebased,
        indicators: indicators,
        snapshotTsLocalMs: nowLocalMs()
    )
}

/// 实时帧（仅 UI 用）：形成中棒（seq = 0, closed = false）+ nClosed 根已收盘棒。
/// AI 分析必须继续用 buildAnalysisFrame。
func buildLiveFrame(
    barsRaw: [KlineBar],
    nClosed: Int,
    symbol: String,
    timeframe: String,
    nowMs: Int? = nil
) -> KlineFrame? {
    let hasForming = hasFormingBarAtHead(barsRaw, timeframe: timeframe.isEmpty ? nil : timeframe, nowMs: nowMs)
    let raw: [KlineBar]
    if hasForming {
        guard barsRaw.count >= nClosed + 1 else { return nil }
        raw = Array(barsRaw[0..<(nClosed + 1)])
    } else {
        guard barsRaw.count >= nClosed else { return nil }
        raw = Array(barsRaw[0..<nClosed])
    }

    var rebased: [KlineBar] = []
    rebased.reserveCapacity(raw.count)
    var closedIdx = 0
    for (i, b) in raw.enumerated() {
        let isForming = hasForming && i == 0
        let seq: Int
        if isForming {
            seq = 0
        } else {
            seq = closedIdx + 1
            closedIdx += 1
        }
        rebased.append(
            KlineBar(
                seq: seq,
                tsOpen: b.tsOpen,
                open: b.open,
                high: b.high,
                low: b.low,
                close: b.close,
                volume: b.volume,
                closed: !isForming
            ).normalized()
        )
    }
    let indicators = computeIndicators(bars: rebased)
    return KlineFrame(
        symbol: symbol,
        timeframe: timeframe,
        bars: rebased,
        indicators: indicators,
        snapshotTsLocalMs: nowLocalMs()
    )
}
