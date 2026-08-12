import SwiftUI

/// 分析结果 → 展示模型的解析层。
/// 所有解析均基于 JSONValue，字段名遵循 Stage1/Stage2 JSON 契约。

// MARK: - 语义色（决策/预测面板专用）

enum SemanticColor {
    static let green = Color(hex: 0x3FB950)
    static let red = Color(hex: 0xF85149)
    static let yellow = Color(hex: 0xE6B800)
    static let gray = Color(hex: 0x8B949E)
    static let blue = Color(hex: 0x58A6FF)
    static let purple = Color(hex: 0xA371F7)

    static func score(_ s: Int) -> Color {
        if s >= 70 { return green }
        if s >= 50 { return yellow }
        return red
    }
}

// MARK: - 周期/趋势中文格式化

enum CycleFormat {
    static let cycleOrder = [
        "spike", "micro_channel", "tight_channel", "normal_channel",
        "broad_channel", "trending_tr", "trading_range", "extreme_tr",
    ]

    static let cycleZH: [String: String] = [
        "spike": "尖峰 (Spike)",
        "micro_channel": "微型通道",
        "tight_channel": "窄通道",
        "normal_channel": "正常通道",
        "broad_channel": "宽通道",
        "trending_tr": "趋势型交易区间",
        "trading_range": "交易区间",
        "extreme_tr": "极端交易区间",
        "unknown": "未知",
    ]

    private static let directionPrefixZH = [
        "bullish": "上涨", "bearish": "下跌", "neutral": "震荡",
    ]

    private static let rangeCycles: Set<String> = ["trading_range", "extreme_tr", "trending_tr"]

