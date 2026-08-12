import Foundation

// MARK: - Reference Trading Plan contract (ADR-0001, 0019, 0020, 0003, 0007, 0008)

/// Allowed entry trigger kinds for a Reference Trading Plan.
/// Market orders are prohibited; immediate-entry theses become Immediate Opportunity Notices.
enum ReferenceOrderType: String, Sendable, Equatable, CaseIterable {
    case limit = "限价单"
    case breakout = "突破单"
    case noOrder = "不下单"

    static let planTypes: Set<String> = [ReferenceOrderType.limit.rawValue, ReferenceOrderType.breakout.rawValue]
    static let allowedRaw: Set<String> = [
        ReferenceOrderType.limit.rawValue,
        ReferenceOrderType.breakout.rawValue,
        ReferenceOrderType.noOrder.rawValue,
    ]
}

/// Direction of a Reference Trading Plan (canonical Chinese values only after parse).
enum ReferenceDirection: String, Sendable, Equatable, CaseIterable {
    case long = "做多"
    case short = "做空"
}

/// Typed Reference Trading Plan produced by Program Safety Gate after JSON cleanup (expand step).
/// Market orders are not expressible here (ADR-0020); incompleteness is `nil`, not hollow fields.
struct ReferenceTradingPlan: Equatable, Sendable {
    /// Limit or breakout only — `noOrder` and market are never stored.
    var orderType: ReferenceOrderType
    var direction: ReferenceDirection
    var entry: Double
    var stop: Double
    var takeProfit1: Double
    var takeProfit2: Double?
    /// Capture delay inherited from the Eligible Analysis Snapshot (ADR-0057 / ADR-0058).
    /// nil when unknown — never invent 0. Not a plan-generation gate; enables delay-stratified calibration.
    var captureDelaySeconds: TimeInterval? = nil

    /// Parse a decision object into a typed plan. Never fills defaults (ADR-0007).
    /// - Returns `plan == nil` with a diagnostic `rejectReason` when incomplete or illegal.
    static func parse(from decision: [String: JSONValue]) -> (plan: ReferenceTradingPlan?, rejectReason: String?) {
        let rawType = decision["order_type"]?.stringValue?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard let orderType = ReferenceOrderType(rawValue: rawType),
              ReferenceOrderType.planTypes.contains(orderType.rawValue) else {
            if ProgramSafetyGate.isMarketOrder(rawType) {
                return (nil, "市价单不可表达为 ReferenceTradingPlan（ADR-0020）；应已转为 Immediate Opportunity Notice。")
            }
            return (nil, "order_type=\(rawType.isEmpty ? "<missing>" : rawType) 不是可类型化的限价单/突破单。")
        }

        let rawDirection = decision["order_direction"]?.stringValue?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let rawDirection, !rawDirection.isEmpty else {
            return (nil, "缺少 order_direction，解析拒绝且不发明方向。")
        }
        // Meaning-preserving alias fold only; unknown values are not defaulted (ADR-0007).
        let normalized = ProgramSafetyGate.normalizeDirection(rawDirection)
        guard let direction = ReferenceDirection(rawValue: normalized) else {
            return (nil, "非法 order_direction=\(rawDirection)，解析拒绝且不退化为默认方向。")
        }

        guard let entry = decision["entry_price"]?.doubleValue else {
            return (nil, "缺少有效 entry_price，解析拒绝且不补造价格。")
        }
        guard let stop = decision["stop_loss_price"]?.doubleValue else {
            return (nil, "缺少有效 stop_loss_price，解析拒绝且不补造价格。")
        }
        guard let takeProfit1 = decision["take_profit_price"]?.doubleValue else {
            return (nil, "缺少有效 take_profit_price（TP1），解析拒绝且不推导默认止盈。")
        }
        // TP2 optional; only accept a real number when present (null/absent → nil).
        let takeProfit2 = decision["take_profit_price_2"]?.doubleValue

        return (
            ReferenceTradingPlan(
                orderType: orderType,
                direction: direction,
                entry: entry,
                stop: stop,
                takeProfit1: takeProfit1,
                takeProfit2: takeProfit2
            ),
            nil
        )
    }
}

