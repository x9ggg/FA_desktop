import Foundation
import SwiftUI

/// 会话 token 账本：累加 usage，按上下文窗口给出占用比例与 80%/95% 告警标志。
@MainActor
final class TokenLedger: ObservableObject {
    @Published private(set) var total = AIUsage()
    @Published var contextWindow: Int

    init(contextWindow: Int = 128_000) {
        self.contextWindow = contextWindow
    }

    func add(_ usage: AIUsage) {
        var t = total
        t.add(usage)
        total = t
    }

    /// 覆盖式设置（上游给的是累计快照时用它，避免重复计入）
    func setTotal(_ usage: AIUsage) {
        total = usage
    }

    func reset() {
        total = AIUsage()
    }

    /// 最近一次上下文占用估计：prompt + completion。
    var contextUsed: Int {
        total.promptTokens + total.completionTokens
    }

    /// 上下文占用百分比（0–100+）。
    var contextUsedPct: Double {
        guard contextWindow > 0 else { return 0 }
        return Double(contextUsed) / Double(contextWindow) * 100
    }

    /// 80% 告警
    var isWarning80: Bool { contextUsedPct >= 80 }
    /// 95% 严重告警
    var isCritical95: Bool { contextUsedPct >= 95 }

    /// 缓存命中率（0–1）。
    var cacheHitRate: Double {
        guard total.promptTokens > 0 else { return 0 }
        return Double(total.cachedPromptTokens) / Double(total.promptTokens)
    }
}
