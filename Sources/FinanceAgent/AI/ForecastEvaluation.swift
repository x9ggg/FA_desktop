import Foundation

// MARK: - Vocabulary separation (ADR-0003, 0008, 0028, 0029, 0030)

/// Strict display labels so Accuracy, Model Confidence, Model Forecast Probability,
/// and Preliminary Replay Win Rate are never conflated.
enum ForecastMetricVocabulary {
    static let modelForecastProbability = "Model Forecast Probability"
    static let modelForecastProbabilityZH = "模型预测概率"
    /// Required qualifier: percentages are uncalibrated product display values.
    static let modelForecastProbabilityQualifier = "未校准概率（非历史频率、非方案门槛、非校准胜率）"

    static let modelConfidence = "Model Confidence"
    static let modelConfidenceZH = "模型置信度"
    static let modelConfidenceQualifier = "未校准主观判断（非经验胜率、非方案硬门槛）"

    static let nextBarForecastAccuracy = "Next-Bar Forecast Accuracy"
    static let nextBarForecastAccuracyZH = "下一棒预测准确率"
    static let cycleForecastAccuracy = "Cycle Forecast Accuracy"
    static let cycleForecastAccuracyZH = "周期预测准确率"
    static let accuracyQualifier = "相对可比样本组的经验命中率（非 Model Confidence、非 Model Forecast Probability）"

    static let preliminaryReplayWinRate = "Preliminary Replay Win Rate"
    static let preliminaryReplayWinRateZH = "初步回放胜率"
    static let preliminaryReplayWinRateQualifier =
        "方案回放主结果频率（非预测准确率、非模型置信度）"

    /// Combined headline for next-bar / cycle forecast chips in the UI.
    static func forecastProbabilityHeadline(percentParts: String) -> String {
        "\(modelForecastProbability)（\(modelForecastProbabilityZH)，\(modelForecastProbabilityQualifier)） \(percentParts)"
    }

    /// Assert pairwise label uniqueness for tests / guards.
    static var allPrimaryLabels: [String] {
        [
            modelForecastProbability,
            modelConfidence,
            nextBarForecastAccuracy,
            cycleForecastAccuracy,
            preliminaryReplayWinRate,
        ]
    }
}

// MARK: - Observed Bar Direction (CONTEXT / ADR-0030)

/// Deterministic next-bar label used for Forecast Evaluation.
enum ObservedBarDirection: String, Sendable, Codable, Equatable, CaseIterable {
    case bullish
    case bearish
    case neutral

    var displayZH: String {
        switch self {
        case .bullish: return "阳线"
        case .bearish: return "阴线"
        case .neutral: return "中性"
        }
    }
}

/// Observed Bar Direction classifier.
///
/// Rules (exact):
/// - Invalid range (high < low after normalize guard, or high == low / non-finite OHLC) → neutral
/// - Body ≤ 25% of full range → neutral
/// - Else close > open → bullish; close < open → bearish
/// - close == open is already body 0 ≤ 25% → neutral
enum ObservedBarDirectionClassifier {
    /// Body / full-range threshold: body **no more than** 25% of range is neutral.
    static let neutralBodyRatioMax = 0.25

    static func classify(_ bar: KlineBar) -> ObservedBarDirection {
        let high = bar.high
        let low = bar.low
        let open = bar.open
        let close = bar.close

        // Invalid / non-finite OHLC → neutral
        guard high.isFinite, low.isFinite, open.isFinite, close.isFinite,
              high >= low, open >= low, open <= high, close >= low, close <= high else {
            return .neutral
        }

        let fullRange = high - low
        // Invalid or zero range → neutral
        guard fullRange > 0 else { return .neutral }

        let body = abs(close - open)
        let bodyRatio = body / fullRange
        if bodyRatio <= neutralBodyRatioMax {
            return .neutral
        }
        if close > open { return .bullish }
        if close < open { return .bearish }
        return .neutral
    }
}

// MARK: - Probability distribution helpers

/// Issued next-bar probability distribution (percent 0–100 or fractions 0–1).
struct NextBarProbabilityDistribution: Equatable, Sendable, Codable {
    /// Probabilities in [0, 1] that sum approximately to 1.
    var bullish: Double
    var bearish: Double
    var neutral: Double

