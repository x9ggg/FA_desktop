import Foundation

/// 阶段二 JSON 归一化：仅做表示形式修复与禁用字段清理。
/// 不发明新方向、不反转模型方向、不因预测冲突静默否决方案（ADR-0007, ADR-0029）。
/// 市价单与方案资格由 ProgramSafetyGate 处理（ADR-0020）。
enum Stage2Normalizer {
    static let noOrderNullFields = [
        "entry_price", "entry_basis_bar", "entry_basis_extreme", "entry_rule",
        "take_profit_price", "take_profit_price_2", "stop_loss_price",
        "order_direction",
    ]

    /// Snapshot of model order_type before alias normalization (for market-order detection).
    static func peekOrderType(_ raw: JSONValue) -> String? {
        let stage2 = unwrap(raw)
        return stage2["decision"]["order_type"].stringValue
            ?? stage2["decision"].objectValue?["order_type"]?.stringValue
    }

    static func normalizeStage2(
        _ raw: JSONValue,
        frame: KlineFrame,
        stage1: JSONValue,
        enableNextBarPrediction: Bool
    ) -> JSONValue {
        let stage2 = unwrap(raw)
        guard var obj = stage2.objectValue else { return stage2 }

        // ── hoist terminal（嵌套在 decision 内时上提）──
        if obj["terminal"] == nil, let terminal = obj["decision"]?["terminal"], terminal.objectValue != nil {
            obj["terminal"] = terminal
            if var d = obj["decision"]?.objectValue {
                d.removeValue(forKey: "terminal")
                obj["decision"] = .object(d)
            }
        }

        var decision = obj["decision"]?.objectValue ?? [:]

        // ── order_type / order_direction 别名归一（市价单保留标签，供安全闸门转换）──
        if let ot = decision["order_type"]?.stringValue {
            decision["order_type"] = .string(normalizeOrderType(ot))
        }
        if let od = decision["order_direction"]?.stringValue {
            decision["order_direction"] = .string(normalizeOrderDirection(od))
        }

        // ── 始终清除估计胜率与仓位字段（表示形式清理，非发明方案）──
        for key in [
            "estimated_win_rate", "estimated_win_rate_reasoning",
            "quantity", "qty", "lots", "lot", "size", "position_size", "position_sizing",
            "shares", "contracts", "units", "notional", "currency_risk", "account_risk",
            "手数", "仓位", "仓位比例",
        ] {
            if decision[key] != nil { decision[key] = .null }
        }

        // ── reasoning 280 字截断 ──
        if let reasoning = decision["reasoning"]?.stringValue, reasoning.count > 280 {
            decision["reasoning"] = .string(String(reasoning.prefix(280)))
        }

        // ── bar_type 沿用阶段一 ──
        if var ba = obj["bar_analysis"]?.objectValue {
            if let s1Type = stage1["bar_analysis"]["bar_type"].stringValue {
                ba["bar_type"] = .string(s1Type)
                obj["bar_analysis"] = .object(ba)
            }
        }

        // ── terminal.outcome ∈ {wait,reject} 或 10.3=否 → 强制不下单（程序否决，不发明替代方案）──
        let terminalOutcome = obj["terminal"]?["outcome"].stringValue ?? ""
        var forceNoOrder = ["wait", "reject"].contains(terminalOutcome)
        for item in obj["decision_trace"]?.arrayValue ?? [] {
            if item["node_id"].stringValue == "10.3" && item["answer"].stringValue == "否" {
                forceNoOrder = true
            }
        }
        if forceNoOrder {
            decision["order_type"] = .string(ReferenceOrderType.noOrder.rawValue)
        }

        // ── 突破单缺 entry_basis_bar → 降级限价单（表示修复，不改方向）──
        if decision["order_type"]?.stringValue == ReferenceOrderType.breakout.rawValue {
            let basisBar = decision["entry_basis_bar"]
            if basisBar == nil || basisBar == .null {
                decision["order_type"] = .string(ReferenceOrderType.limit.rawValue)
                decision["entry_basis_extreme"] = .null
                decision["entry_rule"] = .null
            } else {
                normalizeBreakoutEntry(&decision, frame: frame)
            }
        }

        // ── 预测形状修复 + 概率归一（不参与方案闸门，ADR-0029）──
        if let pred = obj["next_bar_prediction"], pred.objectValue != nil {
            obj["next_bar_prediction"] = normalizePrediction(
                pred, probKeys: ["bullish", "bearish", "neutral"], directionKey: "direction"
            )
        } else if !enableNextBarPrediction {
            obj["next_bar_prediction"] = placeholderPrediction(
                reason: "用户已关闭下根K线预测，程序补全占位字段。", includeCycle: false
            )
        }
        if let pred = obj["next_cycle_prediction"], pred.objectValue != nil {
            obj["next_cycle_prediction"] = normalizePrediction(
                pred,
                probKeys: ["spike", "micro_channel", "tight_channel", "normal_channel",
                           "broad_channel", "trending_tr", "trading_range", "extreme_tr"],
                directionKey: "cycle"
            )
        }

        // ── Forecast Conflict: record only; never veto/approve/reverse plan（ADR-0029）──
        // Canonical domain type owns detection; plan fields stay untouched.
        if let conflict = ForecastConflictDetector.detect(
            planOrderType: decision["order_type"]?.stringValue ?? "",
            planDirection: decision["order_direction"]?.stringValue ?? "",
            cycleForecastDirection: obj["next_cycle_prediction"]?["direction"].stringValue,
            cycleUnpredictable: obj["next_cycle_prediction"]?["unpredictable"].boolValue ?? false,
            nextBarForecastDirection: obj["next_bar_prediction"]?["direction"].stringValue,
            nextBarUnpredictable: obj["next_bar_prediction"]?["unpredictable"].boolValue ?? false
        ) {
            obj["forecast_conflict"] = conflict.asJSON()
            // Explicit non-intervention: do not mutate decision / order_type / direction.
        }

        // Market Cycle Forecast horizon is fixed at 20 closed bars (ADR-0031); stamp for consumers.
        if var cyclePred = obj["next_cycle_prediction"]?.objectValue {
            cyclePred["horizon_closed_bars"] = .number(Double(MarketCycleForecastHorizon.closedBarsAfterSnapshot))
            cyclePred["probability_kind"] = .string(ForecastMetricVocabulary.modelForecastProbability)
            cyclePred["probability_calibrated"] = .bool(false)
            obj["next_cycle_prediction"] = .object(cyclePred)
        }
        if var barPred = obj["next_bar_prediction"]?.objectValue {
            barPred["probability_kind"] = .string(ForecastMetricVocabulary.modelForecastProbability)
            barPred["probability_calibrated"] = .bool(false)
            obj["next_bar_prediction"] = .object(barPred)
        }

        // ── 不下单不变量：价格字段全 null ──
        if decision["order_type"]?.stringValue == ReferenceOrderType.noOrder.rawValue {
            for key in noOrderNullFields { decision[key] = .null }
            if decision["trade_confidence"] == nil || decision["trade_confidence"] == .null {
                decision["trade_confidence"] = .number(0)
            }
        }

        obj["decision"] = .object(decision)
        return .object(obj)
    }

