import Foundation

/// 两阶段分析编排：每次提交创建一个不可变 Analysis Run 与完整 Analysis Trace。
/// Live Reasoning Stream 仅透传提供方实际返回的推理内容，从不伪造（ADR-0004）。
final class TwoStageOrchestrator: @unchecked Sendable {
    private let assembler = PromptAssembler()
    private let client: any LLMStreamingClient
    /// Destination for Analysis Trace Files (injectable for offline tests).
    private let traceDirectory: URL

    init(
        client: any LLMStreamingClient = LLMClient(),
        traceDirectory: URL = AppPaths.recordsPendingDir
    ) {
        self.client = client
        self.traceDirectory = traceDirectory
    }

    // MARK: - 主流程

    /// Create a new immutable Analysis Run bound to an Eligible Analysis Snapshot.
    func submit(
        snapshot: AnalysisSnapshot,
        settings: AppSettings,
        cancel: CancelToken,
        callbacks: StreamCallbacks,
        runID: AnalysisRunID = AnalysisRunID(),
        /// Runtime allowance for this run when it belongs to a bounded Tracking Session.
        /// Nil keeps ordinary user-initiated analysis behavior unchanged.
        tokenBudgetLimit: Int? = nil
    ) async -> AnalysisOutcome {
        let frame = snapshot.asKlineFrame()
        var run = AnalysisRun(
            id: runID,
            snapshot: snapshot,
            modelID: settings.provider.model,
            baseURL: settings.provider.baseURL,
            decisionStance: settings.general.decisionStance.rawValue,
            startedAtUTC: Date()
        )
        var trace = AnalysisTraceBuilder(
            run: run,
            strategyVersion: StrategyVersion.from(settings: settings)
        )
        let writer = AnalysisTraceWriter(
            directory: traceDirectory,
            secrets: [settings.provider.apiKey].filter { !$0.isEmpty }
        )
        var outcome = AnalysisOutcome(runID: run.id, snapshot: snapshot)
        callbacks.onEvent(.runCreated(run.id))

        func seal(_ status: AnalysisRunTerminalStatus, partialReason: String? = nil) {
            run.finish(status)
            trace.run = run
            trace.usage = outcome.usage
            if let partialReason {
                trace.partialReason = partialReason
            }
            outcome.terminalStatus = status
            outcome.recordURL = writer.write(builder: trace)
            callbacks.onEvent(.recordSaved(outcome.recordURL))
        }

        // ── 取消检查（前置）──
        if cancel.isCancelled {
            outcome.errorMessage = "已取消"
            seal(.cancelled, partialReason: "user_cancelled")
            callbacks.onEvent(.cancelled)
            return outcome
        }

        // ── 前置数据闸门 §1.1（eligible snapshot still double-checked）──
        let preflight = DecisionNodes.checkPreflightData(frame)
        if !preflight.ok {
            trace.exception = .object([
                "type": .string("insufficient_data"),
                "stage": .string("preflight"),
                "message": .string(preflight.reason),
            ])
            outcome.errorMessage = preflight.reason
            seal(.failed, partialReason: "insufficient_data")
            callbacks.onEvent(.insufficientData(preflight.reason))
            return outcome
        }

        // ── Stage 1 ──
        callbacks.onEvent(.stage1Started)
        var messagesS1 = assembler.buildStage1(frame: frame, settings: settings)
        trace.stage1Messages = messagesS1

        let s1: StageRunResult
        do {
            s1 = try await runStageWithRetry(
                stage: .stage1,
                messages: messagesS1,
                frame: frame,
                stage1JSON: nil,
                settings: settings,
                cancel: cancel,
                callbacks: callbacks,
                usage: &outcome.usage,
                attemptsOut: &trace.stage1Attempts,
                tokenBudgetLimit: tokenBudgetLimit
            )
        } catch {
            return handleStageError(
                error, stage: .stage1, trace: &trace, run: &run,
                outcome: &outcome, writer: writer, callbacks: callbacks
            )
        }
        messagesS1 = s1.messages
        trace.stage1Messages = messagesS1
        emitRound(
            .stage1, messages: messagesS1, reply: s1.reply,
            validationInfo: s1.validationInfo, callbacks: callbacks
        )

        guard case .ok(let stage1JSON) = s1.result else {
            if case .failure(let f) = s1.result {
                trace.exception = .object([
                    "type": .string(f.category == "e" ? "provider_error" : "validation_error"),
                    "stage": .string("stage1"),
                    "category": .string(f.category),
                    "message": .string(f.message),
                    "missing_fields": .array(f.missingFields.map { .string($0) }),
                    "invalid_fields": .array(f.invalidFields.map { .string($0) }),
                ])
                outcome.errorMessage = f.message
                seal(.failed, partialReason: "stage1_\(f.category)")
                callbacks.onEvent(.stage1Failed(f.message))
            }
            return outcome
        }
        // Stage1 normalizer applies program direction + gate_trace injection (recorded as override).
        trace.appendOverride(
            stage: "stage1",
            kind: "output_normalization",
            detail: "Stage1Normalizer applied program direction vote, gate_trace program nodes, and feature injection."
        )
        trace.stage1Normalized = stage1JSON
        outcome.stage1 = stage1JSON
        callbacks.onEvent(.stage1Done)

        // ── 策略文件路由 ──
        let strategyFiles = StrategyRouter.routeStrategyFiles(stage1: stage1JSON, frame: frame)
        trace.strategyFiles = strategyFiles
        outcome.strategyFiles = strategyFiles

        // ── Stage 2 前取消检查 ──
        if cancel.isCancelled {
            outcome.errorMessage = "已取消"
            seal(.cancelled, partialReason: "user_cancelled")
            callbacks.onEvent(.cancelled)
            return outcome
        }

        callbacks.onEvent(.stage2Started(strategyFiles: strategyFiles))

        // ── Stage-One safety veto short-circuit（ADR-0027）：不调 Stage Two ──
        let gateResult = (stage1JSON["gate_result"].stringValue ?? "proceed").lowercased()
        if gateResult == "wait" || gateResult == "unknown" {
            let stage2JSON = DecisionTree.buildStage2GateWaitResponse(stage1: stage1JSON)
            callbacks.onContentToken(
                .stage2,
                "阶段一 gate_result=\(gateResult)，程序安全闸门短路：未调用 Stage Two 模型；No-Plan 来源=程序闸门。\n"
            )
            callbacks.onEvent(.stage2Done)
            trace.stage2Messages = []
            trace.stage2Normalized = stage2JSON
            trace.appendOverride(
                stage: "stage2",
                kind: "stage1_gate_short_circuit",
                detail: "gate_result=\(gateResult); Stage Two model call skipped; no-plan source=program_gate."
            )
            outcome.stage2 = stage2JSON
            outcome.gateShortcircuited = true
            outcome.noPlanSource = .programGate
            outcome.hasReferenceTradingPlan = false
            seal(.succeeded)
            return outcome
        }

        // ── Stage 2 组消息 + 流式 ──
        var messagesS2 = assembler.buildStage2(
            stage1Messages: messagesS1,
            stage1JSON: stage1JSON,
            frame: frame,
            strategyFiles: strategyFiles,
            settings: settings
        )
        trace.stage2Messages = messagesS2

        let s2: StageRunResult
        do {
            s2 = try await runStageWithRetry(
                stage: .stage2,
                messages: messagesS2,
                frame: frame,
                stage1JSON: stage1JSON,
                settings: settings,
                cancel: cancel,
                callbacks: callbacks,
                usage: &outcome.usage,
                attemptsOut: &trace.stage2Attempts,
                tokenBudgetLimit: tokenBudgetLimit
            )
        } catch {
            return handleStageError(
                error, stage: .stage2, trace: &trace, run: &run,
                outcome: &outcome, writer: writer, callbacks: callbacks
            )
        }
        messagesS2 = s2.messages
        trace.stage2Messages = messagesS2
        emitRound(
            .stage2, messages: messagesS2, reply: s2.reply,
            validationInfo: s2.validationInfo, callbacks: callbacks
        )

        guard case .ok(var stage2JSON) = s2.result else {
            if case .failure(let f) = s2.result {
                trace.exception = .object([
                    "type": .string(f.category == "e" ? "provider_error" : "validation_error"),
                    "stage": .string("stage2"),
                    "category": .string(f.category),
                    "message": .string(f.message),
                    "missing_fields": .array(f.missingFields.map { .string($0) }),
                    "invalid_fields": .array(f.invalidFields.map { .string($0) }),
                ])
                outcome.errorMessage = f.message
                outcome.noPlanSource = .terminalFailure
                outcome.hasReferenceTradingPlan = false
                seal(.failed, partialReason: "stage2_\(f.category)")
                callbacks.onEvent(.stage2Failed(f.message))
            }
            return outcome
        }

        // enable_next_bar_prediction=false 时移除 next_bar_prediction（校验后 pop）
        if !settings.general.enableNextBarPrediction,
           var obj = stage2JSON.objectValue {
            if obj["next_bar_prediction"] != nil {
                obj.removeValue(forKey: "next_bar_prediction")
                stage2JSON = .object(obj)
                trace.appendOverride(
                    stage: "stage2",
                    kind: "remove_next_bar_prediction",
                    detail: "enableNextBarPrediction=false; field removed after validation."
                )
            }
        }

        // ── Program Safety Gate（ADR-0007 / 0020）：可否决/清理，不可发明或反转方案 ──
        let modelOT = stage2JSON["decision"]["order_type"].stringValue
        let safety = ProgramSafetyGate.apply(stage2: stage2JSON, modelOrderTypeBeforeNormalize: modelOT)
        stage2JSON = safety.stage2
        for ov in safety.overrides {
            trace.appendOverride(stage: "stage2", kind: ov.kind, detail: ov.detail)
        }
        outcome.noPlanSource = safety.noPlanSource
        outcome.immediateOpportunityNotice = safety.immediateNotice
        outcome.analysisConflict = safety.analysisConflict
        // ADR-0057: stamp snapshot capture delay onto the typed plan for post-hoc attribution.
        if var plan = safety.referencePlan {
            plan.captureDelaySeconds = snapshot.provenance.captureDelaySeconds
            outcome.referencePlan = plan
        } else {
            outcome.referencePlan = nil
        }
        outcome.hasReferenceTradingPlan = safety.hasReferencePlan

        callbacks.onEvent(.stage2Done)
        trace.stage2Normalized = stage2JSON
        outcome.stage2 = stage2JSON
        seal(.succeeded)
        return outcome
    }