    /// Parse from stage2-style percentages (0–100) or fractions (0–1).
    static func fromPercents(bullish: Double, bearish: Double, neutral: Double) -> NextBarProbabilityDistribution {
        let raw = [bullish, bearish, neutral]
        let total = raw.reduce(0, +)
        // Treat values as already fractions when total ≤ 1.5
        if total > 0, total <= 1.5 {
            return NextBarProbabilityDistribution(bullish: bullish, bearish: bearish, neutral: neutral)
        }
        if total <= 0 {
            return NextBarProbabilityDistribution(bullish: 1.0 / 3, bearish: 1.0 / 3, neutral: 1.0 / 3)
        }
        return NextBarProbabilityDistribution(
            bullish: bullish / total,
            bearish: bearish / total,
            neutral: neutral / total
        )
    }

    static func fromJSON(_ probs: JSONValue) -> NextBarProbabilityDistribution? {
        guard probs.objectValue != nil else { return nil }
        let b = probs["bullish"].doubleValue
        let r = probs["bearish"].doubleValue
        let n = probs["neutral"].doubleValue
        guard let b, let r, let n else { return nil }
        return fromPercents(bullish: b, bearish: r, neutral: n)
    }

    var asPercentJSON: JSONValue {
        .object([
            "bullish": .number((bullish * 100).rounded()),
            "bearish": .number((bearish * 100).rounded()),
            "neutral": .number((neutral * 100).rounded()),
        ])
    }

    /// Highest-probability class (tie-break: bullish → bearish → neutral).
    var argmax: ObservedBarDirection {
        var best: ObservedBarDirection = .bullish
        var bestVal = bullish
        if bearish > bestVal {
            best = .bearish
            bestVal = bearish
        }
        if neutral > bestVal {
            best = .neutral
        }
        return best
    }

    /// Multi-class Brier score: Σ (p_i − o_i)² ∈ [0, 2] for 3 classes.
    func brierScore(observed: ObservedBarDirection) -> Double {
        func oneHot(_ d: ObservedBarDirection) -> (Double, Double, Double) {
            switch d {
            case .bullish: return (1, 0, 0)
            case .bearish: return (0, 1, 0)
            case .neutral: return (0, 0, 1)
            }
        }
        let o = oneHot(observed)
        let db = bullish - o.0
        let dr = bearish - o.1
        let dn = neutral - o.2
        return db * db + dr * dr + dn * dn
    }

    /// Whether the argmax class matches the observed direction (hard hit).
    func isHit(observed: ObservedBarDirection) -> Bool {
        argmax == observed
    }
}

/// Issued market-cycle probability distribution over the 8 cycle classes.
struct CycleProbabilityDistribution: Equatable, Sendable, Codable {
    /// Probabilities in [0, 1] keyed by `MarketCycleClass.rawValue`.
    var probabilities: [String: Double]

    static func fromPercents(_ raw: [String: Double]) -> CycleProbabilityDistribution {
        let total = raw.values.reduce(0, +)
        if total > 0, total <= 1.5 {
            return CycleProbabilityDistribution(probabilities: raw)
        }
        guard total > 0 else {
            let equal = 1.0 / Double(MarketCycleClass.forecastOrder.count)
            var u: [String: Double] = [:]
            for c in MarketCycleClass.forecastOrder { u[c.rawValue] = equal }
            return CycleProbabilityDistribution(probabilities: u)
        }
        var out: [String: Double] = [:]
        for (k, v) in raw { out[k] = v / total }
        return CycleProbabilityDistribution(probabilities: out)
    }

    static func fromJSON(_ probs: JSONValue) -> CycleProbabilityDistribution? {
        guard let obj = probs.objectValue else { return nil }
        var raw: [String: Double] = [:]
        for c in MarketCycleClass.forecastOrder {
            if let v = obj[c.rawValue]?.doubleValue {
                raw[c.rawValue] = v
            } else {
                raw[c.rawValue] = 0
            }
        }
        return fromPercents(raw)
    }

    /// Highest-probability class; ties broken by `MarketCycleClass.forecastOrder`.
    var argmax: MarketCycleClass {
        var best: MarketCycleClass = .tradingRange
        var bestVal = -1.0
        for c in MarketCycleClass.forecastOrder {
            let v = probabilities[c.rawValue] ?? 0
            if v > bestVal {
                bestVal = v
                best = c
            }
        }
        return best
    }

    func isHit(observed: MarketCycleClass) -> Bool {
        argmax == observed
    }

