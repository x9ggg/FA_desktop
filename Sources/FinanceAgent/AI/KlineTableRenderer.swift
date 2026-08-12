import Foundation

/// K 线数据表渲染（列顺序与格式保持稳定，newest-first）。
enum KlineTableRenderer {
    static func renderKlineTable(_ frame: KlineFrame, limit: Int? = nil) -> String {
        var lines = [
            "序号 | 时间                | 开盘价    | 最高价    | 最低价    | 收盘价    | 阳阴 | 成交量    | EMA20     | ATR14",
            "-----+--------------------+----------+----------+----------+----------+------+----------+-----------+----------",
        ]
        let bars = limit != nil ? Array(frame.bars.prefix(limit!)) : frame.bars
        for (i, bar) in bars.enumerated() {
            let ema = i < frame.indicators.ema20.count ? frame.indicators.ema20[i] : Double.nan
            let atr = i < frame.indicators.atr14.count ? frame.indicators.atr14[i] : Double.nan
            let emaStr = ema.isNaN ? "N/A" : String(format: "%.4f", ema)
            let atrStr = atr.isNaN ? "N/A" : String(format: "%.4f", atr)
            let yangYin = KlineFeatures.barCandleDirectionLabel(bar)
            let dt = TimeFormat.epochForDisplay(bar.tsOpen, short: true)
            let row = KlineFeatures.pad("\(bar.seq)", 4) + " | "
                + KlineFeatures.pad(dt, 19) + " | "
                + String(format: "%-9.4f", bar.open) + " | "
                + String(format: "%-9.4f", bar.high) + " | "
                + String(format: "%-9.4f", bar.low) + " | "
                + String(format: "%-9.4f", bar.close) + " | "
                + KlineFeatures.pad(yangYin, 4) + " | "
                + String(format: "%-9.0f", bar.volume) + " | "
                + KlineFeatures.pad(emaStr, 10) + " | "
                + atrStr
            lines.append(row)
        }
        lines.append(PromptLibrary.shared.internalText("_KLINE_INDICATOR_NOTE"))
        return lines.joined(separator: "\n")
    }
}