    // MARK: - 阶段执行（含校验重试循环）

    private struct StageRunResult {
        var messages: [ChatMessage]
        var reply: AIReply
        var result: ValidationResult
        var validationInfo: String
        var attempts: Int
    }

    private func runStageWithRetry(
        stage: AnalysisStage,
        messages initialMessages: [ChatMessage],
        frame: KlineFrame,
        stage1JSON: JSONValue?,
        settings: AppSettings,
        cancel: CancelToken,
        callbacks: StreamCallbacks,
        usage: inout AIUsage,
        attemptsOut: inout [TraceValidationAttempt],
        tokenBudgetLimit: Int?
    ) async throws -> StageRunResult {
        var messages = initialMessages
        // ADR-0026: at most two automatic Contract Retries (only output-contract failures).
        var retryMax = ProgramSafetyGate.cappedRetryMax(settings.validation.retryMax)
        if !settings.validation.retryEnabled { retryMax = 0 }
        if stage == .stage2 && !settings.validation.retryStage2 { retryMax = 0 }
        let retryMaxSemantic = min(
            ProgramSafetyGate.cappedRetryMax(settings.validation.retryMaxSemantic),
            retryMax
        )

        var attempt = 0
        var reply = try await streamStage(
            stage: stage, messages: messages, settings: settings,
            cancel: cancel, callbacks: callbacks,
            tokenBudgetLimit: tokenBudgetLimit, usageSoFar: usage
        )
        usage.add(reply.usage)
        callbacks.onUsage(usage)

        while true {
            if cancel.isCancelled { throw LLMError.cancelled }
            let rawText = Validator.coalesceModelJSONText(
                content: reply.content, reasoning: reply.reasoningContent
            )
            let result = Validator.validate(
                stage: stage,
                rawText: rawText,
                frame: frame,
                stage1: stage1JSON,
                enableNextBarPrediction: settings.general.enableNextBarPrediction
            )

            switch result {
            case .ok:
                attemptsOut.append(TraceValidationAttempt(
                    attemptIndex: attempt + 1,
                    stage: stage,
                    content: reply.content,
                    reasoningContent: reply.reasoningContent,
                    validationPassed: true,
                    validationInfo: attempt == 0 ? "首次校验通过" : "第 \(attempt + 1) 次尝试后校验通过",
                    category: nil,
                    missingFields: [],
                    invalidFields: []
                ))
                return StageRunResult(
                    messages: messages, reply: reply, result: result,
                    validationInfo: attempt == 0 ? "首次校验通过" : "第 \(attempt + 1) 次尝试后校验通过",
                    attempts: attempt + 1
                )
            case .failure(let failure):
                attemptsOut.append(TraceValidationAttempt(
                    attemptIndex: attempt + 1,
                    stage: stage,
                    content: reply.content,
                    reasoningContent: reply.reasoningContent,
                    validationPassed: false,
                    validationInfo: "校验失败（category=\(failure.category)）：\(failure.message)",
                    category: failure.category,
                    missingFields: failure.missingFields,
                    invalidFields: failure.invalidFields
                ))
                // Only output-contract categories may retry; quota/safety never answer-shop (ADR-0026).
                let allowed: Int
                if !ProgramSafetyGate.isContractRetryCategory(failure.category) {
                    allowed = 0
                } else if failure.category == "c" {
                    allowed = retryMaxSemantic
                } else {
                    allowed = retryMax
                }
                if attempt >= allowed {
                    return StageRunResult(
                        messages: messages, reply: reply, result: result,
                        validationInfo: "校验失败（category=\(failure.category)）：\(failure.message)",
                        attempts: attempt + 1
                    )
                }
                attempt += 1
                let maxAttempts = failure.category == "c" ? retryMaxSemantic : retryMax
                let feedback = Validator.buildRetryFeedback(
                    failure, stage: stage, attempt: attempt,
                    maxAttempts: maxAttempts, frame: frame
                )
                switch stage {
                case .stage1: callbacks.onEvent(.stage1Retry(attempt: attempt, reason: failure.message))
                case .stage2: callbacks.onEvent(.stage2Retry(attempt: attempt, reason: failure.message))
                }
                // 追加 [assistant(原文), user(反馈)] 后重发
                messages.append(ChatMessage(role: "assistant", content: rawText))
                messages.append(ChatMessage(role: "user", content: feedback))
                reply = try await streamStage(
                    stage: stage, messages: messages, settings: settings,
                    cancel: cancel, callbacks: callbacks,
                    tokenBudgetLimit: tokenBudgetLimit, usageSoFar: usage
                )
                usage.add(reply.usage)
                callbacks.onUsage(usage)
            }
        }
    }

