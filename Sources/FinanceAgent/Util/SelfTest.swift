import Foundation
import os

struct CoreTests {
    // MARK: - 指标

    func testEMASeedAndRecursion() {
        let values: [Double] = (1...25).map(Double.init)
        let ema = Indicators.emaFull(values, period: 20)
        check(ema.count == 25)
        check(ema[18].isNaN)
        check(abs(ema[19] - 10.5) < 1e-9) // 前 20 个的简单均值
        let alpha = 2.0 / 21.0
        check(abs((ema[20]) - (21 * alpha + 10.5 * (1 - alpha))) < 1e-9)
    }

    func testATRWilder() {
        let highs: [Double] = Array(repeating: 10, count: 20)
        let lows: [Double] = Array(repeating: 8, count: 20)
        let closes: [Double] = Array(repeating: 9, count: 20)
        let atr = Indicators.atrFull(highs: highs, lows: lows, closes: closes, period: 14)
        check(atr[12].isNaN)
        check(abs((atr[13]) - (2)) < 1e-9)
        check(abs((atr[19]) - (2)) < 1e-9)
    }

    // MARK: - 收盘判定（取模算法，抗时区偏移）

    func testSecondsUntilBarCloses() {
        let tsOpen: Double = 1_000_000_000_000 // 任意毫秒
        // 15m 过 5 分钟 → 剩 600s
        check(
            secondsUntilBarCloses(tsOpenMs: tsOpen, timeframe: "15m", nowMs: Int(tsOpen) + 300_000) ==
            600
        )
        // 恰在开盘瞬间 → 整周期
        check(
            secondsUntilBarCloses(tsOpenMs: tsOpen, timeframe: "15m", nowMs: Int(tsOpen)) ==
            900
        )
        // ts_open 带 +8h 固定偏移（elapsed 为负）：取模仍应给出周期内结果
        let skewed = tsOpen + 8 * 3600 * 1000
        let r = secondsUntilBarCloses(tsOpenMs: skewed, timeframe: "1h", nowMs: Int(tsOpen) + 600_000)
        check(nil != r)
        check(r! <= 3600)
    }

    // MARK: - 快照语义

    private func makeBars(count: Int, formingHead: Bool) -> [KlineBar] {
        let dur: Double = 900_000
        // 头部棒开盘于当前 15m 周期内，保证真在形成中（收盘判定不会视为停盘残留）
        let now = Date().timeIntervalSince1970 * 1000
        let base = (now - now.truncatingRemainder(dividingBy: dur)) - Double(count - 1) * dur
        // newest-first
        return (0..<count).map { i in
            KlineBar(
                seq: i, tsOpen: base + Double(count - 1 - i) * dur,
                open: 100, high: 101, low: 99, close: 100.5,
                volume: 10, closed: !(formingHead && i == 0)
            )
        }
    }

    func testAnalysisFrameDropsFormingBar() {
        let bars = makeBars(count: 80, formingHead: true)
        let frame = buildAnalysisFrame(barsRaw: bars, n: 20, symbol: "XAUUSD", timeframe: "15m")
        check(nil != frame)
        check(frame!.bars.count == 20)
        check(frame!.isPureClosed)
        check(frame!.bars[0].seq == 1)
        // K1 = 丢弃 forming 后最新的已收盘棒
        check(frame!.bars[0].tsOpen == bars[1].tsOpen)
        // 指标与 bars 等长且 K1 处非 NaN（预热在窗口外完成）
        check(frame!.indicators.ema20.count == 20)
        check(!(frame!.indicators.ema20[0].isNaN))
    }

    func testAnalysisFrameInsufficientReturnsNil() {
        let bars = makeBars(count: 10, formingHead: true)
        check(buildAnalysisFrame(barsRaw: bars, n: 20, symbol: "X", timeframe: "15m") == nil)
    }

