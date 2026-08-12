import Foundation

// MARK: - Same-provider interval derivation (ADR-0049)

/// Requested interval that cannot be safely aggregated.
enum UnsupportedDerivedInterval: Error, Equatable, LocalizedError {
    case unknownCalendar
    case unsupportedSourceTimeframe(String)
    case unsupportedTargetTimeframe(String)
    case sourceNotStrictlyLower
    case insufficientClosedBars(available: Int, needed: Int)
    case uncertainBoundaries(String)
    case emptyResult

    var errorDescription: String? {
        switch self {
        case .unknownCalendar:
            return "未知交易日历，无法安全合成周期"
        case .unsupportedSourceTimeframe(let tf):
            return "不支持的源周期：\(tf)"
        case .unsupportedTargetTimeframe(let tf):
            return "不支持的目标周期：\(tf)"
        case .sourceNotStrictlyLower:
            return "源周期必须严格小于目标周期"
        case .insufficientClosedBars(let available, let needed):
            return "同源已收盘棒不足：\(available) / 需要至少 \(needed)"
        case .uncertainBoundaries(let detail):
            return "周期边界无法确定：\(detail)"
        case .emptyResult:
            return "聚合结果为空"
        }
    }
}

/// Result of aggregating closed lower-timeframe bars into a Derived Market Series.
struct DerivedMarketSeriesResult: Sendable, Equatable {
    var series: MarketSeries
    /// Newest-first aggregated closed bars.
    var bars: [KlineBar]
}

/// Versioned same-provider aggregation from closed lower-timeframe bars only.
/// Interpolation and cross-provider assembly are forbidden.
enum IntervalDerivation {
    static var ruleVersion: String { MarketSeriesDerivation.currentRuleVersion }

    /// Derive a higher-timeframe Market Series from closed lower bars of the same provider identity.
    /// - Parameters:
    ///   - lowerBars: Newest-first bars from the source timeframe (forming head is dropped).
    ///   - sourceTimeframe: Native lower interval.
    ///   - targetTimeframe: Requested higher interval.
    ///   - baseInstrument: Provider + exchange + source symbol (unchanged across derivation).
    ///   - session: Session rules (must have a known calendar).
    ///   - priceAdjustmentPolicy: Immutable policy carried into the derived series.
    ///   - calendar: Trading calendar used for session boundaries.
    ///   - nowMs: Clock for forming-bar detection on the source series.
    static func derive(
        lowerBars: [KlineBar],
        sourceTimeframe: String,
        targetTimeframe: String,
        baseInstrument: MarketInstrument,
        session: MarketSessionRules,
        priceAdjustmentPolicy: PriceAdjustmentPolicy,
        calendar: any TradingCalendarProviding,
        nowMs: Int
    ) -> Result<DerivedMarketSeriesResult, UnsupportedDerivedInterval> {
        guard calendar.isCalendarKnown(sessionKey: session.sessionKey) else {
            return .failure(.unknownCalendar)
        }
        guard let sourceSeconds = timeframeToSeconds(sourceTimeframe) else {
            return .failure(.unsupportedSourceTimeframe(sourceTimeframe))
        }
        guard let targetSeconds = timeframeToSeconds(targetTimeframe) else {
            return .failure(.unsupportedTargetTimeframe(targetTimeframe))
        }
        guard targetSeconds > sourceSeconds, targetSeconds % sourceSeconds == 0 else {
            return .failure(.sourceNotStrictlyLower)
        }

        let ratio = targetSeconds / sourceSeconds
        let closed = DataQualityGate.closedBarsOnly(lowerBars, timeframe: sourceTimeframe, nowMs: nowMs)
        // Need at least one full target bar worth of source bars.
        guard closed.count >= ratio else {
            return .failure(.insufficientClosedBars(available: closed.count, needed: ratio))
        }

        // Work oldest-first for aggregation windows.
        let oldestFirst = closed.reversed().map { $0.normalized() }
        var aggregated: [KlineBar] = []
        var bucket: [KlineBar] = []
        var currentBucketStart: Double?

        for bar in oldestFirst {
            guard let boundary = targetBucketStartMs(
                openMs: bar.tsOpen,
                targetSeconds: targetSeconds,
                session: session,
                calendar: calendar
            ) else {
                return .failure(.uncertainBoundaries("无法对齐 \(Int64(bar.tsOpen)) 到 \(targetTimeframe) 边界"))
            }

            if let start = currentBucketStart, start != boundary {
                if let built = buildBucketBar(bucket, bucketStart: start, ratio: ratio) {
                    aggregated.append(built)
                } else if !bucket.isEmpty {
                    // Partial bucket at session edge without enough bars → uncertain, do not invent.
                    // Drop partial and continue; only complete buckets are emitted.
                }
                bucket = []
                currentBucketStart = boundary
            } else if currentBucketStart == nil {
                currentBucketStart = boundary
            }
            bucket.append(bar)
        }
        if let start = currentBucketStart, let built = buildBucketBar(bucket, bucketStart: start, ratio: ratio) {
            aggregated.append(built)
        }

        guard !aggregated.isEmpty else {
            return .failure(.emptyResult)
        }

        // Newest-first + rebase seq.
        let newestFirst = aggregated.reversed().enumerated().map { i, b in
            var bar = b
            bar.seq = i + 1
            bar.closed = true
            return bar
        }

        let series = MarketSeries(
            instrument: baseInstrument,
            timeframe: targetTimeframe,
            session: session,
            priceAdjustmentPolicy: priceAdjustmentPolicy,
            derivation: MarketSeriesDerivation(
                sourceTimeframe: sourceTimeframe,
                ruleVersion: ruleVersion
            )
        )
        return .success(DerivedMarketSeriesResult(series: series, bars: newestFirst))
    }