/// Why a run produced no current Reference Trading Plan (ADR-0007 / glossary No-Plan Outcome).
enum NoPlanSource: String, Sendable, Equatable {
    case modelResult = "model_result"
    case programGate = "program_gate"
    case dataQuality = "data_quality"
    case analysisConflict = "analysis_conflict"
    case terminalFailure = "terminal_failure"
    case immediateOpportunity = "immediate_opportunity"

    var displayLabel: String {
        switch self {
        case .modelResult: return "模型结果"
        case .programGate: return "程序闸门"
        case .dataQuality: return "数据质量"
        case .analysisConflict: return "结论冲突"
        case .terminalFailure: return "终止失败"
        case .immediateOpportunity: return "即时机会提示"
        }
    }
}

/// Non-replayable notice: snapshot suggested urgency; trader must recheck live price (ADR-0020).
struct ImmediateOpportunityNotice: Equatable, Sendable {
    var direction: String?
    var originalOrderType: String
    var reason: String
    var suggestedLevelsNote: String

    var copyableExplanation: String {
        var lines = [
            "Immediate Opportunity Notice（非 Reference Trading Plan，不可回放）",
            "原始模型意图：\(originalOrderType)" + (direction.map { " · \($0)" } ?? ""),
            reason,
            "请交易者重新检查当前价格后再自行决定；本提示不是可执行入场指令。",
        ]
        if !suggestedLevelsNote.isEmpty {
            lines.append(suggestedLevelsNote)
        }
        return lines.joined(separator: "\n")
    }

    func asJSON() -> JSONValue {
        .object([
            "kind": .string("immediate_opportunity_notice"),
            "original_order_type": .string(originalOrderType),
            "direction": direction.map { .string($0) } ?? .null,
            "reason": .string(reason),
            "suggested_levels_note": .string(suggestedLevelsNote),
            "replayable": .bool(false),
            "is_reference_trading_plan": .bool(false),
        ])
    }
}

/// Substantive disagreement between model output and program assessment (ADR-0007).
struct AnalysisConflict: Equatable, Sendable {
    var modelSummary: String
    var programSummary: String
    var reason: String
    var modelOrderType: String?
    var modelDirection: String?
    var programAction: String

    var copyableExplanation: String {
        [
            "Analysis Conflict（结论冲突）— 不生成当前 Reference Trading Plan",
            "模型侧：\(modelSummary)",
            "程序侧：\(programSummary)",
            "原因：\(reason)",
            "程序动作：\(programAction)",
        ].joined(separator: "\n")
    }

    func asJSON() -> JSONValue {
        .object([
            "kind": .string("analysis_conflict"),
            "model_summary": .string(modelSummary),
            "program_summary": .string(programSummary),
            "reason": .string(reason),
            "model_order_type": modelOrderType.map { .string($0) } ?? .null,
            "model_direction": modelDirection.map { .string($0) } ?? .null,
            "program_action": .string(programAction),
            "produces_reference_trading_plan": .bool(false),
        ])
    }
}

/// Lifecycle of a Reference Trading Plan relative to its analysis snapshot (ADR-0002).
enum PlanLifecycleStatus: String, Sendable, Equatable {
    case current = "current"
    case expired = "expired"

    var displayLabel: String {
        switch self {
        case .current: return "当前参考交易方案"
        case .expired: return "已过期方案"
        }
    }
}

/// Plan Adoption is acceptance of an idea, never execution (ADR-0001, 0037).
enum PlanAdoptionKind: String, Sendable, Equatable {
    case acceptedUnchanged = "accepted_unchanged"
    case modifiedAsTraderPlan = "modified_as_trader_plan"
    case rejected = "rejected"
}

/// Immutable user-authored or user-modified plan linked to a source Analysis Run (ADR-0036/0037).
struct TraderPlan: Equatable, Sendable, Identifiable {
    var id: String
    var sourceRunID: AnalysisRunID
    var createdAtUTC: Date
    var adoption: PlanAdoptionKind
    var orderType: String
    var direction: String
    var entry: Double?
    var stop: Double?
    var tp1: Double?
    var tp2: Double?
    /// Explicit differences vs the source Reference Trading Plan (empty when accepted unchanged).
    var differences: [String]
    var note: String