    static func cyclePosition(_ raw: String?) -> String {
        let key = (raw ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        if key.isEmpty { return "—" }
        return cycleZH[key] ?? raw!
    }

    static func cycleWithDirection(_ cyclePosition: String?, _ direction: String?) -> String {
        let base = Self.cyclePosition(cyclePosition)
        let cp = (cyclePosition ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        if cp.isEmpty || cp == "unknown" { return base }
        let d = (direction ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        if let prefix = directionPrefixZH[d] { return prefix + base }
        return base
    }

    static func trendLabel(direction: String?, cyclePosition: String?) -> String {
        let cp = (cyclePosition ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        let d = (direction ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        if rangeCycles.contains(cp) {
            if d == "bullish" { return "震荡偏多" }
            if d == "bearish" { return "震荡偏空" }
            return "震荡"
        }
        if d == "bullish" { return "上涨" }
        if d == "bearish" { return "下跌" }
        if d == "neutral" { return "震荡" }
        if ["spike", "micro_channel", "tight_channel"].contains(cp) { return "趋势运行中" }
        return "—"
    }

    static func trendColor(_ label: String) -> Color {
        if ["上涨", "震荡偏多"].contains(label) { return SemanticColor.green }
        if ["下跌", "震荡偏空"].contains(label) { return SemanticColor.red }
        if ["震荡", "趋势运行中"].contains(label) { return SemanticColor.yellow }
        return SemanticColor.gray
    }

    static func marketPhaseZH(_ raw: String) -> String {
        switch raw.trimmingCharacters(in: .whitespaces).lowercased() {
        case "stable": return "稳定"
        case "transitioning": return "过渡"
        case "": return "—"
        default: return raw
        }
    }
}

// MARK: - 数值工具

func parseScore100(_ v: JSONValue) -> Int? {
    guard let d = v.doubleValue else { return nil }
    return max(0, min(100, Int(d)))
}

/// 价格显示唯一入口。**绝不用 %g** —— 六位数会被写成 1.0483e+05。
/// grouped=false 供 y 轴刻度与十字光标用（轴宽只有 58pt，塞不下千分位）。
/// 不用 NumberFormatter：Canvas 每帧要调十几次，且它非线程安全。
func formatPrice(_ v: Double?, grouped: Bool = true) -> String {
    guard let v, v.isFinite else { return "—" }
    let a = abs(v)
    let digits: Int
    switch a {
    case 1000...: digits = 2
    case 100..<1000: digits = 3
    case 1..<100: digits = 4
    default: digits = 5
    }
    var s = String(format: "%.\(digits)f", v) // String(format:) 走 POSIX，小数点恒为 "."
    if s.contains(".") {
        while s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s.removeLast() }
    }
    if grouped, a >= 10000 { s = insertThousands(s) }
    return s
}

/// 只给整数部分插千分位（手写，避开 NumberFormatter 的线程与本地化问题）
private func insertThousands(_ s: String) -> String {
    let neg = s.hasPrefix("-")
    var body = neg ? String(s.dropFirst()) : s
    var frac = ""
    if let dot = body.firstIndex(of: ".") {
        frac = String(body[dot...])
        body = String(body[body.startIndex..<dot])
    }
    var out = ""
    for (i, ch) in body.reversed().enumerated() {
        if i > 0 && i % 3 == 0 { out.append(",") }
        out.append(ch)
    }
    return (neg ? "-" : "") + String(out.reversed()) + frac
}

// MARK: - 支撑/阻力

struct StructureLevelUI: Equatable, Identifiable {
    var kind: String // support | resistance
    var low: Double
    var high: Double
    var label: String
    var id: String { "\(kind)-\(low)-\(high)" }
    var price: Double { (low + high) / 2 }
    var isZone: Bool { abs(high - low) > 1e-9 }

    /// 展示用（带千分位）
    var formatted: String {
        isZone ? "\(formatPrice(low))-\(formatPrice(high))" : formatPrice(price)
    }

    /// ⚠️ 仅供 rawLevelStrings 往返解析用：输出必须能被 parsePrices 的
    /// `\d+(\.\d+)?` 正则原样读回，**不能带千分位**（104,832 会被拆成两个价位）。
    static func fmt(_ v: Double) -> String {
        var t = String(format: "%.6f", v)
        while t.hasSuffix("0") { t.removeLast() }
        if t.hasSuffix(".") { t.removeLast() }
        return (t.isEmpty || t == "-0") ? "0" : t
    }
}

enum SupportResistance {
    /// 从单条文本解析价位（支持 "4270-4280"、"4250" 等；范围分隔符统一处理）
    static func parsePrices(_ text: String, kind: String) -> [StructureLevelUI] {
        var levels: [StructureLevelUI] = []
        var consumed: [Range<String.Index>] = []
        let ns = text as NSString
        let rangePattern = #"(\d+(?:\.\d+)?)\s*[-~－—到至]\s*(\d+(?:\.\d+)?)"#
        let singlePattern = #"\d+(?:\.\d+)?"#
        if let re = try? NSRegularExpression(pattern: rangePattern) {
            for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                guard let lo = Double(ns.substring(with: m.range(at: 1))),
                      let hi = Double(ns.substring(with: m.range(at: 2))) else { continue }
                levels.append(StructureLevelUI(kind: kind, low: min(lo, hi), high: max(lo, hi), label: ""))
                if let r = Range(m.range, in: text) { consumed.append(r) }
            }
        }
        if let re = try? NSRegularExpression(pattern: singlePattern) {
            for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                guard let r = Range(m.range, in: text) else { continue }
                if consumed.contains(where: { $0.overlaps(r) }) { continue }
                // 排除 K12 / 35% 之类的非价格
                if r.lowerBound > text.startIndex {
                    let before = text[text.index(before: r.lowerBound)]
                    if before == "K" || before == "k" { continue }
                }
                if r.upperBound < text.endIndex, text[r.upperBound] == "%" { continue }
                guard let v = Double(text[r]) else { continue }
                levels.append(StructureLevelUI(kind: kind, low: v, high: v, label: ""))
            }
        }
        return levels
    }

    private static func rawLevelStrings(_ stage1: JSONValue, key: String) -> [String] {
        guard let arr = stage1[key].arrayValue else { return [] }
        return arr.compactMap { item in
            if let s = item.stringValue { return s }
            if let d = item.doubleValue { return StructureLevelUI.fmt(d) }
            return nil
        }
    }

    /// SummaryStrip 用：最近一档支撑/阻力（数组约定 near→far，取 index 0）
    static func nearestLabels(_ stage1: JSONValue) -> (support: String, resistance: String) {
        func first(_ key: String, kind: String) -> String {
            let raws = rawLevelStrings(stage1, key: key)
            guard let raw = raws.first else { return "—" }
            let parsed = parsePrices(raw, kind: kind)
            return parsed.first?.formatted ?? raw
        }
        return (first("support_levels", kind: "support"),
                first("resistance_levels", kind: "resistance"))
    }

    /// 图表用：结构上最远的一档支撑（最低）+ 阻力（最高）
    static func chartLevels(_ stage1: JSONValue) -> [StructureLevelUI] {
        var out: [StructureLevelUI] = []
        let sups = rawLevelStrings(stage1, key: "support_levels")
            .flatMap { parsePrices($0, kind: "support") }
        if let far = sups.min(by: { $0.price < $1.price }) {
            out.append(StructureLevelUI(kind: "support", low: far.low, high: far.high, label: "支撑"))
        }
        let ress = rawLevelStrings(stage1, key: "resistance_levels")
            .flatMap { parsePrices($0, kind: "resistance") }
        if let far = ress.max(by: { $0.price < $1.price }) {
            out.append(StructureLevelUI(kind: "resistance", low: far.low, high: far.high, label: "阻力"))
        }
        return out
    }
}

// MARK: - 盈亏比 / 交易者方程

struct RiskReward {
    var risk: Double
    var reward: Double
    var ratio: Double
    var ratioText: String { String(format: "%.2f : 1", ratio) }
}

enum TradeMetrics {
    static func isLong(_ direction: String) -> Bool? {
        let t = direction.trimmingCharacters(in: .whitespaces).lowercased()
        if t.isEmpty { return nil }
        if t.contains("多") || ["long", "buy", "bull"].contains(t) { return true }
        if t.contains("空") || ["short", "sell", "bear"].contains(t) { return false }
        return nil
    }

    static func riskReward(entry: Double?, tp: Double?, sl: Double?, direction: String) -> RiskReward? {
        guard let e = entry, let tp, let sl else { return nil }
        let risk: Double
        let reward: Double
        let long = isLong(direction)
        if long == true {
            risk = e - sl; reward = tp - e
        } else if long == false {
            risk = sl - e; reward = e - tp
        } else if tp > e && sl < e {
            risk = e - sl; reward = tp - e
        } else if tp < e && sl > e {
            risk = sl - e; reward = e - tp
        } else {
            return nil
        }
        guard risk > 0, reward > 0 else { return nil }
        return RiskReward(risk: risk, reward: reward, ratio: reward / risk)
    }

    /// 交易者方程：胜率×回报 > (1-胜率)×风险
    static func passesEquation(winPct: Int, risk: Double, reward: Double) -> Bool {
        let p = Double(winPct) / 100
        return p * reward > (1 - p) * risk
    }
}

// MARK: - 预测展示（next_bar_prediction / next_cycle_prediction）

struct PredictionProbe: Equatable {
    var visible = false
    var unpredictable = false
    var headline = "—" // 概率行 / "不可预测"
    var colorKey = "" // bullish/bearish/neutral/""(gray)
    var reasoning = ""

    var color: Color {
        switch colorKey {
        case "bullish": return SemanticColor.green
        case "bearish": return SemanticColor.red
        case "neutral": return SemanticColor.yellow
        default: return SemanticColor.gray
        }
    }
}

struct CyclePrediction: Equatable {
    var visible = false
    var unpredictable = false
    var directionKey = ""
    var directionZH = "—"
    var top3: [(String, Int)] = [] // (中文标签, 概率%)
    var restLine = "" // 其余 5 档
    var reasoning = ""
    /// SummaryStrip 用：概率最高档中文
    var bestZH = "—"

    var color: Color {
        switch directionKey {
        case "bullish": return SemanticColor.green
        case "bearish": return SemanticColor.red
        default: return SemanticColor.yellow
        }
    }

    static func == (l: CyclePrediction, r: CyclePrediction) -> Bool {
        l.visible == r.visible && l.unpredictable == r.unpredictable
            && l.directionKey == r.directionKey && l.reasoning == r.reasoning
            && l.top3.map(\.0) == r.top3.map(\.0) && l.top3.map(\.1) == r.top3.map(\.1)
            && l.restLine == r.restLine
    }
}

// MARK: - 决策树路径

struct TraceRow: Identifiable, Equatable {
    var id: Int
    var step: String
    var phase: String // 闸门 | 策略
    var nodeID: String
    var question: String
    var answer: String
    var barBasis: String
    var reason: String
}

struct TerminalInfo: Equatable {
    var nodeID: String
    var outcome: String // trade | wait | reject | proceed
    var label: String

    var outcomeZH: String {
        switch outcome {
        case "trade": return "交易"
        case "wait": return "等待"
        case "reject": return "放弃"
        case "proceed": return "继续评估"
        default: return outcome
        }
    }
    var color: Color {
        switch outcome {
        case "trade": return SemanticColor.green
        case "reject": return SemanticColor.red
        default: return SemanticColor.yellow
        }
    }
}

// MARK: - 综合展示模型

/// 一次成功分析的全部展示数据（由 AnalysisOutcome 解析而来）。
struct AnalysisDisplay: Equatable {
    static let noOrder = ReferenceOrderType.noOrder.rawValue
    static let orderTypes: Set<String> = ReferenceOrderType.planTypes

    // 诊断
    var trendLabel = "—"
    var cycleText = "—"
    var phaseText = "—"
    var phaseTransitioning = false
    var diagnosisConfidence: Int?
    var diagnosisConfidenceReasoning = ""

    // 决策（Reference Trading Plan；市价单不会出现）
    var orderType = AnalysisDisplay.noOrder
    var rawOrderType = AnalysisDisplay.noOrder
    /// Name retained for chart opacity hooks; confidence is never a hard gate (ADR-0008).
    var forcedNoOrder = false
    var direction = "—"
    var entry: Double?
    var tp1: Double?
    var tp2: Double?
    var sl: Double?
    /// Model Confidence: uncalibrated, descriptive only — not win rate, not a plan gate.
    var tradeConfidence: Int?
    var tradeConfidenceReasoning = ""
    var reasoning = ""
    var riskRewardText = "—"
    var riskRewardOK = false
    var equationNote = ""

    // No-plan / safety surfaces
    var noPlanSource: NoPlanSource?
    var immediateNotice: ImmediateOpportunityNotice?
    var analysisConflict: AnalysisConflict?
    var planLifecycle: PlanLifecycleStatus = .current
    var hasReferenceTradingPlan = false
    var modelConfidenceDisclaimer =
        "\(ForecastMetricVocabulary.modelConfidence)（\(ForecastMetricVocabulary.modelConfidenceZH)）：\(ForecastMetricVocabulary.modelConfidenceQualifier)"
    /// Distinct from Model Confidence and Accuracy (ADR-0028).
    var modelForecastProbabilityDisclaimer =
        "\(ForecastMetricVocabulary.modelForecastProbability)（\(ForecastMetricVocabulary.modelForecastProbabilityZH)）：\(ForecastMetricVocabulary.modelForecastProbabilityQualifier)"

    // 预测
    var nextBar = PredictionProbe()
    var nextCycle = CyclePrediction()
    var forecastConflictNote = ""
    /// Canonical Forecast Conflict when prediction disagrees with the plan (display only).
    var forecastConflict: ForecastConflict?

    // 决策树
    var traceRows: [TraceRow] = []
    var terminal: TerminalInfo?
    var gateResult = ""
    var gateShortcircuited = false

    // 图表叠加 / 摘要
    var levels: [StructureLevelUI] = []
    var summaryTrend = "—"
    var summaryCycle = "—"
    var summaryNextCycle = "—"
    var summarySupport = "—"
    var summaryResistance = "—"

    var isLongDirection: Bool { TradeMetrics.isLong(direction) ?? true }
    var hasOrder: Bool { AnalysisDisplay.orderTypes.contains(orderType) && hasReferenceTradingPlan && planLifecycle == .current }

    init() {}

    init(outcome: AnalysisOutcome, confidenceThreshold: Int = 0) {
        // confidenceThreshold retained for API compatibility; never used as a hard plan gate (ADR-0008).
        _ = confidenceThreshold
        let stage1 = outcome.stage1 ?? .null
        let stage2 = outcome.stage2 ?? .null
        var decision = stage2["decision"]
        if decision.isNull { decision = .object([:]) }
        gateShortcircuited = outcome.gateShortcircuited
        noPlanSource = outcome.noPlanSource
            ?? NoPlanSource(rawValue: stage2["no_plan_source"].stringValue ?? "")
        immediateNotice = outcome.immediateOpportunityNotice
        analysisConflict = outcome.analysisConflict
        hasReferenceTradingPlan = outcome.hasReferenceTradingPlan
        if let noticeJSON = stage2["immediate_opportunity_notice"].objectValue,
           immediateNotice == nil,
           noticeJSON["kind"]?.stringValue == "immediate_opportunity_notice" {
            immediateNotice = ImmediateOpportunityNotice(
                direction: noticeJSON["direction"]?.stringValue,
                originalOrderType: noticeJSON["original_order_type"]?.stringValue ?? "市价单",
                reason: noticeJSON["reason"]?.stringValue ?? "",
                suggestedLevelsNote: noticeJSON["suggested_levels_note"]?.stringValue ?? ""
            )
            noPlanSource = noPlanSource ?? .immediateOpportunity
        }
        if let acJSON = stage2["analysis_conflict"].objectValue,
           analysisConflict == nil,
           acJSON["kind"]?.stringValue == "analysis_conflict" {
            analysisConflict = AnalysisConflict(
                modelSummary: acJSON["model_summary"]?.stringValue ?? "",
                programSummary: acJSON["program_summary"]?.stringValue ?? "",
                reason: acJSON["reason"]?.stringValue ?? "",
                modelOrderType: acJSON["model_order_type"]?.stringValue,
                modelDirection: acJSON["model_direction"]?.stringValue,
                programAction: acJSON["program_action"]?.stringValue ?? ""
            )
            noPlanSource = noPlanSource ?? .analysisConflict
        }

        // ── 诊断（stage2 diagnosis_summary，回落 stage1 顶层）────────────────
        let diag = stage2["decision"]["diagnosis_summary"].isNull
            ? stage2["diagnosis_summary"] : stage2["decision"]["diagnosis_summary"]
        func diagField(_ key: String) -> String {
            if let s = diag[key].stringValue, !s.isEmpty { return s }
            return stage1[key].stringValue ?? ""
        }
        let direction1 = diagField("direction")
        let cyclePos = diagField("cycle_position")
        trendLabel = CycleFormat.trendLabel(direction: direction1, cyclePosition: cyclePos)
        var cycle = CycleFormat.cycleWithDirection(cyclePos, direction1)
        if let alt = diag["alternative_cycle_position"].stringValue ?? stage1["alternative_cycle_position"].stringValue,
           !alt.isEmpty {
            cycle += "（备选 \(CycleFormat.cyclePosition(alt))）"
        }
        cycleText = cycle
        let marketPhase = diagField("market_phase")
        phaseTransitioning = marketPhase.lowercased() == "transitioning"
        var phaseZH = CycleFormat.marketPhaseZH(marketPhase)
        if phaseTransitioning, let risk = diag["transition_risk"].stringValue ?? stage1["transition_risk"].stringValue,
           !risk.isEmpty {
            phaseZH += " · 风险 \(risk)"
        }
        phaseText = phaseZH

        diagnosisConfidence = parseScore100(decision["diagnosis_confidence"])
        diagnosisConfidenceReasoning = decision["diagnosis_confidence_reasoning"].stringValue ?? ""

        // ── 决策 ─────────────────────────────────────────────────────────────
        rawOrderType = decision["order_type"].stringValue ?? AnalysisDisplay.noOrder
        orderType = rawOrderType
        // Market orders must never surface as a plan after ProgramSafetyGate.
        if ProgramSafetyGate.isMarketOrder(orderType) {
            orderType = AnalysisDisplay.noOrder
        }
        // Prefer orchestrator safety result; fall back to order_type when field not set.
        if outcome.hasReferenceTradingPlan {
            hasReferenceTradingPlan = ReferenceOrderType.planTypes.contains(orderType)
        } else if ReferenceOrderType.planTypes.contains(orderType)
                    && outcome.noPlanSource == nil
                    && outcome.analysisConflict == nil
                    && outcome.immediateOpportunityNotice == nil {
            hasReferenceTradingPlan = true
        } else {
            hasReferenceTradingPlan = false
            if ReferenceOrderType.planTypes.contains(orderType) == false {
                orderType = AnalysisDisplay.noOrder
            }
        }
        direction = decision["order_direction"].stringValue ?? "—"
        entry = decision["entry_price"].doubleValue
        tp1 = decision["take_profit_price"].doubleValue
        tp2 = decision["take_profit_price_2"].doubleValue
        sl = decision["stop_loss_price"].doubleValue
        tradeConfidence = parseScore100(decision["trade_confidence"])
        tradeConfidenceReasoning = decision["trade_confidence_reasoning"].stringValue ?? ""
        reasoning = decision["reasoning"].stringValue ?? decision["brief_reasoning"].stringValue ?? ""
        // estimated_win_rate intentionally omitted (ADR-0003).

        if let rr = TradeMetrics.riskReward(entry: entry, tp: tp1, sl: sl, direction: direction) {
            riskRewardText = String(
                format: "盈亏比  %@（风险 %.4g / 回报 %.4g）",
                rr.ratioText, rr.risk, rr.reward
            )
            riskRewardOK = rr.ratio >= 1
            equationNote = ""
        } else if hasOrder {
            riskRewardText = "盈亏比  —（三价无效）"
            riskRewardOK = false
        }

        // ── 预测（顶层字段，兼容并入 decision 的记录）──────────────────────
        nextBar = Self.parseNextBar(stage2["next_bar_prediction"].isNull
            ? decision["next_bar_prediction"] : stage2["next_bar_prediction"])
        nextCycle = Self.parseNextCycle(stage2["next_cycle_prediction"].isNull
            ? decision["next_cycle_prediction"] : stage2["next_cycle_prediction"])
        if let parsed = ForecastConflict.fromJSON(stage2["forecast_conflict"]) {
            forecastConflict = parsed
            forecastConflictNote = parsed.note
        } else if let fc = stage2["forecast_conflict"].objectValue {
            forecastConflictNote = fc["note"]?.stringValue
                ?? ForecastConflict.defaultNote
        }

        // ── 决策树 ────────────────────────────────────────────────────────────
        gateResult = stage1["gate_result"].stringValue ?? ""
        var rows: [TraceRow] = []
        var idx = 0
        func addTrace(_ items: [JSONValue]?, phase: String) {
            for item in items ?? [] {
                guard let obj = item.objectValue else { continue }
                idx += 1
                let nodeID = obj["node_id"]?.stringValue ?? "?"
                var answer = obj["answer"]?.stringValue ?? ""
                if let branch = obj["branch"]?.stringValue, !branch.isEmpty {
                    let zh = Self.branchZH[branch] ?? branch
                    if zh != answer { answer = answer.isEmpty ? zh : "\(answer)（\(zh)）" }
                }
                rows.append(TraceRow(
                    id: idx,
                    step: "\(idx)",
                    phase: phase,
                    nodeID: nodeID,
                    question: obj["question"]?.stringValue ?? nodeID,
                    answer: answer,
                    barBasis: Self.barRange(obj),
                    reason: obj["reason"]?.stringValue ?? ""
                ))
            }
        }
        addTrace(stage1["gate_trace"].arrayValue, phase: "闸门")
        addTrace(stage2["decision_trace"].arrayValue, phase: "策略")
        traceRows = rows
        if let t = stage2["terminal"].objectValue {
            terminal = TerminalInfo(
                nodeID: t["node_id"]?.stringValue ?? "",
                outcome: t["outcome"]?.stringValue ?? "",
                label: t["label"]?.stringValue ?? ""
            )
        }

        // ── 图表叠加 + SummaryStrip ──────────────────────────────────────────
        levels = SupportResistance.chartLevels(stage1)
        summaryTrend = trendLabel
        summaryCycle = CycleFormat.cycleWithDirection(cyclePos, direction1)
        summaryNextCycle = nextCycle.bestZH
        let near = SupportResistance.nearestLabels(stage1)
        summarySupport = near.support
        summaryResistance = near.resistance
    }

    mutating func markExpired() {
        planLifecycle = .expired
    }

    static let branchZH: [String: String] = [
        "bullish": "多头", "bearish": "空头", "neutral": "中性",
        "yes": "是", "no": "否", "lower": "下边界", "upper": "上边界", "middle": "中间",
    ]

    static func barRange(_ obj: [String: JSONValue]) -> String {
        if let raw = obj["bar_range"]?.stringValue, !raw.trimmingCharacters(in: .whitespaces).isEmpty {
            return raw
        }
        if let f = obj["bar_from"]?.intValue, let t = obj["bar_to"]?.intValue {
            return f == t ? "K\(f)" : "K\(max(f, t))-K\(min(f, t))"
        }
        return ""
    }

    private static func parseNextBar(_ pred: JSONValue) -> PredictionProbe {
        guard pred.objectValue != nil else { return PredictionProbe() }
        var out = PredictionProbe()
        out.visible = true
        out.reasoning = (pred["reasoning"].stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if pred["unpredictable"].boolValue == true {
            out.unpredictable = true
            out.headline = "不可预测"
            return out
        }
        let probs = pred["probabilities"]
        if probs.objectValue != nil {
            func pct(_ k: String) -> String {
                probs[k].doubleValue.map { String(Int($0)) } ?? "?"
            }
            let parts =
                "阳线的概率为\(pct("bullish"))%  ·  阴线的概率为\(pct("bearish"))%  ·  中性的概率为\(pct("neutral"))%"
            // Keep percentage Model Forecast Probability, labeled uncalibrated (ADR-0028).
            out.headline = parts
            var best: (String, Double)?
            for k in ["bullish", "bearish", "neutral"] {
                if let v = probs[k].doubleValue, v > (best?.1 ?? -1) { best = (k, v) }
            }
            out.colorKey = best?.0 ?? ""
        }
        return out
    }

    private static func parseNextCycle(_ pred: JSONValue) -> CyclePrediction {
        guard pred.objectValue != nil else { return CyclePrediction() }
        var out = CyclePrediction()
        out.visible = true
        out.reasoning = (pred["reasoning"].stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if pred["unpredictable"].boolValue == true {
            out.unpredictable = true
            out.bestZH = "不可预测"
            return out
        }
        let dirRaw = pred["direction"].stringValue ?? ""
        out.directionKey = dirRaw.trimmingCharacters(in: .whitespaces).lowercased()
        switch out.directionKey {
        case "bullish": out.directionZH = "看涨"
        case "bearish": out.directionZH = "看跌"
        case "neutral": out.directionZH = "中性"
        default: out.directionZH = dirRaw.isEmpty ? "—" : dirRaw
        }
        let probs = pred["probabilities"]
        var sorted: [(String, Int)] = []
        if probs.objectValue != nil {
            for key in CycleFormat.cycleOrder {
                sorted.append((key, probs[key].intValue ?? 0))
            }
            sorted.sort { $0.1 > $1.1 }
        }
        if let bestKey = sorted.first?.0 {
            out.bestZH = CycleFormat.cycleWithDirection(bestKey, dirRaw)
        } else if let cycleKey = pred["cycle"].stringValue {
            out.bestZH = CycleFormat.cycleWithDirection(cycleKey, dirRaw)
        }
        out.top3 = sorted.prefix(3).map { (CycleFormat.cycleWithDirection($0.0, dirRaw), $0.1) }
        out.restLine = sorted.dropFirst(3)
            .map { "\(CycleFormat.cyclePosition($0.0)) \($0.1)%" }
            .joined(separator: "  |  ")
        return out
    }
}