    /// Multi-class Brier over the 8 cycle classes.
    func brierScore(observed: MarketCycleClass) -> Double {
        var sum = 0.0
        for c in MarketCycleClass.forecastOrder {
            let p = probabilities[c.rawValue] ?? 0
            let o = c == observed ? 1.0 : 0.0
            let d = p - o
            sum += d * d
        }
        return sum
    }
}

// MARK: - Calibration cohort (ADR-0018)

/// Comparable sample group for forecast accuracy (never pooled across strategy versions).
struct ForecastAccuracyCohort: Hashable, Sendable, Codable, Equatable {
    /// Exact Strategy Version identity (model + prompts + material rules + related versions).
    var strategyVersion: String
    var marketDataProviderID: String
    var priceAdjustmentPolicy: String
    /// Optional further segment (timeframe / asset class) when sample size supports it.
    var timeframe: String?
    var assetClass: String?

    var identityKey: String {
        var parts = [
            strategyVersion,
            marketDataProviderID,
            priceAdjustmentPolicy,
        ]
        if let timeframe, !timeframe.isEmpty { parts.append("tf=\(timeframe)") }
        if let assetClass, !assetClass.isEmpty { parts.append("asset=\(assetClass)") }
        return parts.joined(separator: "|")
    }
}

// MARK: - Source Analysis Trace eligibility

/// Link from a Forecast Evaluation back to its source Analysis Trace / Run.
/// Deleted or invalidated traces must not enter accuracy stats (acceptance #13).
struct ForecastEvaluationSource: Equatable, Sendable, Codable {
    var analysisRunID: String
    /// When the source Analysis Trace file is deleted by the user.
    var isDeleted: Bool
    /// When the source run/trace is marked invalid (failed integrity, explicit invalidation).
    var isInvalidated: Bool

    var isEligibleForAccuracy: Bool {
        !isDeleted && !isInvalidated
    }

    static func eligible(runID: String) -> ForecastEvaluationSource {
        ForecastEvaluationSource(analysisRunID: runID, isDeleted: false, isInvalidated: false)
    }
}

// MARK: - Immutable Forecast Evaluation (next bar) — ADR-0030

/// Immutable comparison created after a next-bar forecast's target bar closes.
/// Stores the original probability distribution, observed direction, hit, and Brier score.
struct NextBarForecastEvaluation: Equatable, Sendable, Codable, Identifiable {
    let id: String
    /// Wall-clock / logical time when the evaluation was created (target bar closed).
    let evaluatedAtUTC: Date
    /// Original issued distribution (immutable copy).
    let issuedDistribution: NextBarProbabilityDistribution
    /// Model's declared top class at issue time (may differ from recomputed argmax only if corrupted).
    let issuedTopDirection: ObservedBarDirection
    let observedDirection: ObservedBarDirection
    let hit: Bool
    /// Multi-class Brier score (lower is better).
    let brierScore: Double
    let cohort: ForecastAccuracyCohort
    let source: ForecastEvaluationSource
    /// Open time of the evaluated target bar (UTC ms).
    let targetBarOpenTimeUTCMs: Double

    /// Create an immutable evaluation once the target bar has closed.
    /// Returns `nil` when the forecast was unpredictable / missing probabilities.
    static func create(
        id: String = UUID().uuidString.lowercased(),
        evaluatedAtUTC: Date = Date(),
        issuedDistribution: NextBarProbabilityDistribution,
        issuedTopDirection: ObservedBarDirection? = nil,
        targetBar: KlineBar,
        cohort: ForecastAccuracyCohort,
        source: ForecastEvaluationSource
    ) -> NextBarForecastEvaluation {
        let observed = ObservedBarDirectionClassifier.classify(targetBar)
        let top = issuedTopDirection ?? issuedDistribution.argmax
        let hit = issuedDistribution.isHit(observed: observed)
        let brier = issuedDistribution.brierScore(observed: observed)
        return NextBarForecastEvaluation(
            id: id,
            evaluatedAtUTC: evaluatedAtUTC,
            issuedDistribution: issuedDistribution,
            issuedTopDirection: top,
            observedDirection: observed,
            hit: hit,
            brierScore: brier,
            cohort: cohort,
            source: source,
            targetBarOpenTimeUTCMs: targetBar.tsOpen
        )
    }