    init(
        id: String = UUID().uuidString,
        sourceRunID: AnalysisRunID,
        createdAtUTC: Date = Date(),
        adoption: PlanAdoptionKind,
        orderType: String,
        direction: String,
        entry: Double? = nil,
        stop: Double? = nil,
        tp1: Double? = nil,
        tp2: Double? = nil,
        differences: [String] = [],
        note: String = ""
    ) {
        self.id = id
        self.sourceRunID = sourceRunID
        self.createdAtUTC = createdAtUTC
        self.adoption = adoption
        self.orderType = orderType
        self.direction = direction
        self.entry = entry
        self.stop = stop
        self.tp1 = tp1
        self.tp2 = tp2
        self.differences = differences
        self.note = note
    }

    func asJSON() -> JSONValue {
        .object([
            "trader_plan_id": .string(id),
            "source_run_id": .string(sourceRunID.value),
            "created_at_utc": .string(AnalysisTraceEncoding.iso8601UTC(createdAtUTC)),
            "adoption": .string(adoption.rawValue),
            "order_type": .string(orderType),
            "direction": .string(direction),
            "entry_price": entry.map { .number($0) } ?? .null,
            "stop_loss_price": stop.map { .number($0) } ?? .null,
            "take_profit_price": tp1.map { .number($0) } ?? .null,
            "take_profit_price_2": tp2.map { .number($0) } ?? .null,
            "differences": .array(differences.map { .string($0) }),
            "note": .string(note),
            // Explicit product boundary: adoption ≠ execution.
            "implies_execution": .bool(false),
            "records_actual_trade": .bool(false),
        ])
    }
}

// MARK: - Prohibited field names (Position Sizing / account risk)

enum ReferencePlanProhibitedFields {
    /// Keys that must never appear on a Reference Trading Plan decision object.
    static let positionSizingKeys: Set<String> = [
        "quantity", "qty", "lots", "lot", "size", "position_size", "position_sizing",
        "shares", "contracts", "units", "notional", "currency_risk", "account_risk",
        "account_size", "risk_amount", "risk_currency", "position_pct", "allocation",
        "手数", "仓位", "仓位比例", "资金规模", "合约数",
        "estimated_win_rate", "estimated_win_rate_reasoning",
        "win_rate", "calibrated_win_rate",
    ]
}

// MARK: - Program Safety Gate (ADR-0007, 0020, 0026, 0027, 0008, 0029)

/// Result of meaning-preserving normalization + safety veto (never invents/reverses a plan).
struct ProgramSafetyResult: Sendable {
    var stage2: JSONValue
    var noPlanSource: NoPlanSource?
    var immediateNotice: ImmediateOpportunityNotice?
    var analysisConflict: AnalysisConflict?
    var overrides: [(kind: String, detail: String)]
    /// Typed plan when a limit/breakout Reference Trading Plan survived safeguards.
    /// Sole truth source for "has a plan"; JSON stage2 remains for traces (ADR-0011).
    var referencePlan: ReferenceTradingPlan?
    /// Derived from `referencePlan` — not an independent flag (eliminates dual source of truth).
    var hasReferencePlan: Bool { referencePlan != nil }
}

enum ProgramSafetyGate {
    /// Maximum automatic Contract Retries per stage (ADR-0026).
    static let maxContractRetries = 2

    /// Cap configured retry count to the product contract maximum.
    static func cappedRetryMax(_ configured: Int) -> Int {
        max(0, min(configured, maxContractRetries))
    }

    /// Whether a validation failure category may trigger a Contract Retry.
    /// Only output-contract defects (malformed JSON, missing fields, invalid enums).
    static func isContractRetryCategory(_ category: String) -> Bool {
        switch category {
        case "a", "b", "c", "d": return true
        default: return false // e = quota, and any future safety/conflict categories
        }
    }