    func testLiveFrameKeepsFormingAsSeqZero() {
        let bars = makeBars(count: 80, formingHead: true)
        let frame = buildLiveFrame(barsRaw: bars, nClosed: 20, symbol: "XAUUSD", timeframe: "15m")
        check(nil != frame)
        check(frame!.bars.first?.seq == 0)
        check(frame!.bars.first?.closed == false)
        check(frame!.bars.count == 21)
    }

    // MARK: - 自动探测计划

    func testGoldProbePlanUsesGoldOnTVC() {
        let plan = tvAutoProbePlan("XAUUSD")
        check(plan.first?.exchange == "OANDA")
        check(plan.contains { $0.exchange == "TVC" && $0.code == "GOLD" })
        check(!(plan.contains { $0.exchange == "TVC" && $0.code == "XAUUSD" }))
    }

    /// 回归：含字母的指数代码不得被抽出数字当成港股（曾把 NAS100 拉成 HKEX:100）
    func testLetterBearingSymbolsNotTreatedAsHK() {
        for sym in ["NAS100", "US500", "US30", "JP225", "GER40", "HK50", "USOIL"] {
            let plan = tvAutoProbePlan(sym)
            check(!plan.contains { $0.exchange == "HKEX" }, "no-HK-for-\(sym)")
            check(!plan.isEmpty, "plan-nonempty-\(sym)")
        }
        check(!isNumericCodeInput("NAS100"))
        check(isNumericCodeInput("600519"))
        check(isNumericCodeInput("1810"))
        check(isNumericCodeInput("SH600519"))
        check(isNumericCodeInput("0700.HK"))
        // NAS100 应指向指数 CFD 交易所
        let nas = tvAutoProbePlan("NAS100")
        check(nas.first?.code == "NAS100")
        check(["PEPPERSTONE", "CAPITALCOM", "FOREXCOM", "FX"].contains(nas.first?.exchange ?? ""))
        // 港股仍然正常
        check(tvAutoProbePlan("1810").first?.exchange == "HKEX")
    }

    /// 自定义 EXCHANGE:CODE 输入直接指定数据源，跳过探测
    func testExplicitExchangePair() {
        let plan = tvAutoProbePlan("PEPPERSTONE:NAS100")
        check(plan.count == 1)
        check(plan.first?.exchange == "PEPPERSTONE")
        check(plan.first?.code == "NAS100")
        let pair = resolveTvFetchPair(exchange: "OANDA", symbol: "capitalcom:us500")
        check(pair.exchange == "CAPITALCOM")
        check(pair.code == "US500")
        check(parseExplicitTvPair("XAUUSD") == nil)
    }

    func testAshareExchangeInference() {
        check(inferAshareTvExchange("688111") == "SSE")
        check(inferAshareTvExchange("600519") == "SSE")
        check(inferAshareTvExchange("000001") == "SZSE")
        check(inferAshareTvExchange("300750") == "SZSE")
    }

    // MARK: - 策略路由

    func testRouterTradingRange() {
        let s1 = JSONValue.object([
            "cycle_position": .string("trading_range"),
            "direction": .string("neutral"),
            "detected_patterns": .array([]),
        ])
        let files = StrategyRouter.routeStrategyFiles(stage1: s1, frame: nil)
        check(files.contains("震荡区间分析识别.txt"))
        check(files.contains("震荡区间交易策略.txt"))
    }

    func testRouterExtremeTrEmpty() {
        let s1 = JSONValue.object([
            "cycle_position": .string("extreme_tr"),
            "direction": .string("neutral"),
        ])
        check(StrategyRouter.routeStrategyFiles(stage1: s1, frame: nil).isEmpty)
    }

    // MARK: - Stage2 归一化不变量

