import Foundation

// MARK: - Data-Quality Gate (ADR-0038)

/// Machine-readable reasons an Analysis Snapshot is ineligible for plan generation.
enum DataQualityIssueCode: String, Sendable, Equatable, Codable {
    case emptyBars = "empty_bars"
    case insufficientClosedBars = "insufficient_closed_bars"
    case outOfOrderTimestamps = "out_of_order_timestamps"
    case duplicateTimestamps = "duplicate_timestamps"
    case nonFiniteOHLC = "non_finite_ohlc"
    case invalidOHLCConsistency = "invalid_ohlc_consistency"
    case staleData = "stale_data"
    case unknownCalendarCannotAssertFreshness = "unknown_calendar_cannot_assert_freshness"
    case continuityGap = "continuity_gap"
    case formingBarInSnapshot = "forming_bar_in_snapshot"
}

struct DataQualityIssue: Sendable, Equatable, Identifiable {
    var code: DataQualityIssueCode
    var message: String
    var id: String { code.rawValue + "|" + message }

    var copyableLine: String { "[\(code.rawValue)] \(message)" }
}

/// User-observable Data-Quality No-Plan outcome (copyable, no model call).
struct DataQualityNoPlanOutcome: Sendable, Equatable {
    var series: MarketSeries
    var issues: [DataQualityIssue]
    /// Bars remain chartable for inspection.
    var chartableBars: [KlineBar]
    var provenance: SnapshotProvenance

    /// Full selectable / copyable explanation.
    var copyableExplanation: String {
        var lines: [String] = [
            "Data-Quality No-Plan",
            "原因：分析快照未通过数据质量闸门，未调用模型，未生成 Reference Trading Plan。",
            "行情序列：\(series.displaySummary)",
            "提供方：\(provenance.providerID)（\(provenance.providerTrustTier.displayName)）",
            "适配器版本：\(provenance.adapterVersion)",
        ]
        // ADR-0058: surface capture delay and adjustment epoch when known.
        if let delay = provenance.captureDelaySeconds {
            lines.append(String(format: "取数延时：%.0f 秒", delay))
        } else {
            lines.append("取数延时：未知")
        }
        if let epoch = provenance.adjustmentEpochUTC {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withFullDate, .withDashSeparatorInDate]
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            lines.append("复权基准日：\(formatter.string(from: epoch))")
        } else {
            lines.append("复权基准日：无（原始成交价或不适用）")
        }
        lines.append("问题：")
        for issue in issues {
            lines.append("  - \(issue.copyableLine)")
        }
        lines.append("说明：不合格 K 线仍可在图表中查看，但不能作为 Eligible Analysis Snapshot。")
        return lines.joined(separator: "\n")
    }

    var summaryLine: String {
        let first = issues.first?.message ?? "数据质量不足"
        if issues.count <= 1 { return "Data-Quality No-Plan：\(first)" }
        return "Data-Quality No-Plan：\(first)（共 \(issues.count) 项）"
    }
}

/// Result of evaluating bars for analysis eligibility.
enum DataQualityGateResult: Sendable, Equatable {
    case eligible(AnalysisSnapshot)
    case ineligible(DataQualityNoPlanOutcome)
}

/// Deterministic Data-Quality Gate over closed bars from one Market Series.
enum DataQualityGate {
    /// Freshness window: latest closed bar must have closed within this many expected intervals.
    static let freshnessMaxExpectedIntervals = 2

