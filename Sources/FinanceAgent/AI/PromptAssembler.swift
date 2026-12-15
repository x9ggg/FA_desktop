import Foundation
import os

/// 聊天消息（OpenAI 兼容）。
struct ChatMessage: Sendable, Equatable {
    var role: String    // system | user | assistant
    var content: String

    var asJSON: JSONValue {
        .object(["role": .string(role), "content": .string(content)])
    }
}

/// 是否支持 KV 前缀链（能力矩阵唯一来源：仅 DeepSeek 为 true）。
func supportsKvPrefixChain(_ provider: ProviderSettings) -> Bool {
    ProviderProfile.detect(provider).supportsKvPrefixChain
}

/// Stage1/Stage2 消息组装（全量模式）。
final class PromptAssembler: Sendable {
    private let lib = PromptLibrary.shared
    private let cachedSystemPrompt = OSAllocatedUnfairLock<String?>(initialState: nil)

    // MARK: - 共享 system（Stage1/2 逐字节相同，前缀缓存关键）

    func sharedSystemPrompt() -> String {
        cachedSystemPrompt.withLock { cached in
            if let cached { return cached }
            let parts = [
                lib.internalText("_LANGUAGE_ZH_RULE"),
                lib.internalText("_FINANCE_TERMINOLOGY_ZH"),
                lib.internalText("_NO_TOOLS_RULE"),
                lib.internalText("_THINKING_CONTENT_OUTPUT_RULE"),
                lib.strategyText("提示词大纲_人设与思维方式.txt"),
                lib.strategyText("二元决策.txt"),
            ]
            let built = parts.filter { !$0.isEmpty }.joined(separator: "\n\n---\n\n")
            cached = built
            return built
        }
    }

    // MARK: - Stage 1

    func buildStage1(frame: KlineFrame, settings: AppSettings) -> [ChatMessage] {
        [
            ChatMessage(role: "system", content: sharedSystemPrompt()),
            ChatMessage(role: "user", content: buildStage1UserPrompt(frame: frame, settings: settings)),
        ]
    }

    private func stage1PatternSupplement(_ settings: AppSettings) -> String {
        guard settings.prompt.stage1InjectPatternBriefs else { return "" }
        return lib.internalText("STAGE1_DETECTED_PATTERNS_GUIDE")
            + "\n\n---\n\n"
            + lib.internalText("STAGE1_PATTERN_BRIEFS_BLOCK")
    }

