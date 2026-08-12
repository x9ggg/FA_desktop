import SwiftUI

/// 由原 theme/tokens.py 收敛而来的唯一颜色/字体资源集（深色为主）。
enum Theme {
    // 背景层级
    static let bg = Color(hex: 0x0A0E14)
    static let surface1 = Color(hex: 0x161B22)
    static let surface2 = Color(hex: 0x1C2128)
    static let surface3 = Color(hex: 0x21262D)
    static let surface4 = Color(hex: 0x30363D)
    static let chartBG = Color(hex: 0x0D1117)

    // 文字
    static let fg = Color(hex: 0xE6EDF3)
    static let fg2 = Color(hex: 0x8B949E)
    static let fg3 = Color(hex: 0x6E7681)

    // 强调与语义
    static let accent = Color(hex: 0x2DD4BF) // 青
    static let accentBlue = Color(hex: 0x38BDF8)
    static let success = Color(hex: 0x22C55E)
    static let danger = Color(hex: 0xEF4444)
    static let warning = Color(hex: 0xF59E0B)

    // 交易/图表统一色彩
    static let chartUp = Color(hex: 0x00D084)
    static let chartDown = Color(hex: 0xFF4757)
    static let emaLine = Color(red: 1, green: 200/255, blue: 0)
    static let entryLine = Color(red: 30/255, green: 144/255, blue: 1)
    static let tp1Line = Color(red: 0, green: 200/255, blue: 80/255)
    static let tp2Line = Color(red: 100/255, green: 220/255, blue: 140/255)
    static let slLine = Color(red: 220/255, green: 50/255, blue: 50/255)
    static let supportLine = Color(red: 34/255, green: 197/255, blue: 94/255).opacity(0.7)
    static let resistanceLine = Color(red: 245/255, green: 158/255, blue: 11/255).opacity(0.7)
    static let seqLabel = Color(hex: 0xB4B4B4)

    static let radius: CGFloat = 6
    static let spacing: CGFloat = 8

    static func mono(_ size: CGFloat) -> Font { .system(size: size, design: .monospaced) }
}

extension Color {
    init(hex: UInt32) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }
}