    /// Evaluate raw newest-first bars for analysis eligibility.
    /// - Parameters:
    ///   - barsRaw: Provider bars (newest-first); may include a forming head.
    ///   - series: Resolved Market Series identity (not a user alias).
    ///   - trustTier: Provider Trust Tier for provenance.
    ///   - requiredClosedBarCount: Minimum closed bars required for the analysis window.
    ///   - now: Wall clock used for freshness (injectable).
    ///   - calendar: Trading calendar seam.
    ///   - requestTime: Provenance request instant (defaults to `now`).
    ///   - adapterVersion: Snapshot Provenance adapter version.
    ///   - captureDelaySeconds: Optional fetch-time delay (ADR-0058); nil when unknown.
    ///   - adjustmentEpochUTC: Optional forward-adjustment epoch (ADR-0058); nil when raw/unknown.
    static func evaluate(
        barsRaw: [KlineBar],
        series: MarketSeries,
        trustTier: ProviderTrustTier,
        requiredClosedBarCount: Int,
        now: Date,
        calendar: any TradingCalendarProviding,
        requestTime: Date? = nil,
        adapterVersion: String = MarketDataAdapterVersion.current,
        captureDelaySeconds: TimeInterval? = nil,
        adjustmentEpochUTC: Date? = nil
    ) -> DataQualityGateResult {
        let request = requestTime ?? now
        let provenance = SnapshotProvenance.from(
            series: series,
            trustTier: trustTier,
            requestTimeUTC: request,
            adapterVersion: adapterVersion,
            captureDelaySeconds: captureDelaySeconds,
            adjustmentEpochUTC: adjustmentEpochUTC
        )

        var issues: [DataQualityIssue] = []
        let chartable = barsRaw.map { $0.normalized() }

        if barsRaw.isEmpty {
            issues.append(DataQualityIssue(
                code: .emptyBars,
                message: "没有可用 K 线"
            ))
            return .ineligible(DataQualityNoPlanOutcome(
                series: series,
                issues: issues,
                chartableBars: chartable,
                provenance: provenance
            ))
        }

        // Forming bars may appear on the chart but never enter the analysis snapshot.
        let closedRaw = closedBarsOnly(barsRaw, timeframe: series.timeframe, nowMs: Int(now.timeIntervalSince1970 * 1000))
        if closedRaw.count < requiredClosedBarCount {
            issues.append(DataQualityIssue(
                code: .insufficientClosedBars,
                message: "已收盘棒不足：\(closedRaw.count) / 需要 \(requiredClosedBarCount)"
            ))
        }

        // Normalize + rebase for model input (newest-first, seq 1 = K1).
        let normalizedClosed = rebaseClosedBars(closedRaw)

        // Structural checks run on the closed series that would be analyzed.
        issues.append(contentsOf: validateTimestampOrderAndUniqueness(normalizedClosed))
        issues.append(contentsOf: validateOHLC(normalizedClosed))

        // Freshness: forming bar does not refresh; unknown calendar cannot claim fresh.
        issues.append(contentsOf: validateFreshness(
            closedBarsNewestFirst: normalizedClosed,
            series: series,
            now: now,
            calendar: calendar
        ))

        // Continuity relative to expected session calendar.
        issues.append(contentsOf: validateContinuity(
            closedBarsNewestFirst: normalizedClosed,
            series: series,
            calendar: calendar
        ))

        // Snapshot must never contain forming bars.
        if normalizedClosed.contains(where: { !$0.closed }) {
            issues.append(DataQualityIssue(
                code: .formingBarInSnapshot,
                message: "分析快照包含未收盘棒"
            ))
        }

        if !issues.isEmpty {
            return .ineligible(DataQualityNoPlanOutcome(
                series: series,
                issues: issues,
                chartableBars: chartable,
                provenance: provenance
            ))
        }

        // Eligible: take exact required window for model input (or all if fewer constraints met).
        let window = Array(normalizedClosed.prefix(requiredClosedBarCount))
        let k1 = window.first?.tsOpen ?? 0
        let snapshot = AnalysisSnapshot(
            series: series,
            closedBars: window,
            provenance: provenance,
            k1OpenTimeUTCMs: k1
        )
        return .eligible(snapshot)
    }

    // MARK: - Closed-bar extraction

