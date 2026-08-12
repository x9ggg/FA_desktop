import Foundation

/// 分析后自由追问会话。
/// 稳定前缀三消息（system 规则 / 上次分析 JSON / 程序合成回忆摘要）保证 KV 前缀缓存。
/// Follow-up Event 永远锚定源 Analysis Run 的原始 Analysis Snapshot（ADR-0006）：
/// 帧在 init 时冻结，send 不再接受刷新后的行情。
/// 用 actor 而非 class：turn / historyFull 是可变状态，
/// 若两次 send 并发（例如"清空"后立刻再发一条），无锁的 Array append 会造成堆损坏。
actor FreeChatSession {
    private let record: JSONValue          // 完整分析记录（含 stage1/stage2 JSON、meta）
    /// Frozen source Analysis Snapshot — sole market evidence for every Follow-up Event.
    private let sourceSnapshot: AnalysisSnapshot
    /// Source Analysis Run identity for Follow-up Event linkage.
    private let sourceRunID: AnalysisRunID
    /// Fingerprint of the frozen snapshot (enforced on every turn).
    private let snapshotIdentity: AnalysisSnapshotIdentity
    private let settings: AppSettings
    private let client: LLMClient
    private let writer: PendingWriter
    private let recordBasename: String

    private let cachedPrefix: [ChatMessage]
    /// 完整历史（assistant 含 reasoning，UI 展示用）
    private(set) var historyFull: [(role: String, content: String, reasoning: String?)] = []
    private var turn = 0
    /// Immutable Follow-up Events produced by this session (also written to .followups.jsonl).
    private(set) var followUpEvents: [FollowUpEvent] = []

    /// Ground follow-up on the source run's original Analysis Snapshot only (ADR-0006).
    init(
        record: JSONValue,
        sourceSnapshot: AnalysisSnapshot,
        settings: AppSettings,
        sourceRunID: AnalysisRunID
    ) {
        self.record = record
        self.sourceSnapshot = sourceSnapshot
        self.sourceRunID = sourceRunID
        self.snapshotIdentity = AnalysisSnapshotIdentity(snapshot: sourceSnapshot)
        self.settings = settings
        self.client = LLMClient()
        self.writer = PendingWriter(apiKey: settings.provider.apiKey)
        self.recordBasename = PendingWriter.buildBasename(record)
        self.cachedPrefix = Self.buildPrefix(record: record, frame: sourceSnapshot.asKlineFrame())
    }

    var frozenSnapshotIdentity: AnalysisSnapshotIdentity { snapshotIdentity }
    var frozenFrame: KlineFrame { sourceSnapshot.asKlineFrame() }
    var runID: AnalysisRunID { sourceRunID }
    var frozenSnapshot: AnalysisSnapshot { sourceSnapshot }

    // MARK: - 稳定前缀

    private static func buildPrefix(record: JSONValue, frame: KlineFrame) -> [ChatMessage] {
        var prefix: [ChatMessage] = []

        // [0] system —— 追问助手 5 条规则（与 free_chat.py 一致）
        prefix.append(ChatMessage(role: "system", content:
            "你是 Finance Agent 的【追问助手】（post-analysis advisor），不是在执行新的完整两阶段分析。\n"
            + "你的目标是：优先、直接回答用户当前问题；必要时引用价格行为/关键价位/风险控制。\n"
            + "\n"
            + "严格规则：\n"
            + "1) 默认用自然语言回答；除非用户明确要求 JSON/决策树，否则不要输出二元决策树 JSON。\n"
            + "2) 如果用户问的是【已有仓位管理】（止损/止盈/减仓/持有/加仓）：\n"
            + "   - 只围绕持仓管理回答，不要重新跑完整下单决策。\n"
            + "   - 先给结论（可以/不建议/条件允许），再给依据（结构/关键位/信号），再给风险控制（最大亏损、触发条件）。\n"
            + "3) 如果用户问题信息不足，最多问 1-2 个澄清点（例如仓位大小、入场价、止损距离）。\n"
            + "4) 不要编造数据；以用户消息附带的「源 Analysis Snapshot K线数据」为准"
            + "（固定为源 Analysis Run 的原始快照，禁止当作最新行情）。\n"
            + "5) K线棒型描述（上影线/下影线/实体大小/涨跌方向）必须以「K1数据·程序计算」字段中的数值为准，\n"
            + "   禁止凭记忆或猜测描述棒型特征——程序计算的 upper_wick/lower_wick/body 是唯一可信来源。\n"
            + "6) 若用户要求基于最新行情重新分析，应明确说明需要创建 Reanalysis Run，而不是在本追问中刷新 K 线。\n"
        ))

        // [1] user —— 上次分析 JSON（meta 剔除时间戳等易变字段，保持前缀稳定）
        let meta = record["meta"]
        let metaStable: JSONValue = .object([
            "symbol": meta["symbol"],
            "timeframe": meta["timeframe"],
            "bar_count": meta["bar_count"],
            "decision_stance": meta["decision_stance"],
            "model": meta["ai_provider"]["model"],
        ])
        let ref: JSONValue = .object([
            "meta": metaStable,
            "stage1_diagnosis": record["stage1_diagnosis"].isNull ? .object([:]) : record["stage1_diagnosis"],
            "stage2_decision": record["stage2_decision"].isNull ? .object([:]) : record["stage2_decision"],
        ])
        prefix.append(ChatMessage(role: "user", content:
            "## 上次分析结果（仅供参考，不是新的决策任务）\n\n"
            + "```json\n\(ref.serialized(pretty: true))\n```\n"
        ))

        // [2] assistant —— 程序合成回忆摘要（用校验后 JSON + 程序现算 K1 事实，防幻觉循环）
        let s2 = record["stage2_decision"]
        let decision = s2["decision"]
        let orderType = decision["order_type"].stringValue ?? "不下单"
        let orderDir = decision["order_direction"].stringValue
        let reasoning = decision["reasoning"].stringValue ?? ""
        let watchPoints = (decision["watch_points"].arrayValue ?? []).compactMap(\.stringValue)

        var recallParts: [String] = []
        recallParts.append("【上次决策结果】\(orderType)" + (orderDir.map { "（\($0)）" } ?? ""))

        // K1 程序计算事实（从源 Analysis Snapshot 现算）
        if let k1 = frame.bars.first {
            let upperWick = round3(k1.high - max(k1.open, k1.close))
            let lowerWick = round3(min(k1.open, k1.close) - k1.low)
            let body = round3(abs(k1.close - k1.open))
            let fullRange = round3(k1.high - k1.low)
            let bodyRatio = fullRange > 0 ? abs(k1.close - k1.open) / (k1.high - k1.low) : 0
            let directionZH = k1.close < k1.open ? "阴线" : (k1.close > k1.open ? "阳线" : "平盘")
            let prev = frame.bars.count > 1 ? frame.bars[1] : nil
            let programType = KlineFeatures.classifyBar(
                k1, prev: prev,
                bodyRatio: fullRange > 0 ? bodyRatio : nil,
                closePosition: fullRange > 0 ? (k1.close - k1.low) / (k1.high - k1.low) : nil
            )
            recallParts.append(
                "【K1数据·程序计算】K1（最新已收盘）：\(directionZH)，开=\(k1.open)，高=\(k1.high)，"
                + "低=\(k1.low)，收=\(k1.close)，量=\(k1.volume)；"
                + "实体=\(body)（占比\(String(format: "%.0f%%", bodyRatio * 100))），"
                + "上影=\(upperWick)，下影=\(lowerWick)；程序分类：\(programType)。"
            )
        }
        if !reasoning.isEmpty {
            let truncated = reasoning.count > 600 ? String(reasoning.prefix(600)) + "…" : reasoning
            recallParts.append("【决策推理摘要】\(truncated)")
        }
        if !watchPoints.isEmpty {
            recallParts.append("【关注点】" + watchPoints.prefix(3).joined(separator: "；"))
        }
        prefix.append(ChatMessage(role: "assistant", content: recallParts.joined(separator: "\n")))
        return prefix
    }

    // MARK: - 发送

    /// 发送追问（Follow-up Event）。
    /// K 线表始终来自 init 时冻结的源 Analysis Snapshot，忽略任何"刷新行情"意图。
    /// 返回 assistant 正文；追问轮次 append 到 record 同名 .followups.jsonl。
    func send(
        userText: String,
        cancel: CancelToken,
        onReasoning: @escaping @Sendable (String) -> Void,
        onContent: @escaping @Sendable (String) -> Void
    ) async throws -> (reply: String, event: FollowUpEvent) {
        turn += 1
        let turnNumber = turn

        // Always re-render from the frozen source snapshot — never accept live bars.
        let klineTableText = KlineTableRenderer.renderKlineTable(sourceSnapshot.asKlineFrame())

        // 组装历史：稳定前缀 + 已有轮次（assistant 剥离 reasoning）+ 新 user
        var history = cachedPrefix
        for msg in historyFull {
            history.append(ChatMessage(role: msg.role, content: msg.content))
        }
        var userContent = userText
        if !klineTableText.isEmpty {
            userContent =
                "## 源 Analysis Snapshot K线数据（固定；Follow-up Event 禁止刷新行情）\n\n"
                + "snapshot_series: \(snapshotIdentity.seriesIdentityKey)\n"
                + "k1_open_time_utc_ms: \(Int(snapshotIdentity.k1OpenTimeUTCMs))\n"
                + "bars_fingerprint: \(snapshotIdentity.barsFingerprint)\n\n"
                + "\(klineTableText)\n\n"
                + "---\n\n\(userText)"
        }
        history.append(ChatMessage(role: "user", content: userContent))

        if cancel.isCancelled {
            let event = try makeEvent(
                turnNumber: turnNumber, user: userText, content: "",
                reasoning: nil, usage: AIUsage(), cancelled: true
            )
            followUpEvents.append(event)
            persistTurn(event: event)
            throw LLMError.cancelled
        }

        let reply: AIReply
        do {
            reply = try await client.streamChat(
                messages: history,
                provider: settings.provider,
                cancel: cancel,
                onReasoning: onReasoning,
                onContent: onContent
            )
        } catch LLMError.cancelled {
            let event = try makeEvent(
                turnNumber: turnNumber, user: userText, content: "",
                reasoning: nil, usage: AIUsage(), cancelled: true
            )
            followUpEvents.append(event)
            persistTurn(event: event)
            throw LLMError.cancelled
        }

        historyFull.append((role: "user", content: userText, reasoning: nil))
        historyFull.append((role: "assistant", content: reply.content, reasoning: reply.reasoningContent))
        let event = try makeEvent(
            turnNumber: turnNumber,
            user: userText,
            content: reply.content,
            reasoning: reply.reasoningContent.isEmpty ? nil : reply.reasoningContent,
            usage: reply.usage,
            cancelled: false
        )
        followUpEvents.append(event)
        persistTurn(event: event)
        return (reply.content, event)
    }

    // MARK: - 内部

    private func makeEvent(
        turnNumber: Int, user: String, content: String, reasoning: String?,
        usage: AIUsage, cancelled: Bool
    ) throws -> FollowUpEvent {
        // Event is always grounded on the frozen source Analysis Snapshot (never refreshed).
        try RunRelationshipService.makeFollowUpEventOnSourceSnapshot(
            sourceRunID: sourceRunID,
            sourceSnapshot: sourceSnapshot,
            turnNumber: turnNumber,
            userText: user,
            assistantText: content,
            reasoningText: reasoning,
            usage: usage,
            cancelled: cancelled
        )
    }

    private func persistTurn(event: FollowUpEvent) {
        let turnJSON: JSONValue = .object([
            "turn": .number(Double(event.turnNumber)),
            "ts_ms": .number(event.createdAtUTC.timeIntervalSince1970 * 1000),
            "user": .string(event.userText),
            "ai_content": .string(event.assistantText),
            "ai_reasoning": event.reasoningText.map { .string($0) } ?? .null,
            "usage": .object([
                "prompt_tokens": .number(Double(event.usage.promptTokens)),
                "cached_prompt_tokens": .number(Double(event.usage.cachedPromptTokens)),
                "completion_tokens": .number(Double(event.usage.completionTokens)),
                "total_tokens": .number(Double(event.usage.totalTokens)),
            ]),
            "cancelled": .bool(event.cancelled),
            // Follow-up Event provenance (ADR-0006)
            "follow_up_event_id": .string(event.id),
            "source_run_id": .string(event.sourceRunID.value),
            "snapshot_identity": .object([
                "series_identity_key": .string(event.snapshotIdentity.seriesIdentityKey),
                "k1_open_time_utc_ms": .number(event.snapshotIdentity.k1OpenTimeUTCMs),
                "closed_bar_count": .number(Double(event.snapshotIdentity.closedBarCount)),
                "bars_fingerprint": .string(event.snapshotIdentity.barsFingerprint),
            ]),
        ])
        writer.appendFollowup(basename: recordBasename, turn: turnJSON)
    }

    private static func round3(_ v: Double) -> Double { (v * 1000).rounded() / 1000 }
}