    // MARK: - Bucket alignment

    /// Align a source bar open to the target timeframe bucket start.
    /// For continuous sessions: floor to target duration from Unix epoch.
    /// For session calendars: floor within the same UTC-day step when continuous flooring is safe;
    /// if the open is not a calendar-valid open, fail uncertain.
    private static func targetBucketStartMs(
        openMs: Double,
        targetSeconds: Int,
        session: MarketSessionRules,
        calendar: any TradingCalendarProviding
    ) -> Double? {
        let step = Double(targetSeconds) * 1000
        guard step > 0 else { return nil }

        // Continuous / crypto: pure epoch alignment.
        if session.sessionKey == "crypto_24x7" {
            let bucket = (openMs / step).rounded(.down) * step
            return bucket
        }

        // General fixed-step alignment from epoch. Session calendars still require that
        // the source open itself be on a known step of the source series; bucket start
        // is the greatest target-aligned instant ≤ openMs.
        let bucket = (openMs / step).rounded(.down) * step

        // If the calendar can project a next open from the previous target boundary,
        // require the open to fall inside [bucket, bucket+step).
        if let close = calendar.expectedCloseMs(
            openMs: bucket,
            timeframe: secondsToTimeframeLabel(targetSeconds) ?? "",
            sessionKey: session.sessionKey
        ), openMs >= close {
            // open is past this bucket's close — should have rounded higher; reject.
            return nil
        }
        return bucket
    }

    /// Emit one closed target bar only when the bucket has a complete contiguous set of source bars.
    private static func buildBucketBar(
        _ bucket: [KlineBar],
        bucketStart: Double,
        ratio: Int
    ) -> KlineBar? {
        guard bucket.count == ratio else { return nil }
        // Require strict chronological order and matching start.
        guard let first = bucket.first, abs(first.tsOpen - bucketStart) < 1 else { return nil }
        for i in 1..<bucket.count {
            if bucket[i].tsOpen <= bucket[i - 1].tsOpen { return nil }
        }
        let high = bucket.map(\.high).max() ?? first.high
        let low = bucket.map(\.low).min() ?? first.low
        let open = first.open
        let close = bucket.last!.close
        let volume = bucket.map(\.volume).reduce(0, +)
        return KlineBar(
            seq: 0,
            tsOpen: bucketStart,
            open: open,
            high: high,
            low: low,
            close: close,
            volume: volume,
            closed: true
        ).normalized()
    }

    private static func secondsToTimeframeLabel(_ seconds: Int) -> String? {
        switch seconds {
        case 60: return "1m"
        case 300: return "5m"
        case 900: return "15m"
        case 1_800: return "30m"
        case 3_600: return "1h"
        case 7_200: return "2h"
        case 14_400: return "4h"
        case 86_400: return "1d"
        case 604_800: return "1w"
        default:
            if seconds % 86_400 == 0 { return "\(seconds / 86_400)d" }
            if seconds % 3_600 == 0 { return "\(seconds / 3_600)h" }
            if seconds % 60 == 0 { return "\(seconds / 60)m" }
            return nil
        }
    }
}