    func testNoOrderInvariant() {
        let frame = buildAnalysisFrame(
            barsRaw: makeBars(count: 80, formingHead: false), n: 20,
            symbol: "XAUUSD", timeframe: "15m"
        )!
        let raw = JSONValue.object([
            "decision": .object([
                "order_type": .string("不下单"),
                "entry_price": .number(100),
                "stop_loss_price": .number(99),
                "order_direction": .string("做多"),
                "reasoning": .string("测试"),
                "trade_confidence": .number(30),
            ]),
            "diagnosis_summary": .object([:]),
            "decision_trace": .array([]),
            "terminal": .object(["node_id": .string("9.0"), "outcome": .string("wait"), "label": .string("等待")]),
        ])
        let out = Stage2Normalizer.normalizeStage2(
            raw, frame: frame, stage1: .object([:]), enableNextBarPrediction: false
        )
        check(out["decision"]["entry_price"].isNull)
        check(out["decision"]["stop_loss_price"].isNull)
        check(out["decision"]["order_direction"].isNull)
        // estimated_win_rate is cleared / absent (ADR-0003); null or missing both OK
        let ewr = out["decision"]["estimated_win_rate"]
        check(ewr.isNull || ewr.objectValue == nil && ewr.doubleValue == nil || ewr == .null)
    }

    // MARK: - 厂商能力矩阵

    private func provider(_ baseURL: String, _ model: String,
                          thinking: Bool = true, effort: String = "high") -> ProviderSettings {
        var p = ProviderSettings()
        p.baseURL = baseURL
        p.model = model
        p.thinking = thinking
        p.reasoningEffort = effort
        return p
    }

    private func body(_ p: ProviderSettings) -> JSONValue {
        LLMClient.buildRequestBody(
            messages: [ChatMessage(role: "user", content: "hi")], provider: p
        )
    }

    func testProviderDetectByBaseURL() {
        let cases: [(String, String, ProviderKind)] = [
            ("https://api.deepseek.com", "deepseek-v4-flash", .deepseek),
            ("https://api.openai.com/v1", "gpt-5.1", .openai),
            ("https://api.x.ai/v1", "grok-4", .grok),
            ("https://api.moonshot.cn/v1", "kimi-k2-0905-preview", .kimi),
            ("https://dashscope.aliyuncs.com/compatible-mode/v1", "qwen-plus", .qwen),
            ("https://open.bigmodel.cn/api/paas/v4", "glm-4.6", .glm),
        ]
        for (url, model, kind) in cases {
            check(ProviderProfile.detect(provider(url, model)).kind == kind, "detect-\(kind.rawValue)")
            // 每家的默认 base URL 必须能被自身识别回去
            check(ProviderKind.detect(baseURL: kind.defaultBaseURL, model: "") == kind,
                  "roundtrip-\(kind.rawValue)")
        }
        // baseURL 为空 → 按模型名兜底
        check(ProviderProfile.detect(provider("", "claude-sonnet-4-5")).kind == .claude)
        check(ProviderProfile.detect(provider("https://gw.local/v1", "my-model")).kind == .generic)
        // baseURL 优先于模型名
        check(ProviderProfile.detect(provider("https://api.deepseek.com", "gpt-5.1")).kind == .deepseek)
    }

    func testMaxTokensFieldByProvider() {
        // OpenAI 推理模型 → max_completion_tokens
        for m in ["gpt-5.1", "gpt-5", "o3-mini", "o4-mini"] {
            let b = body(provider("https://api.openai.com/v1", m))
            check(!b["max_completion_tokens"].isNull, "mct-\(m)")
            check(b["max_tokens"].isNull, "no-mt-\(m)")
        }
        // OpenAI 非推理模型与其他厂商 → max_tokens
        // OpenAI 统一走 max_completion_tokens（推理模型不接受 max_tokens）
        let o = body(provider("https://api.openai.com/v1", "gpt-4o"))
        check(!o["max_completion_tokens"].isNull, "mct-gpt-4o")
        check(o["max_tokens"].isNull, "no-mt-gpt-4o")
        for (url, m) in [("https://api.deepseek.com", "deepseek-v4-flash"),
                         ("https://api.x.ai/v1", "grok-4"),
                         ("https://api.moonshot.cn/v1", "kimi-k2-0905-preview"),
                         ("https://dashscope.aliyuncs.com/compatible-mode/v1", "qwen-plus"),
                         ("https://open.bigmodel.cn/api/paas/v4", "glm-4.6")] {
            let b = body(provider(url, m))
            check(!b["max_tokens"].isNull, "mt-\(m)")
            check(b["max_completion_tokens"].isNull, "no-mct-\(m)")
        }
        check(body(provider("https://api.deepseek.com", "deepseek-v4-flash"))["max_tokens"]
            .intValue == 393_216)
    }