    /// Parse a stage2 `next_bar_prediction` object and evaluate against a closed target bar.
    /// Auto-creates an immutable Forecast Evaluation after the target closes (acceptance #4).
    static func createFromPredictionJSON(
        prediction: JSONValue,
        targetBar: KlineBar,
        cohort: ForecastAccuracyCohort,
        source: ForecastEvaluationSource,
        evaluatedAtUTC: Date = Date(),
        id: String = UUID().uuidString.lowercased()
    ) -> NextBarForecastEvaluation? {
        if prediction["unpredictable"].boolValue == true { return nil }
        guard let dist = NextBarProbabilityDistribution.fromJSON(prediction["probabilities"]) else {
            return nil
        }
        var issuedTop: ObservedBarDirection?
        if let d = prediction["direction"].stringValue,
           let parsed = ObservedBarDirection(rawValue: d) {
            issuedTop = parsed
        }
        return create(
            id: id,
            evaluatedAtUTC: evaluatedAtUTC,
            issuedDistribution: dist,
            issuedTopDirection: issuedTop,
            targetBar: targetBar,
            cohort: cohort,
            source: source
        )
    }

    func asJSON() -> JSONValue {
        .object([
            "kind": .string("next_bar_forecast_evaluation"),
            "evaluation_id": .string(id),
            "evaluated_at_utc": .string(AnalysisTraceEncoding.iso8601UTC(evaluatedAtUTC)),
            "issued_probabilities": issuedDistribution.asPercentJSON,
            "issued_top_direction": .string(issuedTopDirection.rawValue),
            "observed_bar_direction": .string(observedDirection.rawValue),
            "hit": .bool(hit),
            "brier_score": .number(brierScore),
            "strategy_version": .string(cohort.strategyVersion),
            "cohort_key": .string(cohort.identityKey),
            "source_run_id": .string(source.analysisRunID),
            "source_deleted": .bool(source.isDeleted),
            "source_invalidated": .bool(source.isInvalidated),
            "target_bar_open_time_utc_ms": .number(targetBarOpenTimeUTCMs),
            // Immutable: no mutation API exists.
            "immutable": .bool(true),
        ])
    }
}

// MARK: - Market Cycle Forecast Evaluation (ADR-0031, 0032)

/// Immutable evaluation of a Market Cycle Forecast at the fixed +20 closed-bar horizon.
struct CycleForecastEvaluation: Equatable, Sendable, Codable, Identifiable {
    let id: String
    let evaluatedAtUTC: Date
    let issuedDistribution: CycleProbabilityDistribution
    let issuedTopCycle: MarketCycleClass
    /// Observed Market Cycle from the versioned deterministic classifier.
    let observedCycle: MarketCycleClass
    let classifierVersion: String
    let hit: Bool
    let brierScore: Double
    let cohort: ForecastAccuracyCohort
    let source: ForecastEvaluationSource
    /// Always `MarketCycleForecastHorizon.closedBarsAfterSnapshot`.
    let horizonClosedBars: Int

    static func create(
        id: String = UUID().uuidString.lowercased(),
        evaluatedAtUTC: Date = Date(),
        issuedDistribution: CycleProbabilityDistribution,
        issuedTopCycle: MarketCycleClass? = nil,
        observedCycle: MarketCycleClass,
        classifierVersion: String = MarketCycleClassifier.version,
        cohort: ForecastAccuracyCohort,
        source: ForecastEvaluationSource,
        horizonClosedBars: Int = MarketCycleForecastHorizon.closedBarsAfterSnapshot
    ) -> CycleForecastEvaluation {
        let top = issuedTopCycle ?? issuedDistribution.argmax
        return CycleForecastEvaluation(
            id: id,
            evaluatedAtUTC: evaluatedAtUTC,
            issuedDistribution: issuedDistribution,
            issuedTopCycle: top,
            observedCycle: observedCycle,
            classifierVersion: classifierVersion,
            hit: issuedDistribution.isHit(observed: observedCycle),
            brierScore: issuedDistribution.brierScore(observed: observedCycle),
            cohort: cohort,
            source: source,
            horizonClosedBars: horizonClosedBars
        )
    }