    /// Apply program safeguards after Stage2Normalizer representation fixes.
    /// - May clear prohibited fields, convert market orders to Immediate Opportunity Notice,
    ///   or veto unsafe geometry.
    /// - Must not invent a new direction, reverse model direction, or synthesize a replacement plan.
    static func apply(
        stage2 raw: JSONValue,
        modelOrderTypeBeforeNormalize: String? = nil
    ) -> ProgramSafetyResult {
        var overrides: [(String, String)] = []
        guard var obj = raw.objectValue else {
            return ProgramSafetyResult(
                stage2: raw, noPlanSource: .terminalFailure, immediateNotice: nil,
                analysisConflict: nil, overrides: [], referencePlan: nil
            )
        }
        var decision = obj["decision"]?.objectValue ?? [:]

        // 1) Strip Position Sizing / estimated win rate / currency risk fields.
        var cleared: [String] = []
        for key in Array(decision.keys) {
            let lower = key.lowercased()
            if ReferencePlanProhibitedFields.positionSizingKeys.contains(key)
                || ReferencePlanProhibitedFields.positionSizingKeys.contains(lower)
                || lower.contains("position_size") || lower.contains("lot")
                || lower.contains("quantity") || lower.contains("win_rate") {
                decision.removeValue(forKey: key)
                cleared.append(key)
            }
        }
        // Always clear estimated win-rate even if model omitted them from required set.
        if decision["estimated_win_rate"] != nil {
            decision.removeValue(forKey: "estimated_win_rate")
            cleared.append("estimated_win_rate")
        }
        if decision["estimated_win_rate_reasoning"] != nil {
            decision.removeValue(forKey: "estimated_win_rate_reasoning")
            cleared.append("estimated_win_rate_reasoning")
        }
        if !cleared.isEmpty {
            overrides.append((
                "clear_prohibited_fields",
                "Cleared prohibited plan fields: \(cleared.joined(separator: ", "))."
            ))
        }

        let rawType = decision["order_type"]?.stringValue ?? ReferenceOrderType.noOrder.rawValue
        let direction = decision["order_direction"]?.stringValue
        let entry = decision["entry_price"]?.doubleValue
        let stop = decision["stop_loss_price"]?.doubleValue
        let tp1 = decision["take_profit_price"]?.doubleValue
        let tp2 = decision["take_profit_price_2"]?.doubleValue

        // 2) Market order → Immediate Opportunity Notice (not a Reference Trading Plan).
        if isMarketOrder(rawType) || isMarketOrder(modelOrderTypeBeforeNormalize ?? "") {
            let notice = ImmediateOpportunityNotice(
                direction: direction,
                originalOrderType: "市价单",
                reason: "分析基于已收盘快照且模型延迟非零，Reference Trading Plan 禁止市价单。"
                    + "快照提示可能需要立即处理时，仅产生不可回放的 Immediate Opportunity Notice。",
                suggestedLevelsNote: levelsNote(entry: entry, stop: stop, tp1: tp1, tp2: tp2)
            )
            forceNoPlan(&decision, terminal: &obj, label: "程序闸门：市价单改为即时机会提示，不生成可回放方案。")
            obj["decision"] = .object(decision)
            obj["immediate_opportunity_notice"] = notice.asJSON()
            obj["no_plan_source"] = .string(NoPlanSource.immediateOpportunity.rawValue)
            obj["analysis_conflict"] = .null
            overrides.append((
                "market_order_to_immediate_notice",
                "Converted market-order thesis to Immediate Opportunity Notice; no Reference Trading Plan."
            ))
            return ProgramSafetyResult(
                stage2: .object(obj),
                noPlanSource: .immediateOpportunity,
                immediateNotice: notice,
                analysisConflict: nil,
                overrides: overrides,
                referencePlan: nil
            )
        }

        // 3) Unknown order type that is not an allowed plan type → clear to no-plan (veto, no invent).
        if !ReferenceOrderType.allowedRaw.contains(rawType) {
            forceNoPlan(&decision, terminal: &obj, label: "程序闸门：不支持的 order_type=\(rawType)，否决方案。")
            obj["decision"] = .object(decision)
            obj["no_plan_source"] = .string(NoPlanSource.programGate.rawValue)
            overrides.append(("unsupported_order_type_veto", "order_type=\(rawType) vetoed without inventing a replacement plan."))
            return ProgramSafetyResult(
                stage2: .object(obj),
                noPlanSource: .programGate,
                immediateNotice: nil,
                analysisConflict: nil,
                overrides: overrides,
                referencePlan: nil
            )
        }

        // 4) Limit / breakout geometry safety: veto only, never reverse direction.
        if ReferenceOrderType.planTypes.contains(rawType) {
            if let conflict = geometryConflict(
                orderType: rawType, direction: direction, entry: entry, stop: stop, tp1: tp1, tp2: tp2
            ) {
                // Substantive: model proposed a plan the program cannot accept without inventing levels.
                let ac = AnalysisConflict(
                    modelSummary: "模型提出 \(rawType) \(direction ?? "") entry=\(fmt(entry)) stop=\(fmt(stop)) TP1=\(fmt(tp1))",
                    programSummary: "程序安全闸门判定价格几何不成立，拒绝在不发明新方案的前提下通过。",
                    reason: conflict,
                    modelOrderType: rawType,
                    modelDirection: direction,
                    programAction: "no-plan（保留双方证据，不反转方向、不合成替代方案）"
                )
                forceNoPlan(&decision, terminal: &obj, label: "Analysis Conflict：\(conflict)")
                obj["decision"] = .object(decision)
                obj["analysis_conflict"] = ac.asJSON()
                obj["no_plan_source"] = .string(NoPlanSource.analysisConflict.rawValue)
                overrides.append(("analysis_conflict_geometry", conflict))
                return ProgramSafetyResult(
                    stage2: .object(obj),
                    noPlanSource: .analysisConflict,
                    immediateNotice: nil,
                    analysisConflict: ac,
                    overrides: overrides,
                    referencePlan: nil
                )
            }
        }

        // 5) Explicit no-order from model.
        if rawType == ReferenceOrderType.noOrder.rawValue {
            obj["decision"] = .object(decision)
            if obj["no_plan_source"] == nil {
                // Preserve program_gate if already set by short-circuit path.
                if obj["gate_shortcircuited"]?.boolValue == true {
                    obj["no_plan_source"] = .string(NoPlanSource.programGate.rawValue)
                } else {
                    obj["no_plan_source"] = .string(NoPlanSource.modelResult.rawValue)
                }
            }
            obj["immediate_opportunity_notice"] = obj["immediate_opportunity_notice"] ?? .null
            return ProgramSafetyResult(
                stage2: .object(obj),
                noPlanSource: NoPlanSource(rawValue: obj["no_plan_source"]?.stringValue ?? "") ?? .modelResult,
                immediateNotice: nil,
                analysisConflict: nil,
                overrides: overrides,
                referencePlan: nil
            )
        }

        // 6) Valid limit/breakout geometry survived; type the plan (Position Sizing already stripped).
        // Typed parse never invents defaults; failure → no-plan with diagnostic override (ADR-0007).
        obj["decision"] = .object(decision)
        obj["analysis_conflict"] = .null
        if obj["immediate_opportunity_notice"] == nil {
            obj["immediate_opportunity_notice"] = .null
        }
        let parsed = ReferenceTradingPlan.parse(from: decision)
        if let plan = parsed.plan {
            obj["no_plan_source"] = .null
            return ProgramSafetyResult(
                stage2: .object(obj),
                noPlanSource: nil,
                immediateNotice: nil,
                analysisConflict: nil,
                overrides: overrides,
                referencePlan: plan
            )
        }
        let reason = parsed.rejectReason ?? "ReferenceTradingPlan 解析失败。"
        forceNoPlan(&decision, terminal: &obj, label: "程序闸门：类型化方案解析拒绝 — \(reason)")
        obj["decision"] = .object(decision)
        obj["no_plan_source"] = .string(NoPlanSource.programGate.rawValue)
        overrides.append(("reference_plan_parse_rejected", reason))
        return ProgramSafetyResult(
            stage2: .object(obj),
            noPlanSource: .programGate,
            immediateNotice: nil,
            analysisConflict: nil,
            overrides: overrides,
            referencePlan: nil
        )
    }

