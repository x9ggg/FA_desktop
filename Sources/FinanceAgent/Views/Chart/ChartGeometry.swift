import SwiftUI

/// 数据坐标 ↔ 屏幕坐标映射与可见范围状态。
/// x 轴为整数索引（x = n-1-i，bars[0]=最新 → 最右），y 轴为价格。
struct ChartGeometry: Equatable {
    /// 可见数据范围
    var xMin: Double
    var xMax: Double
    var yMin: Double
    var yMax: Double

    /// 绘图区（不含右侧价格轴与底部时间轴）
    var plotRect: CGRect = .zero

    static let axisWidth: CGFloat = 58 // 右侧价格轴
    static let axisHeight: CGFloat = 20 // 底部时间轴

    static let empty = ChartGeometry(xMin: 0, xMax: 1, yMin: 0, yMax: 1)

    var xSpan: Double { max(xMax - xMin, 1e-9) }
    var ySpan: Double { max(yMax - yMin, 1e-12) }

    /// 用视口 + 画布尺寸生成带 plotRect 的几何
    func laidOut(in size: CGSize) -> ChartGeometry {
        var g = self
        g.plotRect = CGRect(
            x: 0, y: 0,
            width: max(size.width - Self.axisWidth, 10),
            height: max(size.height - Self.axisHeight, 10)
        )
        return g
    }

    // MARK: 数据 → 屏幕

    func xToScreen(_ x: Double) -> CGFloat {
        plotRect.minX + CGFloat((x - xMin) / xSpan) * plotRect.width
    }

    func yToScreen(_ y: Double) -> CGFloat {
        plotRect.maxY - CGFloat((y - yMin) / ySpan) * plotRect.height
    }

    // MARK: 屏幕 → 数据

    func screenToX(_ sx: CGFloat) -> Double {
        xMin + Double((sx - plotRect.minX) / max(plotRect.width, 1)) * xSpan
    }

    func screenToY(_ sy: CGFloat) -> Double {
        yMin + Double((plotRect.maxY - sy) / max(plotRect.height, 1)) * ySpan
    }

    /// 每根K线占用的屏幕像素宽
    var barPixelWidth: CGFloat {
        plotRect.width / CGFloat(xSpan)
    }

    // MARK: 变换

    mutating func pan(dxPixels: CGFloat, dyPixels: CGFloat) {
        let dx = Double(dxPixels / max(plotRect.width, 1)) * xSpan
        let dy = Double(dyPixels / max(plotRect.height, 1)) * ySpan
        xMin -= dx; xMax -= dx
        yMin += dy; yMax += dy
    }

    /// 以 anchorX（数据坐标）为中心做 x 方向缩放；factor >1 放大（范围变小）
    mutating func zoomX(factor: Double, anchorX: Double) {
        let f = max(0.05, min(20, factor))
        let newSpan = max(2.0, min(5000.0, xSpan / f))
        let ratio = (anchorX - xMin) / xSpan
        xMin = anchorX - ratio * newSpan
        xMax = xMin + newSpan
    }

    mutating func zoomY(factor: Double, anchorY: Double) {
        let f = max(0.05, min(20, factor))
        let newSpan = ySpan / f
        let ratio = (anchorY - yMin) / ySpan
        yMin = anchorY - ratio * newSpan
        yMax = yMin + newSpan
    }

    // MARK: fitView

    /// 最右 visibleBars 根，x 两侧 0.65 边距；y = 可见 high/low ∪ EMA ∪ 决策价 +7% padding
    static func fitted(
        frame: KlineFrame,
        decisionPrices: [Double],
        visibleBars: Int = 20
    ) -> ChartGeometry {
        let n = frame.bars.count
        guard n > 0 else { return .empty }
        let shown = min(visibleBars, n)
        let xRight = Double(n - 1)
        let xLeft = Double(n - shown)
        var g = ChartGeometry(
            xMin: xLeft - 0.65,
            xMax: xRight + 0.65,
            yMin: 0, yMax: 1
        )
        var lo = Double.greatestFiniteMagnitude
        var hi = -Double.greatestFiniteMagnitude
        // bars[i] 的 x = n-1-i → 可见 i 范围 [0, shown)
        for i in 0..<shown {
            let b = frame.bars[i]
            lo = min(lo, b.low)
            hi = max(hi, b.high)
            let e = frame.indicators.ema20.indices.contains(i) ? frame.indicators.ema20[i] : .nan
            if e.isFinite {
                lo = min(lo, e)
                hi = max(hi, e)
            }
        }
        for p in decisionPrices where p.isFinite && p > 0 {
            lo = min(lo, p)
            hi = max(hi, p)
        }
        guard lo < hi else {
            let mid = lo.isFinite ? lo : 1
            g.yMin = mid * 0.99; g.yMax = mid * 1.01
            return g
        }
        let pad = (hi - lo) * 0.07
        g.yMin = lo - pad
        g.yMax = hi + pad
        return g
    }

    // MARK: 刻度

    /// "漂亮"的 y 轴刻度值
    func yTicks(target: Int = 6) -> [Double] {
        let rawStep = ySpan / Double(max(target, 2))
        let mag = pow(10, floor(log10(rawStep)))
        let norm = rawStep / mag
        let step: Double
        if norm < 1.5 { step = mag } else if norm < 3.5 { step = 2 * mag } else if norm < 7.5 { step = 5 * mag } else { step = 10 * mag }
        var ticks: [Double] = []
        var v = (yMin / step).rounded(.up) * step
        while v <= yMax {
            ticks.append(v)
            v += step
        }
        return ticks
    }

    /// x 轴（bar 索引）刻度，间隔取 2 的漂亮倍数
    func xTicks(barCount: Int, target: Int = 6) -> [Int] {
        guard barCount > 0 else { return [] }
        let span = Int(xSpan.rounded())
        let step = max(1, Int((Double(span) / Double(target)).rounded()))
        var ticks: [Int] = []
        let lo = max(0, Int(xMin.rounded(.up)))
        let hi = min(barCount - 1, Int(xMax.rounded(.down)))
        guard lo <= hi else { return [] }
        var v = (lo / step) * step
        if v < lo { v += step }
        while v <= hi {
            ticks.append(v)
            v += step
        }
        return ticks
    }
}