    /// Evaluate when 20 closed bars after the snapshot are available.
    /// Returns `nil` if horizon not reached, prediction unpredictable, or classifier cannot label.
    static func createFromPredictionJSON(
        prediction: JSONValue,
        barsNewestFirst: [KlineBar],
        snapshotK1OpenTimeUTCMs: Double,
        cohort: ForecastAccuracyCohort,
        source: ForecastEvaluationSource,
        evaluatedAtUTC: Date = Date(),
        id: String = UUID().uuidString.lowercased()
    ) -> CycleForecastEvaluation? {
        if prediction["unpredictable"].boolValue == true { return nil }
        guard let dist = CycleProbabilityDistribution.fromJSON(prediction["probabilities"]) else {
            return nil
        }
        guard let observed = MarketCycleClassifier.observedCycleAtHorizon(
            barsNewestFirst: barsNewestFirst,
            snapshotK1OpenTimeUTCMs: snapshotK1OpenTimeUTCMs
        ) else {
            return nil
        }
        var issuedTop: MarketCycleClass?
        if let c = prediction["cycle"].stringValue {
            issuedTop = MarketCycleClass(rawValue: c)
        }
        return create(
            id: id,
            evaluatedAtUTC: evaluatedAtUTC,
            issuedDistribution: dist,
            issuedTopCycle: issuedTop,
            observedCycle: observed,
            cohort: cohort,
            source: source
        )
    }

    func asJSON() -> JSONValue {
        var probs: [String: JSONValue] = [:]
        for (k, v) in issuedDistribution.probabilities {
            probs[k] = .number((v * 100).rounded())
        }
        return .object([
            "kind": .string("cycle_forecast_evaluation"),
            "evaluation_id": .string(id),
            "evaluated_at_utc": .string(AnalysisTraceEncoding.iso8601UTC(evaluatedAtUTC)),
            "issued_probabilities": .object(probs),
            "issued_top_cycle": .string(issuedTopCycle.rawValue),
            "observed_market_cycle": .string(observedCycle.rawValue),
            "classifier_version": .string(classifierVersion),
            "horizon_closed_bars": .number(Double(horizonClosedBars)),
            "hit": .bool(hit),
            "brier_score": .number(brierScore),
            "strategy_version": .string(cohort.strategyVersion),
            "cohort_key": .string(cohort.identityKey),
            "source_run_id": .string(source.analysisRunID),
            "source_deleted": .bool(source.isDeleted),
            "source_invalidated": .bool(source.isInvalidated),
            "immutable": .bool(true),
        ])
    }
}

// MARK: - Human Cycle Correction (append-only; ADR-0032)

/// Append-only reviewer label attached alongside a classifier result.
/// Never rewrites the original Forecast Evaluation or historical classifier-based accuracy.
struct HumanCycleCorrection: Equatable, Sendable, Codable, Identifiable {
    let id: String
    /// Evaluation this correction sits beside (does not mutate it).
    let cycleEvaluationID: String
    /// Snapshot of the classifier result at correction time (audit).
    let originalClassifierCycle: MarketCycleClass
    let classifierVersion: String
    let correctedCycle: MarketCycleClass
    let correctedAtUTC: Date
    let reviewerNote: String

    init(
        id: String = UUID().uuidString.lowercased(),
        cycleEvaluationID: String,
        originalClassifierCycle: MarketCycleClass,
        classifierVersion: String = MarketCycleClassifier.version,
        correctedCycle: MarketCycleClass,
        correctedAtUTC: Date = Date(),
        reviewerNote: String = ""
    ) {
        self.id = id
        self.cycleEvaluationID = cycleEvaluationID
        self.originalClassifierCycle = originalClassifierCycle
        self.classifierVersion = classifierVersion
        self.correctedCycle = correctedCycle
        self.correctedAtUTC = correctedAtUTC
        self.reviewerNote = reviewerNote
    }

    /// Corrections never mutate evaluations — factory returns a new record only.
    static func append(
        to evaluation: CycleForecastEvaluation,
        correctedCycle: MarketCycleClass,
        reviewerNote: String = "",
        at date: Date = Date()
    ) -> HumanCycleCorrection {
        HumanCycleCorrection(
            cycleEvaluationID: evaluation.id,
            originalClassifierCycle: evaluation.observedCycle,
            classifierVersion: evaluation.classifierVersion,
            correctedCycle: correctedCycle,
            correctedAtUTC: date,
            reviewerNote: reviewerNote
        )
    }

    func asJSON() -> JSONValue {
        .object([
            "kind": .string("human_cycle_correction"),
            "correction_id": .string(id),
            "cycle_evaluation_id": .string(cycleEvaluationID),
            "original_classifier_cycle": .string(originalClassifierCycle.rawValue),
            "classifier_version": .string(classifierVersion),
            "corrected_cycle": .string(correctedCycle.rawValue),
            "corrected_at_utc": .string(AnalysisTraceEncoding.iso8601UTC(correctedAtUTC)),
            "reviewer_note": .string(reviewerNote),
            // Explicit: append-only sidecar; does not rewrite evaluation or historical accuracy.
            "rewrites_evaluation": .bool(false),
            "rewrites_historical_accuracy": .bool(false),
        ])
    }
}