    private func streamStage(
        stage: AnalysisStage,
        messages: [ChatMessage],
        settings: AppSettings,
        cancel: CancelToken,
        callbacks: StreamCallbacks,
        tokenBudgetLimit: Int?,
        usageSoFar: AIUsage
    ) async throws -> AIReply {
        let onReasoning = callbacks.onReasoningToken
        let onContent = callbacks.onContentToken
        var boundedSettings = settings
        if let tokenBudgetLimit {
            let used = Self.accountedTotal(usageSoFar)
            let remaining = tokenBudgetLimit - used
            let promptUpperBound = Self.promptTokenUpperBound(messages)
            guard remaining > promptUpperBound else {
                throw LLMError.trackingTokenBudgetInsufficient(
                    "Tracking Session 剩余 Token 预算不足以安全发起下一次模型调用"
                )
            }
            boundedSettings.provider.maxOutputTokensOverride = remaining - promptUpperBound
        }
        // Only forward provider-emitted reasoning; empty stream is honest absence (no fabrication).
        var reply = try await client.streamChat(
            messages: messages,
            provider: boundedSettings.provider,
            cancel: cancel,
            onReasoning: { chunk in
                if !chunk.isEmpty { onReasoning(stage, chunk) }
            },
            onContent: { chunk in onContent(stage, chunk) }
        )
        if Self.accountedTotal(reply.usage) == 0 {
            let prompt = Self.promptTokenUpperBound(messages)
            let completion = max(
                1,
                reply.content.utf8.count + reply.reasoningContent.utf8.count
            )
            reply.usage = AIUsage(
                promptTokens: prompt,
                cachedPromptTokens: 0,
                completionTokens: completion,
                totalTokens: prompt + completion
            )
        }
        return reply
    }