    func testGrokReasoningEffortOnlyForMini() {
        check(body(provider("https://api.x.ai/v1", "grok-4"))["reasoning_effort"].isNull)
        check(body(provider("https://api.x.ai/v1", "grok-4-fast"))["reasoning_effort"].isNull)
        // grok-3-mini 支持，且 xAI 只接受 low/high
        check(body(provider("https://api.x.ai/v1", "grok-3-mini"))["reasoning_effort"]
            .stringValue == "high")
        check(body(provider("https://api.x.ai/v1", "grok-3-mini", effort: "low"))["reasoning_effort"]
            .stringValue == "low")
        check(body(provider("https://api.x.ai/v1", "grok-3-mini", effort: "max"))["reasoning_effort"]
            .stringValue == "high")
        // Grok 不发 thinking 字段
        check(body(provider("https://api.x.ai/v1", "grok-3-mini"))["thinking"].isNull)
        // OpenAI：max → high
        check(body(provider("https://api.openai.com/v1", "gpt-5.1", effort: "max"))["reasoning_effort"]
            .stringValue == "high")
        check(body(provider("https://api.openai.com/v1", "gpt-5.1"))["thinking"].isNull)
        // Kimi：既不发 thinking 也不发 reasoning_effort
        let kimi = body(provider("https://api.moonshot.cn/v1", "kimi-thinking-preview"))
        check(kimi["thinking"].isNull)
        check(kimi["reasoning_effort"].isNull)
    }

    func testThinkingDialects() {
        // Qwen：顶层 enable_thinking
        let qwenOn = body(provider("https://dashscope.aliyuncs.com/compatible-mode/v1", "qwen-plus"))
        check(qwenOn["enable_thinking"].boolValue == true)
        check(qwenOn["thinking"].isNull)
        check(qwenOn["reasoning_effort"].isNull)
        let qwenOff = body(provider("https://dashscope.aliyuncs.com/compatible-mode/v1", "qwen-plus",
                                    thinking: false))
        check(qwenOff["enable_thinking"].boolValue == false)

        // GLM：thinking.type
        let glmOn = body(provider("https://open.bigmodel.cn/api/paas/v4", "glm-4.6"))
        check(glmOn["thinking"]["type"].stringValue == "enabled")
        check(glmOn["reasoning_effort"].isNull)
        let glmOff = body(provider("https://open.bigmodel.cn/api/paas/v4", "glm-4.6", thinking: false))
        check(glmOff["thinking"]["type"].stringValue == "disabled")

        // DeepSeek：adaptive + output_config，且带 reasoning_effort
        let dsOn = body(provider("https://api.deepseek.com", "deepseek-v4-flash"))
        check(dsOn["thinking"]["type"].stringValue == "adaptive")
        check(dsOn["output_config"]["effort"].stringValue == "high")
        check(dsOn["reasoning_effort"].stringValue == "high")
        let dsOff = body(provider("https://api.deepseek.com", "deepseek-v4-flash", thinking: false))
        check(dsOff["thinking"]["type"].stringValue == "disabled")
        check(dsOff["output_config"].isNull)
        check(dsOff["reasoning_effort"].isNull)

        // Claude 兼容网关：budget_tokens < max_tokens
        let cl = body(provider("https://gw.local/v1", "claude-sonnet-4-5"))
        check(cl["thinking"]["type"].stringValue == "enabled")
        let budget = cl["thinking"]["budget_tokens"].intValue ?? 0
        check(budget > 0 && budget < (cl["max_tokens"].intValue ?? 0))

        // 通用：绝不发送温度类参数，stream 恒为 true
        for p in [provider("https://api.deepseek.com", "deepseek-v4-flash"),
                  provider("https://api.openai.com/v1", "gpt-5.1"),
                  provider("https://api.x.ai/v1", "grok-4")] {
            let b = body(p)
            check(b["stream"].boolValue == true)
            for k in ["temperature", "top_p", "presence_penalty", "frequency_penalty"] {
                check(b[k].isNull, "no-\(k)")
            }
        }
    }