// MARK: - Accuracy aggregates and display disclosures

/// Display-policy namespace. Accuracy reports are available for every non-empty cohort.
enum ForecastAccuracyDisplayPolicy {
    /// Below this count, show an explicit uncertainty warning without hiding the metric.
    static let lowSampleWarningThreshold = 20

    /// Build the disclosures that travel with every displayed binary accuracy rate.
    static func metadata(
        sampleSize: Int,
        successCount: Int
    ) -> ForecastAccuracyDisplayMetadata {
        let boundedSampleSize = max(sampleSize, 1)
        let boundedSuccessCount = min(max(successCount, 0), boundedSampleSize)
        let n = Double(boundedSampleSize)
        let p = Double(boundedSuccessCount) / n

        // Wilson score interval: bounded and useful even when n = 1.
        let z = 1.959963984540054
        let zSquared = z * z
        let denominator = 1 + zSquared / n
        let center = (p + zSquared / (2 * n)) / denominator
        let margin = z * sqrt((p * (1 - p) + zSquared / (4 * n)) / n) / denominator
        let lower = max(0, center - margin)
        let upper = min(1, center + margin)
        let warning = sampleSize < lowSampleWarningThreshold
            ? "低样本提示：n=\(sampleSize) 的经验比例不稳定，95% 置信区间较宽"
            : nil

        return ForecastAccuracyDisplayMetadata(
            confidenceInterval95: lower...upper,
            lowSampleWarning: warning
        )
    }
}

/// Uncertainty disclosures attached to an accuracy percentage.
struct ForecastAccuracyDisplayMetadata: Equatable, Sendable {
    var confidenceInterval95: ClosedRange<Double>
    var lowSampleWarning: String?
}

/// Display payload for Next-Bar Forecast Accuracy.
struct NextBarForecastAccuracyReport: Equatable, Sendable {
    var cohort: ForecastAccuracyCohort
    var sampleSize: Int
    /// Share of evaluations whose argmax matches Observed Bar Direction.
    var hitRate: Double
    /// Mean multi-class Brier score across the cohort sample.
    var meanBrierScore: Double
    /// Wilson 95% confidence interval for the empirical hit rate.
    var confidenceInterval95: ClosedRange<Double>
    /// Present for small cohorts; never suppresses the percentage.
    var lowSampleWarning: String?
    /// Strategy Version shown beside the metric.
    var strategyVersion: String { cohort.strategyVersion }

    var displayLabel: String { ForecastMetricVocabulary.nextBarForecastAccuracy }

    var summaryLine: String {
        let pct = String(format: "%.1f", hitRate * 100)
        let brier = String(format: "%.4f", meanBrierScore)
        let ci = String(format: "[%.1f%%, %.1f%%]", confidenceInterval95.lowerBound * 100, confidenceInterval95.upperBound * 100)
        var parts = [
            "\(displayLabel): \(pct)%",
            "n=\(sampleSize)",
            "95% CI \(ci)",
            "Strategy Version \(strategyVersion)",
            "mean Brier \(brier)",
        ]
        if let lowSampleWarning { parts.append(lowSampleWarning) }
        return parts.joined(separator: " · ")
    }
}

/// Display payload for Cycle Forecast Accuracy (classifier version required).
struct CycleForecastAccuracyReport: Equatable, Sendable {
    var cohort: ForecastAccuracyCohort
    var sampleSize: Int
    var hitRate: Double
    var meanBrierScore: Double
    var classifierVersion: String
    /// Wilson 95% confidence interval for the empirical hit rate.
    var confidenceInterval95: ClosedRange<Double>
    /// Present for small cohorts; never suppresses the percentage.
    var lowSampleWarning: String?

    var displayLabel: String { ForecastMetricVocabulary.cycleForecastAccuracy }

    var summaryLine: String {
        let pct = String(format: "%.1f", hitRate * 100)
        let brier = String(format: "%.4f", meanBrierScore)
        let ci = String(format: "[%.1f%%, %.1f%%]", confidenceInterval95.lowerBound * 100, confidenceInterval95.upperBound * 100)
        var parts = [
            "\(displayLabel): \(pct)%",
            "n=\(sampleSize)",
            "95% CI \(ci)",
            "classifier \(classifierVersion)",
            "Strategy Version \(cohort.strategyVersion)",
            "mean Brier \(brier)",
        ]
        if let lowSampleWarning { parts.append(lowSampleWarning) }
        return parts.joined(separator: " · ")
    }
}