    private func buildStage1UserPrompt(frame: KlineFrame, settings: AppSettings) -> String {
        let patternBlock = stage1PatternSupplement(settings)
        let prefillHint = DecisionNodes.renderProgramPrefillHint(frame)
        var stage1Parts = StrategyRouter.stage1TaskPromptTxtFiles.map { lib.strategyText($0) }
        if !patternBlock.isEmpty { stage1Parts.append(patternBlock) }
        stage1Parts.append(lib.internalText("_STAGE1_OUTPUT_REMINDER"))
        let stage1Context = stage1Parts.filter { !$0.isEmpty }.joined(separator: "\n\n---\n\n")

        let klineTable = KlineTableRenderer.renderKlineTable(frame)
        let featureTable = KlineFeatures.renderKlineFeatureTable(frame, limit: MarketFeatures.defaultLookback)
        let simpleFeaturesBlock = MarketFeatures.renderSimpleMarketFeatures(
            MarketFeatures.computeSimpleMarketFeatures(frame)
        )
        let nBars = frame.bars.count
        let bgWindow: String
        if nBars > 40 {
            bgWindow = "**长程背景 K\(nBars)–K41**（较老部分）：\n"
        } else {
            bgWindow = "**长程背景**（当前仅 \(nBars) 根，不足 41 根，与近期窗口重叠；以程序预填 §2.2 为准）：\n"
        }

        var out = ""
        out += "## 阶段一任务\n\n"
        out += "你现在只执行阶段一：市场诊断与闸门判断。不要评估具体下单、止损、止盈或仓位。\n\n"
        out += "\(stage1Context)\n\n"
        out += "---\n\n"
        out += "## 当前分析目标\n\n"
        out += "品种:\(frame.symbol) 周期:\(frame.timeframe) K线数量:\(nBars)\n"
        out += "（K线序号：1=最新已收盘，最大 K\(nBars)；每个决策节点的 bar_range 由你自行选择子区间，勿超出 K\(nBars)-K1）\n\n"
        out += "## ⚠️ 分析窗口分层规则（与程序 §2.2/§2.3/§2.4 预填一致，必须遵守）\n\n"
        out += "你收到全部 \(nBars) 根 K 线数据；下列分层与 `市场诊断框架.txt`、程序三窗口摘要**同一标准**：\n\n"
        out += bgWindow
        out += "- swing 高低点、磁力位参考 → 写入 `htf_context`；§2.2 背景方向\n"
        out += "- **禁止**用背景方向否决近期 `direction`；冲突时近期为主、背景作风险参考\n\n"
        out += "**近期结构 K\(min(40, nBars))–K1：**\n"
        out += "- `cycle_position`、`direction`、通道/区间/波段主结构\n"
        out += "- 程序 §2.3 方向投票与多数闸门 bar_range 优先此窗口\n\n"
        out += "**即时惯性 K\(min(8, nBars))–K1：**\n"
        out += "- §2.4 Always In、§2.5 惯性强度、近端 spike_stage / 尖峰识别\n\n"
        out += "**即时信号 K\(min(10, nBars))–K1：**\n"
        out += "- 信号棒/入场棒/二次入场/突破失败（阶段二 §9 裁定窗口）\n\n"
        out += "**逐棒摘要 K5–K1：**\n"
        out += "- `bar_by_bar_summary` **必须**恰好 5 条（窗口≥5 根时），每条 1 句 reason\n\n"
        out += "## K线数据(序号1=最新已收盘K线,序号越大越早;不含当前未收盘K线;"
        out += "阳阴列由程序按收盘价与开盘价计算:收盘>开盘=阳线,收盘<开盘=阴线,相等=平)\n\n"
        out += "\(klineTable)\n\n"
        out += "## K线几何特征(程序预计算；「类型」列为单字段 bar_type，判定优先级：inside/outside > doji/trend/flat/other；"
        out += "不替代周期判断；基于当前 N 根已收盘 K 线，指标非全历史延续)\n\n"
        out += "\(featureTable)\n\n"
        if !simpleFeaturesBlock.isEmpty { out += "\(simpleFeaturesBlock)\n\n" }
        if !prefillHint.isEmpty { out += "\(prefillHint)\n\n" }
        out += "请根据以上数据，严格输出阶段一 JSON 诊断结果。\n\n"
        out += lib.internalText("_STAGE1_TAIL_REMINDER")
        return out
    }

    // MARK: - Stage 2

    /// DeepSeek → 前缀链：[stage1 全部消息, assistant(S1 JSON), user(S2 任务无K线表)]；
    /// 其他 provider → 独立：[system, user(S2 任务 + 完整两张表)]。
    func buildStage2(
        stage1Messages: [ChatMessage],
        stage1JSON: JSONValue,
        frame: KlineFrame,
        strategyFiles: [String],
        settings: AppSettings
    ) -> [ChatMessage] {
        let usePrefixChain = supportsKvPrefixChain(settings.provider) && !stage1Messages.isEmpty
        let userContent = buildStage2UserPrompt(
            frame: frame,
            stage1JSON: stage1JSON,
            strategyFiles: strategyFiles,
            settings: settings,
            omitKlineBlock: usePrefixChain
        )
        if usePrefixChain {
            var chain = stage1Messages
            chain.append(ChatMessage(role: "assistant", content: stage1JSON.serialized(pretty: true)))
            chain.append(ChatMessage(role: "user", content: userContent))
            return chain
        }
        return [
            ChatMessage(role: "system", content: sharedSystemPrompt()),
            ChatMessage(role: "user", content: userContent),
        ]
    }