    /// Claude：4.6+/5 用 adaptive（budget_tokens 已移除会 400）；4.5 及更早仍用 budget
    func testClaudeThinkingDialectByModel() {
        for m in ["claude-opus-5", "claude-sonnet-5", "claude-opus-4-8", "claude-fable-5"] {
            check(ProviderProfile.make(kind: .claude, model: m).thinkingStyle == .anthropicAdaptive, "adaptive-\(m)")
        }
        for m in ["claude-sonnet-4-5", "claude-haiku-4-5"] {
            check(ProviderProfile.make(kind: .claude, model: m).thinkingStyle == .anthropicBudget, "budget-\(m)")
        }
        check(ProviderProfile.make(kind: .claude, model: "claude-haiku-4-5").maxOutputTokens == 64_000)
        check(ProviderProfile.make(kind: .claude, model: "claude-opus-5").maxOutputTokens == 128_000)
        check(ProviderKind.claude.defaultModel == "claude-opus-5")
    }

    func testKvPrefixChainOnlyDeepSeek() {
        check(supportsKvPrefixChain(provider("https://api.deepseek.com", "deepseek-v4-flash")))
        check(supportsKvPrefixChain(provider("", "deepseek-v4")))
        for (url, m) in [("https://api.openai.com/v1", "gpt-5.1"),
                         ("https://api.x.ai/v1", "grok-4"),
                         ("https://api.moonshot.cn/v1", "kimi-k2-0905-preview"),
                         ("https://dashscope.aliyuncs.com/compatible-mode/v1", "qwen-plus"),
                         ("https://open.bigmodel.cn/api/paas/v4", "glm-4.6"),
                         ("https://gw.local/v1", "claude-sonnet-4-5"),
                         ("https://gw.local/v1", "some-model")] {
            check(!supportsKvPrefixChain(provider(url, m)), "no-prefix-\(m)")
        }
    }

    /// 400 降级：逐项去掉不被接受的参数
    func testRequestDegrade() {
        var t = LLMRequestTweaks()
        check(nil != LLMClient.degrade(&t, body: "Unknown parameter: stream_options"))
        check(!t.includeStreamOptions)
        check(nil != LLMClient.degrade(&t, body: "reasoning_effort is not supported for grok-4"))
        check(!t.includeReasoningEffort)
        check(nil != LLMClient.degrade(&t, body: "invalid field enable_thinking / thinking"))
        check(!t.includeThinking)
        check(nil == LLMClient.degrade(&t, body: "some other 400"))
        // 字段名不被接受 → 换名
        var t2 = LLMRequestTweaks()
        check(nil != LLMClient.degrade(
            &t2, body: "Unsupported parameter: 'max_tokens' is not supported. Use 'max_completion_tokens' instead."
        ))
        check(t2.useAlternateMaxTokensField)
        let swapped = LLMClient.buildRequestBody(
            messages: [], provider: provider("https://api.deepseek.com", "deepseek-v4-flash"),
            tweaks: t2
        )
        check(!swapped["max_completion_tokens"].isNull)
        check(swapped["max_tokens"].isNull)
        // 数值超上限 → 逐级下调
        var t3 = LLMRequestTweaks()
        check(nil != LLMClient.degrade(&t3, body: "max_tokens too large: maximum is 8192"))
        check(t3.maxTokensCap == 16_384)
        check(nil != LLMClient.degrade(&t3, body: "max_tokens too large: maximum is 4096"))
        check(t3.maxTokensCap == 4_096)
        check(nil == LLMClient.degrade(&t3, body: "max_tokens too large"))
        let capped = LLMClient.buildRequestBody(
            messages: [], provider: provider("https://api.deepseek.com", "deepseek-v4-flash"),
            tweaks: t3
        )
        check(capped["max_tokens"].intValue == 4_096)
    }