    /// Detect whether program rules would reverse model plan direction (forbidden authorship).
    /// When model plan direction conflicts with a hard program veto that would require reverse,
    /// emit Analysis Conflict instead of inventing the opposite plan.
    static func conflictIfWouldReverse(
        modelDirection: String?,
        programPreferredDirection: String?,
        modelOrderType: String
    ) -> AnalysisConflict? {
        guard ReferenceOrderType.planTypes.contains(modelOrderType) else { return nil }
        guard let model = modelDirection, let program = programPreferredDirection else { return nil }
        let m = normalizeDirection(model)
        let p = normalizeDirection(program)
        guard m == "做多" || m == "做空", p == "做多" || p == "做空", m != p else { return nil }
        return AnalysisConflict(
            modelSummary: "模型 Reference Trading Plan 方向为 \(m)（\(modelOrderType)）",
            programSummary: "程序评估倾向 \(p)，但不得反转模型方向或合成反向方案",
            reason: "实质性方向冲突：程序否决而不发明反向计划",
            modelOrderType: modelOrderType,
            modelDirection: m,
            programAction: "no-plan + Analysis Conflict"
        )
    }

    // MARK: - Helpers

    static func isMarketOrder(_ raw: String) -> Bool {
        let key = raw.trimmingCharacters(in: .whitespaces).lowercased()
        return ["market", "market_order", "市价", "市价单", "mkt"].contains(key)
    }