    /// Newest-first closed bars only. Forming head is dropped; a closed head is kept.
    static func closedBarsOnly(
        _ barsRaw: [KlineBar],
        timeframe: String,
        nowMs: Int
    ) -> [KlineBar] {
        guard !barsRaw.isEmpty else { return [] }
        let forming = hasFormingBarAtHead(barsRaw, timeframe: timeframe, nowMs: nowMs)
        if forming {
            return Array(barsRaw.dropFirst())
        }
        return barsRaw
    }

    // MARK: - Timestamp order / uniqueness

    /// Bars are newest-first; require strictly decreasing open times (unique).
    static func validateTimestampOrderAndUniqueness(_ barsNewestFirst: [KlineBar]) -> [DataQualityIssue] {
        var issues: [DataQualityIssue] = []
        guard barsNewestFirst.count >= 2 else { return issues }

        var seen = Set<Int64>()
        for (i, bar) in barsNewestFirst.enumerated() {
            let ts = Int64(bar.tsOpen)
            if seen.contains(ts) {
                issues.append(DataQualityIssue(
                    code: .duplicateTimestamps,
                    message: "重复时间戳 \(ts)（UTC epoch ms）"
                ))
            }
            seen.insert(ts)
            if i + 1 < barsNewestFirst.count {
                let older = Int64(barsNewestFirst[i + 1].tsOpen)
                if ts < older {
                    issues.append(DataQualityIssue(
                        code: .outOfOrderTimestamps,
                        message: "时间戳乱序：新棒 \(ts) 早于更旧棒 \(older)"
                    ))
                } else if ts == older {
                    // Also captured as duplicate; keep a single clear signal.
                }
            }
        }
        // Deduplicate issue codes while preserving order (one message per code type is enough for UI).
        return uniquedIssues(issues)
    }

    // MARK: - OHLC

    static func validateOHLC(_ bars: [KlineBar]) -> [DataQualityIssue] {
        var issues: [DataQualityIssue] = []
        for bar in bars {
            let values = [bar.open, bar.high, bar.low, bar.close]
            if values.contains(where: { !$0.isFinite }) {
                issues.append(DataQualityIssue(
                    code: .nonFiniteOHLC,
                    message: "存在非有限 OHLC（NaN/Inf），ts_open=\(Int64(bar.tsOpen))"
                ))
                continue
            }
            // After normalize(), high >= low and close/open are clamped; still reject impossible sources
            // that normalize cannot repair meaningfully (high < low before normalize is fixed, but
            // we validate the normalized contract: high >= max(o,c), low <= min(o,c)).
            if bar.high < bar.low {
                issues.append(DataQualityIssue(
                    code: .invalidOHLCConsistency,
                    message: "high < low，ts_open=\(Int64(bar.tsOpen))"
                ))
            }
            if bar.high < max(bar.open, bar.close) || bar.low > min(bar.open, bar.close) {
                issues.append(DataQualityIssue(
                    code: .invalidOHLCConsistency,
                    message: "OHLC 内部不一致，ts_open=\(Int64(bar.tsOpen))"
                ))
            }
        }
        return uniquedIssues(issues)
    }

    // MARK: - Freshness