    private func buildStage2UserPrompt(
        frame: KlineFrame,
        stage1JSON: JSONValue,
        strategyFiles: [String],
        settings: AppSettings,
        omitKlineBlock: Bool
    ) -> String {
        let stanceBlock = buildDecisionStanceGuidance(settings.general.decisionStance)
        let conflictBlock = renderTrendConflictGuidance(stage1JSON)
        let transitionBlock = renderTransitionGuidance(stage1JSON)
        let plannedLimitBlock = renderPlannedLimitHint(stage1JSON, frame: frame)
        let enableNextBar = settings.general.enableNextBarPrediction

        var stage2Parts: [String] = [stanceBlock, conflictBlock, transitionBlock, plannedLimitBlock]
        let txtFiles = StrategyRouter.stage2UserTaskTxtFiles(
            strategyFiles: strategyFiles,
            direction: stage1JSON["direction"].stringValue ?? "",
            loadFullStrategyLibrary: settings.prompt.stage2LoadFullStrategyLibrary
        )
        stage2Parts.append(contentsOf: txtFiles.map { lib.strategyText($0) })
        stage2Parts.append(lib.internalText("_STAGE2_OUTPUT_CONTRACT"))
        stage2Parts.append(lib.internalText(enableNextBar ? "_NEXT_BAR_PREDICTION_INSTRUCTION" : "_NEXT_BAR_DISABLED_NOTE"))
        stage2Parts.append(nextCyclePredictionInstruction(enableNextBar: enableNextBar))
        let stage2Context = stage2Parts.filter { !$0.isEmpty }.joined(separator: "\n\n---\n\n")

        let nBars = frame.bars.count
        let breakoutTickHint = MarketFeatures.formatBreakoutTickHint(frame)
        let compactS1 = compactStage1ForStage2(stage1JSON).serialized(pretty: true)
        let simpleFeaturesBlock = MarketFeatures.renderSimpleMarketFeatures(
            MarketFeatures.computeSimpleMarketFeatures(frame)
        )

        var klineBlock = ""
        if omitKlineBlock {
            klineBlock += "## K线数据\n\n"
            klineBlock += "完整 K 线表与几何特征已包含在上方阶段一用户消息中"
            klineBlock += "（序号按当前分析窗口编号，K1=最新已收盘）。"
            klineBlock += "阶段二须结合该表与下方阶段一诊断 JSON 做交易者方程与定价。\n\n"
            if !simpleFeaturesBlock.isEmpty {
                klineBlock += lib.internalText("_MARKET_FEATURES_AUTHORITY_NOTE") + simpleFeaturesBlock + "\n\n"
            }
            if !breakoutTickHint.isEmpty { klineBlock += "\(breakoutTickHint)\n\n" }
        } else {
            let klineTable = KlineTableRenderer.renderKlineTable(frame)
            let featureTable = KlineFeatures.renderKlineFeatureTable(frame, limit: MarketFeatures.defaultLookback)
            klineBlock += "## K线数据(共\(nBars)根，含阳阴列；各节点 bar_range 由你据实填写)\n\n"
            klineBlock += "\(klineTable)\n\n"
            klineBlock += "## K线几何特征(程序预计算，仅作逐棒客观辅助；不得替代交易者方程；"
            klineBlock += "基于当前 N 根已收盘 K 线，指标非全历史延续)\n\n"
            klineBlock += "\(featureTable)\n\n"
            if !simpleFeaturesBlock.isEmpty { klineBlock += "\(simpleFeaturesBlock)\n\n" }
            if !breakoutTickHint.isEmpty { klineBlock += "\(breakoutTickHint)\n\n" }
        }

        let klineIntro = omitKlineBlock
            ? "完整 K 线表见上方阶段一用户消息。\n\n"
            : "本消息下方附有完整 K 线表与几何特征。\n\n"

        var out = ""
        out += lib.internalText("_STAGE2_API_TASK_RULE") + "\n\n"
        out += "## 阶段二任务\n\n"
        out += "你现在独立执行阶段二：交易决策、风险收益和下单方式评估（基于阶段一诊断结果）。\n"
        out += "以下 JSON 是程序校验通过后的阶段一诊断结果，请以此为权威依据；"
        out += klineIntro
        out += "\(stage2Context)\n\n"
        out += "---\n\n"
        out += "## 阶段一诊断结果\n\n```json\n"
        out += compactS1
        out += "\n```\n\n"
        out += klineBlock
        out += "请根据以上诊断和K线数据,按《二元决策.txt》§3–§11、§14 输出 JSON 决策结果"
        out += "(含 decision_trace 与 terminal)。\n"
        out += "注意:如果判断不下单,entry_price、take_profit_price、take_profit_price_2、stop_loss_price、order_direction 必须全部为 null。\n\n"
        out += lib.internalText("_STAGE2_TAIL_REMINDER")
        return out
    }