    // MARK: - 拆包

    static func unwrap(_ raw: JSONValue) -> JSONValue {
        guard let obj = raw.objectValue else { return raw }
        for key in ["stage2_decision", "stage2"] {
            if let inner = obj[key], inner.objectValue != nil, obj["decision"] == nil {
                return inner
            }
        }
        return raw
    }

    // MARK: - 枚举别名

    static func normalizeOrderType(_ v: String) -> String {
        let key = v.trimmingCharacters(in: .whitespaces).lowercased()
        switch key {
        case "limit", "limit_order", "限价", "限价单": return ReferenceOrderType.limit.rawValue
        case "stop", "breakout", "stop_order", "突破", "突破单": return ReferenceOrderType.breakout.rawValue
        // Keep market label so ProgramSafetyGate can convert to Immediate Opportunity Notice.
        case "market", "market_order", "市价", "市价单": return "市价单"
        case "none", "no_trade", "no_order", "wait", "不交易", "观望", "不下单":
            return ReferenceOrderType.noOrder.rawValue
        default: return v
        }
    }

    static func normalizeOrderDirection(_ v: String) -> String {
        ProgramSafetyGate.normalizeDirection(v)
    }

    // MARK: - 突破单校正

    /// extreme 与方向对齐；entry = 依据 K 极值 ± 1 跳（表示修复，不改方向）。
    private static func normalizeBreakoutEntry(_ decision: inout [String: JSONValue], frame: KlineFrame) {
        let direction = decision["order_direction"]?.stringValue ?? ""
        let wantExtreme = direction == "做多" ? "high" : (direction == "做空" ? "low" : "")
        guard !wantExtreme.isEmpty else { return }
        decision["entry_basis_extreme"] = .string(wantExtreme)

        guard let basisText = decision["entry_basis_bar"]?.stringValue,
              let seq = Stage1Normalizer.parseKSeq(basisText),
              let bar = frame.bars.first(where: { $0.seq == seq }),
              let tick = MarketFeatures.inferPriceTick(frame), tick > 0
        else { return }

        let entry: Double = wantExtreme == "high" ? bar.high + tick : bar.low - tick
        let rounded = (entry / tick).rounded() * tick
        decision["entry_price"] = .number((rounded * 1e10).rounded() / 1e10)
    }