/// Display payload for Preliminary Replay Win Rate (ADR-0059; not model-reported confidence).
struct PreliminaryReplayWinRateReport: Equatable, Sendable {
    var cohort: ForecastAccuracyCohort
    /// Count of decided win/loss outcomes that form the win-rate denominator.
    var sampleSize: Int
    /// Wins / (wins + losses); 0 when there are no decided outcomes yet.
    var winRate: Double
    /// Path-determinability aggregate over all terminal outcomes in the input list.
    var coverage: ReplayCoverage
    /// Wilson 95% confidence interval for the empirical win rate.
    var confidenceInterval95: ClosedRange<Double>
    /// Present for small cohorts; never suppresses the percentage.
    var lowSampleWarning: String?
    /// Strategy Version shown beside the metric.
    var strategyVersion: String { cohort.strategyVersion }

    var displayLabel: String { ForecastMetricVocabulary.preliminaryReplayWinRate }

    var summaryLine: String {
        let pct = String(format: "%.1f", winRate * 100)
        let ci = String(
            format: "[%.1f%%, %.1f%%]",
            confidenceInterval95.lowerBound * 100,
            confidenceInterval95.upperBound * 100
        )
        let coverageText: String
        if let ratio = coverage.coverageRatio {
            coverageText = String(format: "coverage %.1f%%", ratio * 100)
        } else {
            coverageText = "coverage —"
        }
        var parts = [
            "\(displayLabel): \(pct)%",
            "n=\(sampleSize)",
            "95% CI \(ci)",
            coverageText,
            "Strategy Version \(strategyVersion)",
        ]
        if let lowSampleWarning { parts.append(lowSampleWarning) }
        return parts.joined(separator: " · ")
    }
}

/// Computes accuracy aggregates with deletion filtering and cohort isolation.
enum ForecastAccuracyAggregator {
    /// Next-Bar Forecast Accuracy for one cohort, or `nil` when no eligible evaluations
    /// remain after deletion/invalid filtering.
    static func nextBarAccuracy(
        evaluations: [NextBarForecastEvaluation],
        cohort: ForecastAccuracyCohort
    ) -> NextBarForecastAccuracyReport? {
        let eligible = evaluations.filter {
            $0.cohort == cohort && $0.source.isEligibleForAccuracy
        }
        guard !eligible.isEmpty else { return nil }
        let hits = eligible.filter(\.hit).count
        let meanBrier = eligible.map(\.brierScore).reduce(0, +) / Double(eligible.count)
        let display = ForecastAccuracyDisplayPolicy.metadata(
            sampleSize: eligible.count,
            successCount: hits
        )
        return NextBarForecastAccuracyReport(
            cohort: cohort,
            sampleSize: eligible.count,
            hitRate: Double(hits) / Double(eligible.count),
            meanBrierScore: meanBrier,
            confidenceInterval95: display.confidenceInterval95,
            lowSampleWarning: display.lowSampleWarning
        )
    }

    /// Cycle Forecast Accuracy for one cohort + classifier version, or `nil` when no
    /// eligible evaluations remain after deletion/invalid filtering.
    /// Human Cycle Corrections are ignored for historical classifier-based accuracy.
    static func cycleAccuracy(
        evaluations: [CycleForecastEvaluation],
        cohort: ForecastAccuracyCohort,
        classifierVersion: String = MarketCycleClassifier.version,
        /// Present only so callers remember corrections must not rewrite accuracy.
        humanCorrections: [HumanCycleCorrection] = []
    ) -> CycleForecastAccuracyReport? {
        // humanCorrections intentionally unused for the classifier-based metric.
        _ = humanCorrections
        let eligible = evaluations.filter {
            $0.cohort == cohort
                && $0.source.isEligibleForAccuracy
                && $0.classifierVersion == classifierVersion
        }
        guard !eligible.isEmpty else { return nil }
        let hits = eligible.filter(\.hit).count
        let meanBrier = eligible.map(\.brierScore).reduce(0, +) / Double(eligible.count)
        let display = ForecastAccuracyDisplayPolicy.metadata(
            sampleSize: eligible.count,
            successCount: hits
        )
        return CycleForecastAccuracyReport(
            cohort: cohort,
            sampleSize: eligible.count,
            hitRate: Double(hits) / Double(eligible.count),
            meanBrierScore: meanBrier,
            classifierVersion: classifierVersion,
            confidenceInterval95: display.confidenceInterval95,
            lowSampleWarning: display.lowSampleWarning
        )
    }