    static func normalizeDirection(_ v: String) -> String {
        let key = v.trimmingCharacters(in: .whitespaces).lowercased()
        switch key {
        case "long", "bullish", "buy", "做多": return "做多"
        case "short", "bearish", "sell", "做空": return "做空"
        default: return v
        }
    }

    private static func forceNoPlan(
        _ decision: inout [String: JSONValue],
        terminal: inout [String: JSONValue],
        label: String
    ) {
        decision["order_type"] = .string(ReferenceOrderType.noOrder.rawValue)
        for key in [
            "entry_price", "entry_basis_bar", "entry_basis_extreme", "entry_rule",
            "take_profit_price", "take_profit_price_2", "stop_loss_price", "order_direction",
        ] {
            decision[key] = .null
        }
        decision.removeValue(forKey: "estimated_win_rate")
        decision.removeValue(forKey: "estimated_win_rate_reasoning")
        if decision["trade_confidence"] == nil || decision["trade_confidence"] == .null {
            decision["trade_confidence"] = .number(0)
        }
        let reasoning = decision["reasoning"]?.stringValue ?? ""
        decision["reasoning"] = .string(String(("【程序安全闸门】" + label + " " + reasoning).prefix(280)))
        terminal["terminal"] = .object([
            "node_id": .string("program_safety_gate"),
            "outcome": .string("wait"),
            "label": .string(label),
        ])
    }

    private static func geometryConflict(
        orderType: String,
        direction: String?,
        entry: Double?,
        stop: Double?,
        tp1: Double?,
        tp2: Double?
    ) -> String? {
        guard let entry, let stop, let tp1 else {
            return "\(orderType) 缺少有效 entry/stop/TP1，程序否决而不补造价格。"
        }
        let dir = direction.map(normalizeDirection) ?? ""
        if dir != "做多" && dir != "做空" {
            return "\(orderType) 缺少合法 order_direction，程序否决而不发明方向。"
        }
        if dir == "做多" {
            if !(stop < entry && entry < tp1) {
                return "做多几何要求 stop < entry < TP1，当前不满足。"
            }
            if let tp2, !(tp1 < tp2) {
                return "做多可选 TP2 须大于 TP1。"
            }
        } else {
            if !(tp1 < entry && entry < stop) {
                return "做空几何要求 TP1 < entry < stop，当前不满足。"
            }
            if let tp2, !(tp2 < tp1) {
                return "做空可选 TP2 须小于 TP1。"
            }
        }
        return nil
    }