    /// Conservative upper bound for tokenizer output: every token consumes at least one
    /// UTF-8 byte, plus a small per-message framing allowance.
    private static func promptTokenUpperBound(_ messages: [ChatMessage]) -> Int {
        messages.reduce(256) { partial, message in
            partial + message.role.utf8.count + message.content.utf8.count + 32
        }
    }

    private static func accountedTotal(_ usage: AIUsage) -> Int {
        usage.totalTokens > 0
            ? usage.totalTokens
            : usage.promptTokens + usage.completionTokens
    }

    // MARK: - 错误处理与记录

    private func handleStageError(
        _ error: Error,
        stage: AnalysisStage,
        trace: inout AnalysisTraceBuilder,
        run: inout AnalysisRun,
        outcome: inout AnalysisOutcome,
        writer: AnalysisTraceWriter,
        callbacks: StreamCallbacks
    ) -> AnalysisOutcome {
        trace.usage = outcome.usage
        let llmError = error as? LLMError
        if let llmError, case .cancelled = llmError {
            run.finish(.cancelled)
            trace.run = run
            trace.partialReason = "user_cancelled"
            outcome.terminalStatus = .cancelled
            outcome.errorMessage = "已取消"
            outcome.recordURL = writer.write(builder: trace)
            callbacks.onEvent(.recordSaved(outcome.recordURL))
            callbacks.onEvent(.cancelled)
            return outcome
        }
        let message = llmError?.errorDescription ?? error.localizedDescription
        let isQuota: Bool
        if let llmError, case .quotaExhausted = llmError { isQuota = true } else { isQuota = false }
        trace.exception = .object([
            "type": .string(isQuota ? "provider_error" : "network_error"),
            "stage": .string(stage.rawValue),
            "message": .string(message),
        ])
        run.finish(.failed)
        trace.run = run
        trace.partialReason = "\(stage.rawValue)_error"
        outcome.terminalStatus = .failed
        outcome.errorMessage = message
        outcome.recordURL = writer.write(builder: trace)
        callbacks.onEvent(.recordSaved(outcome.recordURL))
        switch stage {
        case .stage1: callbacks.onEvent(.stage1Failed(message))
        case .stage2: callbacks.onEvent(.stage2Failed(message))
        }
        return outcome
    }

    private func emitRound(
        _ stage: AnalysisStage,
        messages: [ChatMessage],
        reply: AIReply,
        validationInfo: String,
        callbacks: StreamCallbacks
    ) {
        let systemPrompt = messages.first { $0.role == "system" }?.content ?? ""
        let userPrompt = messages.last { $0.role == "user" }?.content ?? ""
        callbacks.onRoundRecorded(AnalysisRound(
            stage: stage,
            systemPrompt: systemPrompt,
            userPrompt: userPrompt,
            rawResponse: reply.content,
            validationInfo: validationInfo
        ))
    }
}