    // MARK: - 决策倾向指导（四档文本从资源加载）

    func buildDecisionStanceGuidance(_ stance: DecisionStance) -> String {
        let common = lib.internalText("_STANCE_COMMON_RULES")
        let profile = lib.internalText("_STANCE_\(stance.rawValue)")
        return "## 交易倾向（当前：\(stance.label) / \(stance.rawValue)）\n\n"
            + "\(common)\n"
            + "\(profile)\n"
            + "请在 decision.reasoning 与 trade_confidence_reasoning 中体现本档位如何影响最终裁定。"
    }

    // MARK: - next_cycle 指令（enable_next_bar=false 时改写首句）

    private func nextCyclePredictionInstruction(enableNextBar: Bool) -> String {
        let text = lib.internalText("_NEXT_CYCLE_PREDICTION_INSTRUCTION")
        if enableNextBar { return text }
        return text.replacingOccurrences(
            of: "完成 next_bar_prediction 后，必须在阶段二 JSON 顶层追加键 `next_cycle_prediction`，",
            with: "必须在阶段二 JSON 顶层追加键 `next_cycle_prediction`，"
        )
    }

    // MARK: - 阶段一 20 键压缩子集

    func compactStage1ForStage2(_ stage1: JSONValue) -> JSONValue {
        let keys = [
            "cycle_position", "alternative_cycle_position", "direction",
            "diagnosis_confidence", "spike_stage", "market_phase", "transition_risk",
            "detected_patterns", "key_signals", "htf_context", "trend_context",
            "entry_setup", "support_levels", "resistance_levels",
            "strategy_files_needed", "risk_warning", "bar_analysis",
            "bar_by_bar_summary", "gate_trace", "gate_result",
        ]
        guard let obj = stage1.objectValue else { return stage1 }
        var out: [String: JSONValue] = [:]
        for k in keys where obj[k] != nil { out[k] = obj[k] }
        return .object(out)
    }

    // MARK: - 阶段二辅助指导块

