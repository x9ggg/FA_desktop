import Foundation

/// 固定频率取数循环。
/// 每 intervalMs 调一次 latestSnapshot(nBars + indicatorWarmupBars + 5)，
/// 成功 yield .frame，transient 失败 yield .status 并指数退避。
final class RefreshLoop {
    private let source: any MarketDataSource
    private let nBars: Int
    private let intervalMs: Int
    private var task: Task<Void, Never>?
    private var continuation: AsyncStream<RefreshEvent>.Continuation?

    private static let maxBackoffS = 10.0
    private static let backoffBaseS = 0.5
    private static let failureThresholdS = 5.0

    init(source: any MarketDataSource, nBars: Int = 200, intervalMs: Int = 1000) {
        self.source = source
        self.nBars = nBars
        self.intervalMs = intervalMs
    }

    /// 启动循环，返回事件流。重复调用会先停掉旧循环。
    func start() -> AsyncStream<RefreshEvent> {
        stop()
        let (stream, cont) = AsyncStream<RefreshEvent>.makeStream()
        continuation = cont
        let source = self.source
        let nBars = self.nBars
        let intervalMs = self.intervalMs
        task = Task {
            await Self.run(source: source, nBars: nBars, intervalMs: intervalMs, continuation: cont)
            cont.finish()
        }
        return stream
    }

    /// 停止循环并结束事件流。取消会传导进在飞请求（socket 随之关闭）。
    func stop() {
        task?.cancel()
        task = nil
        continuation?.finish()
        continuation = nil
    }

    deinit { stop() }

    private static func run(
        source: any MarketDataSource,
        nBars: Int,
        intervalMs: Int,
        continuation: AsyncStream<RefreshEvent>.Continuation
    ) async {
        let clock = ContinuousClock()
        var consecutiveFailures = 0
        var failureStart: ContinuousClock.Instant?

        while !Task.isCancelled {
            let t0 = clock.now
            do {
                let bars = try await source.latestSnapshot(nBars + indicatorWarmupBars + 5)
                if consecutiveFailures > 0 {
                    continuation.yield(.status("")) // 清除上一条错误提示
                }
                consecutiveFailures = 0
                failureStart = nil
                if !bars.isEmpty {
                    continuation.yield(.frame(bars))
                }
            } catch let error as DataSourceError {
                switch error {
                case .transient(let message):
                    // 仅 transient 计连败并触发退避
                    consecutiveFailures += 1
                    if failureStart == nil { failureStart = clock.now }
                    let msg = message.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !msg.isEmpty {
                        continuation.yield(.status(msg))
                    } else if let start = failureStart,
                              clock.now - start >= .seconds(failureThresholdS) {
                        continuation.yield(.status("数据延迟"))
                    }
                case .rateLimited(let reason, let retryAfter):
                    // Provider Rate-Limit Pause (ADR-0055): surface and honor local wait.
                    // Do not silent-retry with the short transient exponential cap — wait the
                    // full remaining backoff (capped at the ladder max). No provider switch.
                    consecutiveFailures = 0
                    failureStart = nil
                    var msg = reason
                    if let retryAfter {
                        msg += "（约 \(Int(retryAfter.rounded(.up)))s 后可恢复）"
                    }
                    continuation.yield(.status(msg))
                    let wait = min(
                        max(retryAfter ?? ProviderRateLimitPolicy.localBackoffSeconds(forStrike: 1), 0),
                        ProviderRateLimitPolicy.maxLocalBackoffSeconds
                    )
                    if wait > 0 {
                        try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                        continue
                    }
                case .fatal(let message):
                    // Fatal / binding fault: surface once; do not backoff-loop aggressively.
                    let msg = message.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !msg.isEmpty {
                        continuation.yield(.status(msg))
                    }
                }
            } catch is CancellationError {
                break
            } catch {
                // 未知错误：不退避、不清计数，下一轮继续
            }

            if Task.isCancelled { break }

            if consecutiveFailures > 0 {
                let backoffS = min(
                    backoffBaseS * pow(2.0, Double(consecutiveFailures - 1)),
                    maxBackoffS)
                try? await Task.sleep(nanoseconds: UInt64(backoffS * 1_000_000_000))
                continue
            }

            // 固定频率：sleep = interval - 本次耗时
            let elapsed = clock.now - t0
            let elapsedMs = Double(elapsed.components.seconds) * 1000
                + Double(elapsed.components.attoseconds) / 1e15
            let sleepMs = Double(intervalMs) - elapsedMs
            if sleepMs > 0 {
                try? await Task.sleep(nanoseconds: UInt64(sleepMs * 1_000_000))
            }
        }
    }
}