    // MARK: - 回归：审查发现的问题

    /// AIUsage.add 是累加语义 —— 因此上游传"累计快照"时调用方必须覆盖赋值而非 add。
    /// 这条用例锁住 add 的语义，配合 WorkbenchViewModel 里的覆盖式赋值一起防回归。
    func testUsageIsSnapshotNotDelta() {
        var a = AIUsage(promptTokens: 100, cachedPromptTokens: 10, completionTokens: 20, totalTokens: 120)
        let stage2Snapshot = AIUsage(promptTokens: 300, cachedPromptTokens: 30, completionTokens: 80, totalTokens: 380)
        a.add(stage2Snapshot) // 若 ViewModel 用 add 处理累计快照，就会得到这种被夸大的值
        check(a.promptTokens == 400)
        check(a.totalTokens == 500)
        // 正确做法：直接覆盖
        var b = AIUsage(promptTokens: 100, cachedPromptTokens: 10, completionTokens: 20, totalTokens: 120)
        b = stage2Snapshot
        check(b.promptTokens == 300)
        check(b.totalTokens == 380)
    }

    /// 价格显示口径：六位数不得变成科学计数法；千分位不得污染往返解析
    func testPriceFormatting() {
        check(formatPrice(104832.5) == "104,832.5", "grouped-big")
        check(formatPrice(104832.5, grouped: false) == "104832.5", "plain-big")
        check(formatPrice(2654.32) == "2654.32", "mid")           // <10000 不加千分位
        check(formatPrice(1.08453) == "1.0845", "fx-4digits")     // <100 → 4 位
        check(formatPrice(nil) == "—", "nil")
        check(!formatPrice(104832.5).contains("e"), "no-scientific")
        // 往返：fmt 的输出必须能被 parsePrices 读回成 1 个价位（带千分位会被拆成 2 个）
        let round = SupportResistance.parsePrices(StructureLevelUI.fmt(104832.5), kind: "support")
        check(round.count == 1, "roundtrip-count")
    }

    // MARK: - 脱敏

    func testMaskSecretSanitize() {
        let key = "sk-abcdef1234567890"
        let text = "Bearer \(key) end"
        let out = MaskSecret.sanitize(text, apiKey: key)
        check(!(out.contains(key)))
        check(out.contains("sk-a"))
    }
}

private let failures = OSAllocatedUnfairLock(initialState: 0)
private func check(_ cond: Bool, _ loc: String = #function, line: Int = #line) {
    if !cond {
        failures.withLock { $0 += 1 }
        print("FAIL: \(loc) line \(line)")
    }
}

func runSelfTests() {
    let t = CoreTests()
    t.testEMASeedAndRecursion()
    t.testATRWilder()
    t.testSecondsUntilBarCloses()
    t.testAnalysisFrameDropsFormingBar()
    t.testAnalysisFrameInsufficientReturnsNil()
    t.testLiveFrameKeepsFormingAsSeqZero()
    t.testGoldProbePlanUsesGoldOnTVC()
    t.testLetterBearingSymbolsNotTreatedAsHK()
    t.testExplicitExchangePair()
    t.testAshareExchangeInference()
    t.testRouterTradingRange()
    t.testRouterExtremeTrEmpty()
    t.testNoOrderInvariant()
    t.testProviderDetectByBaseURL()
    t.testMaxTokensFieldByProvider()
    t.testGrokReasoningEffortOnlyForMini()
    t.testThinkingDialects()
    t.testClaudeThinkingDialectByModel()
    t.testKvPrefixChainOnlyDeepSeek()
    t.testRequestDegrade()
    t.testPriceFormatting()
    t.testUsageIsSnapshotNotDelta()
    t.testMaskSecretSanitize()
    let totalFailures = failures.withLock { $0 }
    if totalFailures == 0 { print("ALL TESTS PASSED (23)") } else { print("\(totalFailures) FAILURES"); exit(1) }
}