    /// Preliminary Replay Win Rate over terminal outcomes already scoped by the ledger.
    /// Incomplete labels are ignored. Returns `nil` when no terminal outcomes remain.
    static func replayWinRate(
        outcomes: [PlanReplayOutcome],
        cohort: ForecastAccuracyCohort
    ) -> PreliminaryReplayWinRateReport? {
        let terminal = outcomes.filter { $0.label != .incomplete }
        guard !terminal.isEmpty else { return nil }

        let wins = terminal.filter { $0.label == .win }.count
        let losses = terminal.filter { $0.label == .loss }.count
        let decided = wins + losses
        let winRate = decided > 0 ? Double(wins) / Double(decided) : 0
        let coverage = ReplayCoverage.aggregate(terminal.map(\.coverageSample))

        // Wilson applies only to decided win/loss trials; avoid inventing n=1 when decided == 0.
        let display: ForecastAccuracyDisplayMetadata
        if decided > 0 {
            display = ForecastAccuracyDisplayPolicy.metadata(
                sampleSize: decided,
                successCount: wins
            )
        } else {
            let warning = ForecastAccuracyDisplayPolicy.metadata(
                sampleSize: 0,
                successCount: 0
            ).lowSampleWarning
            display = ForecastAccuracyDisplayMetadata(
                confidenceInterval95: 0...1,
                lowSampleWarning: warning
            )
        }

        return PreliminaryReplayWinRateReport(
            cohort: cohort,
            sampleSize: decided,
            winRate: winRate,
            coverage: coverage,
            confidenceInterval95: display.confidenceInterval95,
            lowSampleWarning: display.lowSampleWarning
        )
    }
}

// MARK: - Auto-evaluation when target bars close

/// Domain service: after a forecast's target closes, produce the immutable evaluation.
/// Model output cannot alter the deterministic evaluation rules.
enum ForecastEvaluationService {
    /// Next-bar: evaluate when the first closed bar after the snapshot K1 is available.
    ///
    /// - Parameters:
    ///   - prediction: stage2 `next_bar_prediction` object.
    ///   - closedBarsNewestFirst: current closed series (newest first).
    ///   - snapshotK1OpenTimeUTCMs: snapshot K1 open time; target is the oldest bar among those
    ///     strictly newer than K1 (i.e. the first bar that closed after the snapshot).
    static func evaluateNextBarIfReady(
        prediction: JSONValue,
        closedBarsNewestFirst: [KlineBar],
        snapshotK1OpenTimeUTCMs: Double,
        cohort: ForecastAccuracyCohort,
        source: ForecastEvaluationSource,
        evaluatedAtUTC: Date = Date()
    ) -> NextBarForecastEvaluation? {
        let newer = closedBarsNewestFirst
            .filter { $0.closed && $0.tsOpen > snapshotK1OpenTimeUTCMs }
            .sorted { $0.tsOpen < $1.tsOpen } // oldest newer-bar first = the next bar after snapshot
        guard let target = newer.first else { return nil }
        return NextBarForecastEvaluation.createFromPredictionJSON(
            prediction: prediction,
            targetBar: target,
            cohort: cohort,
            source: source,
            evaluatedAtUTC: evaluatedAtUTC
        )
    }

    /// Market Cycle Forecast: evaluate only when ≥ 20 closed bars after snapshot exist.
    static func evaluateCycleIfReady(
        prediction: JSONValue,
        closedBarsNewestFirst: [KlineBar],
        snapshotK1OpenTimeUTCMs: Double,
        cohort: ForecastAccuracyCohort,
        source: ForecastEvaluationSource,
        evaluatedAtUTC: Date = Date()
    ) -> CycleForecastEvaluation? {
        CycleForecastEvaluation.createFromPredictionJSON(
            prediction: prediction,
            barsNewestFirst: closedBarsNewestFirst,
            snapshotK1OpenTimeUTCMs: snapshotK1OpenTimeUTCMs,
            cohort: cohort,
            source: source,
            evaluatedAtUTC: evaluatedAtUTC
        )
    }
}