    private static func levelsNote(entry: Double?, stop: Double?, tp1: Double?, tp2: Double?) -> String {
        var parts: [String] = []
        if let entry { parts.append("参考入场 \(formatPrice(entry))") }
        if let stop { parts.append("参考止损 \(formatPrice(stop))") }
        if let tp1 { parts.append("参考 TP1 \(formatPrice(tp1))") }
        if let tp2 { parts.append("参考 TP2 \(formatPrice(tp2))") }
        if parts.isEmpty { return "" }
        return "模型曾给出价位（仅作重新核对参考，非可回放方案）：" + parts.joined(separator: " · ")
    }

    private static func fmt(_ v: Double?) -> String {
        guard let v else { return "null" }
        return formatPrice(v)
    }
}

// MARK: - Plan adoption helpers

enum PlanAdoption {
    /// Accept the current Reference Trading Plan as-is (idea acceptance, not execution).
    static func acceptUnchanged(
        runID: AnalysisRunID,
        orderType: String,
        direction: String,
        entry: Double?,
        stop: Double?,
        tp1: Double?,
        tp2: Double?,
        note: String = "交易者采纳参考方案想法（不表示已下单）"
    ) -> TraderPlan {
        TraderPlan(
            sourceRunID: runID,
            adoption: .acceptedUnchanged,
            orderType: orderType,
            direction: direction,
            entry: entry,
            stop: stop,
            tp1: tp1,
            tp2: tp2,
            differences: [],
            note: note
        )
    }

    /// Create an immutable Trader Plan with explicit field differences; never mutates the reference.
    static func modifyAsTraderPlan(
        runID: AnalysisRunID,
        reference: (orderType: String, direction: String, entry: Double?, stop: Double?, tp1: Double?, tp2: Double?),
        modified: (orderType: String, direction: String, entry: Double?, stop: Double?, tp1: Double?, tp2: Double?),
        note: String = "交易者修改后另存为 Trader Plan"
    ) -> TraderPlan {
        var diffs: [String] = []
        if modified.orderType != reference.orderType {
            diffs.append("order_type: \(reference.orderType) → \(modified.orderType)")
        }
        if modified.direction != reference.direction {
            diffs.append("direction: \(reference.direction) → \(modified.direction)")
        }
        if !samePrice(modified.entry, reference.entry) {
            diffs.append("entry: \(fmtOpt(reference.entry)) → \(fmtOpt(modified.entry))")
        }
        if !samePrice(modified.stop, reference.stop) {
            diffs.append("stop: \(fmtOpt(reference.stop)) → \(fmtOpt(modified.stop))")
        }
        if !samePrice(modified.tp1, reference.tp1) {
            diffs.append("tp1: \(fmtOpt(reference.tp1)) → \(fmtOpt(modified.tp1))")
        }
        if !samePrice(modified.tp2, reference.tp2) {
            diffs.append("tp2: \(fmtOpt(reference.tp2)) → \(fmtOpt(modified.tp2))")
        }
        return TraderPlan(
            sourceRunID: runID,
            adoption: .modifiedAsTraderPlan,
            orderType: modified.orderType,
            direction: modified.direction,
            entry: modified.entry,
            stop: modified.stop,
            tp1: modified.tp1,
            tp2: modified.tp2,
            differences: diffs,
            note: note
        )
    }

    static func reject(runID: AnalysisRunID, note: String = "交易者拒绝参考方案") -> TraderPlan {
        TraderPlan(
            sourceRunID: runID,
            adoption: .rejected,
            orderType: ReferenceOrderType.noOrder.rawValue,
            direction: "",
            differences: ["adoption: rejected"],
            note: note
        )
    }

    private static func samePrice(_ a: Double?, _ b: Double?) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        case let (x?, y?): return abs(x - y) < 1e-12
        default: return false
        }
    }

    private static func fmtOpt(_ v: Double?) -> String {
        v.map { formatPrice($0) } ?? "null"
    }
}