    // MARK: - 预测归一

    static func normalizePrediction(_ pred: JSONValue, probKeys: [String], directionKey: String) -> JSONValue {
        guard var obj = pred.objectValue else { return pred }
        let unpredictable = obj["unpredictable"]?.boolValue ?? false

        if unpredictable {
            obj[directionKey] = .null
            obj["probabilities"] = .null
            if obj["features_used"] == nil {
                obj["features_used"] = .array([.string("stage1_diagnosis")])
            }
            return .object(obj)
        }

        guard var probs = obj["probabilities"]?.objectValue else {
            obj["unpredictable"] = .bool(true)
            obj[directionKey] = .null
            obj["probabilities"] = .null
            return .object(obj)
        }

        var values: [(String, Int)] = probKeys.map { ($0, probs[$0]?.intValue ?? 0) }
        let total = values.reduce(0) { $0 + $1.1 }
        if total > 0 && (total < 99 || total > 101) {
            var scaled = values.map { ($0.0, Int((Double($0.1) * 100.0 / Double(total)).rounded())) }
            let diff = 100 - scaled.reduce(0) { $0 + $1.1 }
            if diff != 0, let maxIdx = scaled.indices.max(by: { scaled[$0].1 < scaled[$1].1 }) {
                scaled[maxIdx].1 += diff
            }
            values = scaled
        }
        for (k, v) in values { probs[k] = .number(Double(v)) }
        obj["probabilities"] = .object(probs)

        var bestKey = probKeys.first ?? ""
        var bestVal = Int.min
        for (k, v) in values where v > bestVal {
            bestVal = v
            bestKey = k
        }
        obj[directionKey] = .string(bestKey)

        if obj["features_used"] == nil {
            obj["features_used"] = .array([.string("stage1_diagnosis")])
        }
        return .object(obj)
    }

    static func placeholderPrediction(reason: String, includeCycle: Bool) -> JSONValue {
        var o: [String: JSONValue] = [
            "direction": .null,
            "probabilities": .null,
            "reasoning": .string(reason),
            "unpredictable": .bool(true),
            "features_used": .array([.string("stage1_diagnosis")]),
        ]
        if includeCycle { o["cycle"] = .null }
        return .object(o)
    }
}