    /// 长程背景与近期方向冲突指导（stage1.trend_context.conflict 时输出）。
    private func renderTrendConflictGuidance(_ stage1: JSONValue) -> String {
        let tc = stage1["trend_context"]
        guard tc.objectValue != nil, tc["conflict"].boolValue == true else { return "" }
        let bg = tc["background_direction"].stringValue ?? "neutral"
        let td = tc["trading_direction"].stringValue ?? "neutral"
        var lines = [
            "## 新旧趋势冲突指导（Brooks 并列原则）",
            "",
            "长程背景方向：**\(bg)**；交易主方向（近期）：**\(td)**。",
            "- \(tc["with_trend_rule"].stringValue ?? "")",
            "- **禁止**产出逆近期主方向的三价；顺近期即顺势。",
            "- 禁止追高潮/SCS；climax_risk 预警或触发后禁追原方向。",
            "- 在 risk_assessment / watch_points 写明长程背景磁力位。",
        ]
        if let spike = tc["recent_spike"].stringValue, !spike.isEmpty {
            lines.append("- 程序检测到近端 **\(spike)** 尖峰：优先按尖峰/回撤逻辑，不追突破。")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// market_phase=transitioning 时的风险指导。
    private func renderTransitionGuidance(_ stage1: JSONValue) -> String {
        guard stage1["market_phase"].stringValue == "transitioning" else { return "" }
        let risk = stage1["transition_risk"].stringValue ?? "medium"
        let size: String
        let selectivity: String
        switch risk {
        case "high":
            size = "trade_confidence 倾向 30–45，只接受二次入场/突破回踩/边界强信号"
            selectivity = "只接受最清晰的二次入场、突破回踩或边界信号"
        case "medium":
            size = "trade_confidence 倾向 45–60，放弃弱信号与中部位置"
            selectivity = "选择性入场，放弃弱信号和中间位置"
        default:
            size = "trade_confidence 略降（约 55–65）"
            selectivity = "保持正常流程，但在 reason 中说明状态转换风险"
        }
        return "## 状态转换期风险指导\n\n"
            + "阶段一判断 market_phase=transitioning，transition_risk=\(risk)。\n"
            + "- 信号把握：\(size)（**禁止**在 JSON 写仓位比例/手数）。\n"
            + "- 入场选择：\(selectivity)。\n"
            + "- 不因为状态转换而跳过 §9、§10、§14；只是提高信号质量门槛并降低交易频率。"
    }

    /// 通道/区间结构下的计划型限价提示。
    private func renderPlannedLimitHint(_ stage1: JSONValue, frame: KlineFrame) -> String {
        let cycle = (stage1["cycle_position"].stringValue ?? "")
            .trimmingCharacters(in: .whitespaces).lowercased()
        guard ["broad_channel", "trading_range", "normal_channel", "trending_tr"].contains(cycle),
              let firstBar = frame.bars.first
        else { return "" }

        let close = firstBar.close
        var atr: Double?
        if let a = frame.indicators.atr14.first, !a.isNaN { atr = a }
        let proximity: Double
        if let atr, atr > 0 {
            proximity = max(atr * 0.35, abs(close) * 0.0008)
        } else {
            proximity = abs(close) * 0.002
        }

        func parseLevelMidpoint(_ v: JSONValue) -> Double? {
            guard let text = v.stringValue?.trimmingCharacters(in: .whitespaces), !text.isEmpty else {
                return v.doubleValue
            }
            if text.contains("-") {
                let parts = text.split(separator: "-", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                if parts.count == 2, let lo = Double(parts[0]), let hi = Double(parts[1]) {
                    return (lo + hi) / 2
                }
                return nil
            }
            return Double(text)
        }

        var nearSupport: Double?
        var nearResist: Double?
        var supportLabel = ""
        var resistLabel = ""
        for lv in stage1["support_levels"].arrayValue ?? [] {
            if let mid = parseLevelMidpoint(lv), mid <= close, abs(close - mid) <= proximity {
                if nearSupport == nil || mid > nearSupport! {
                    nearSupport = mid
                    supportLabel = lv.stringValue ?? "\(mid)"
                }
            }
        }
        for lv in stage1["resistance_levels"].arrayValue ?? [] {
            if let mid = parseLevelMidpoint(lv), mid >= close, abs(close - mid) <= proximity {
                if nearResist == nil || mid < nearResist! {
                    nearResist = mid
                    resistLabel = lv.stringValue ?? "\(mid)"
                }
            }
        }

        let direction = (stage1["direction"].stringValue ?? "neutral")
            .trimmingCharacters(in: .whitespaces).lowercased()
        var lines = [
            "## §9.0 / §9.0P 计划型限价提示（程序根据阶段一结构生成）",
            "",
            "**优先级：市场周期 + 方向背景 > 独立信号棒。**",
            "- cycle_position=**\(cycle)** → 默认优先考虑 **限价单**（§11），"
                + "尤其在通道/区间 **边界** 或 **顺势回撤/反弹结构位**（非中部）。",
            "- 若无强信号棒：§9.0=否，**必须** 继续写 **§9.0P** 并尝试背景限价三价。",
            "- §9.0P=是：signal_bar.bar=null、quality=invalid；entry_bar pending；"
                + "三价写入 decision，不要只在 watch_points 写触发条件。",
            "- 定价：先定结构 TP1/TP2，再定结构 stop；RR>1.0 时程序自动向外扩 stop（保持 TP 不变）。",
        ]
        if let s = nearSupport {
            lines.append("- 价格靠近下方支撑 **\(supportLabel)**（约 \(String(format: "%.4f", s))）→ 可评估 **做多限价单**（回撤至支撑买入）。")
        }
        if let r = nearResist {
            lines.append("- 价格靠近上方阻力 **\(resistLabel)**（约 \(String(format: "%.4f", r))）→ 可评估 **做空限价单**（反弹至阻力卖出）。")
        }
        if nearSupport == nil && nearResist == nil {
            lines.append("- 未识别到极近的支撑/阻力；若仍在通道/区间边界区域，请结合 K 线摆动高低点与 EMA 自行定价。")
        }
        if direction == "neutral" {
            lines.append("- 阶段一 direction=neutral：**§9.0P 默认 wait**（禁止双边边界挂单）。")
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
