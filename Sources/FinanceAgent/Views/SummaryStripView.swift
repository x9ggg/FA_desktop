import SwiftUI

/// 5 等宽指标卡（当前趋势 / 当前市场周期 / 下一个市场周期 / 支撑区 / 阻力区）。
struct SummaryStripView: View {
    var metrics: SummaryMetrics

    private static let trendValueColor = Color(hex: 0x86EFAC)

    var body: some View {
        HStack(spacing: 8) {
            card(title: "当前趋势", value: metrics.trend, primary: true)
            card(title: "当前市场周期", value: metrics.currentCycle)
            card(title: "下一个市场周期", value: metrics.nextCycle)
            card(title: "支撑区", value: metrics.support)
            card(title: "阻力区", value: metrics.resistance)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(height: 58) // 固定高度：卡片不参与剩余空间分配，图表区才拿得到高度
        .background(Theme.surface1)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.surface4).frame(height: 1)
        }
    }

    private func card(title: String, value: String, primary: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 10.5))
                .foregroundColor(Theme.fg2)
                .lineLimit(1)
            Text(value)
                .font(.system(size: primary ? 13.5 : 12.5, weight: .bold, design: .monospaced))
                .foregroundColor(primary ? Self.trendValueColor : Theme.fg)
                .lineLimit(1)
                .minimumScaleFactor(0.65)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(Theme.surface2)
        .overlay(
            RoundedRectangle(cornerRadius: Theme.radius)
                .stroke(Theme.surface4, lineWidth: 1)
        )
        .cornerRadius(Theme.radius)
    }
}