    /// Market Data Freshness: latest closed bar within two expected bar-close intervals
    /// under the trading calendar (weekends/closures do not create false stale warnings).
    /// Forming bars are ignored. Unknown calendars cannot assert freshness.
    static func validateFreshness(
        closedBarsNewestFirst: [KlineBar],
        series: MarketSeries,
        now: Date,
        calendar: any TradingCalendarProviding
    ) -> [DataQualityIssue] {
        guard let latest = closedBarsNewestFirst.first else { return [] }

        let sessionKey = series.session.sessionKey
        if !calendar.isCalendarKnown(sessionKey: sessionKey) {
            return [DataQualityIssue(
                code: .unknownCalendarCannotAssertFreshness,
                message: "未知交易日历（session=\(sessionKey)），不能宣称行情新鲜"
            )]
        }

        guard calendar.expectedCloseMs(
            openMs: latest.tsOpen,
            timeframe: series.timeframe,
            sessionKey: sessionKey
        ) != nil else {
            return [DataQualityIssue(
                code: .unknownCalendarCannotAssertFreshness,
                message: "无法确定最新已收盘棒的预期收盘时刻（周期 \(series.timeframe)）"
            )]
        }

        // Count how many subsequent expected bars have fully closed by `now`.
        // Weekends and planned closures do not advance this count (calendar skips them).
        let nowMs = now.timeIntervalSince1970 * 1000
        var cursorOpen = latest.tsOpen
        var closedSubsequent = 0
        while closedSubsequent <= freshnessMaxExpectedIntervals {
            guard let nextOpen = calendar.expectedNextOpenMs(
                afterOpenMs: cursorOpen,
                timeframe: series.timeframe,
                sessionKey: sessionKey
            ) else {
                return [DataQualityIssue(
                    code: .unknownCalendarCannotAssertFreshness,
                    message: "无法推算预期后续开盘（周期 \(series.timeframe)）"
                )]
            }
            guard let nextClose = calendar.expectedCloseMs(
                openMs: nextOpen,
                timeframe: series.timeframe,
                sessionKey: sessionKey
            ) else {
                return [DataQualityIssue(
                    code: .unknownCalendarCannotAssertFreshness,
                    message: "无法确定预期后续收盘时刻"
                )]
            }
            if nextClose > nowMs { break }
            closedSubsequent += 1
            cursorOpen = nextOpen
        }
        if closedSubsequent > freshnessMaxExpectedIntervals {
            return [DataQualityIssue(
                code: .staleData,
                message: String(
                    format: "最新已收盘棒过期：其后已有 %d 个预期收盘，允许最多 %d 个",
                    closedSubsequent,
                    freshnessMaxExpectedIntervals
                )
            )]
        }
        return []
    }

    // MARK: - Continuity

    /// Check consecutive closed bars (oldest→newest pairs) for unexplained gaps.
    static func validateContinuity(
        closedBarsNewestFirst: [KlineBar],
        series: MarketSeries,
        calendar: any TradingCalendarProviding
    ) -> [DataQualityIssue] {
        guard closedBarsNewestFirst.count >= 2 else { return [] }
        let sessionKey = series.session.sessionKey
        // Without a known calendar we already fail freshness; skip duplicate continuity noise
        // except when calendar is known.
        guard calendar.isCalendarKnown(sessionKey: sessionKey) else { return [] }

        // Walk from older to newer: reverse of newest-first.
        let oldestFirst = Array(closedBarsNewestFirst.reversed())
        for i in 0..<(oldestFirst.count - 1) {
            let prev = oldestFirst[i]
            let next = oldestFirst[i + 1]
            if next.tsOpen <= prev.tsOpen { continue } // order issues reported separately
            if calendar.isExplainedGap(
                previousOpenMs: prev.tsOpen,
                nextOpenMs: next.tsOpen,
                timeframe: series.timeframe,
                sessionKey: sessionKey
            ) {
                continue
            }
            return [DataQualityIssue(
                code: .continuityGap,
                message: "未解释的连续性缺口：\(Int64(prev.tsOpen)) → \(Int64(next.tsOpen))（周期 \(series.timeframe)）"
            )]
        }
        return []
    }

    // MARK: - Helpers

    private static func rebaseClosedBars(_ closedRaw: [KlineBar]) -> [KlineBar] {
        closedRaw.enumerated().map { i, b in
            KlineBar(
                seq: i + 1,
                tsOpen: b.tsOpen,
                open: b.open,
                high: b.high,
                low: b.low,
                close: b.close,
                volume: b.volume,
                amount: b.amount,
                pctChg: b.pctChg,
                closed: true
            ).normalized()
        }
    }

    private static func uniquedIssues(_ issues: [DataQualityIssue]) -> [DataQualityIssue] {
        var seen = Set<DataQualityIssueCode>()
        var out: [DataQualityIssue] = []
        for issue in issues {
            if seen.insert(issue.code).inserted {
                out.append(issue)
            }
        }
        return out
    }
}
