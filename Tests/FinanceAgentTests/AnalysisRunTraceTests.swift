import XCTest
@testable import FinanceAgentCore

// MARK: - Offline fake LLM (no network, no real API key)

/// Scripted LLM for formal Analysis Run tests.
final class ScriptedLLMClient: LLMStreamingClient, @unchecked Sendable {
    struct ScriptedReply: Sendable {
        var content: String
        var reasoning: String = ""
        var error: LLMError? = nil
        var usage = AIUsage(promptTokens: 10, cachedPromptTokens: 0, completionTokens: 5, totalTokens: 15)
    }

    private let lock = NSLock()
    private var queue: [ScriptedReply]
    private(set) var callCount = 0
    private(set) var reasoningChunksEmitted = 0
    private(set) var contentChunksEmitted = 0

    init(replies: [ScriptedReply]) {
        self.queue = replies
    }

    func streamChat(
        messages: [ChatMessage],
        provider: ProviderSettings,
        cancel: CancelToken,
        onReasoning: @escaping @Sendable (String) -> Void,
        onContent: @escaping @Sendable (String) -> Void
    ) async throws -> AIReply {
        if cancel.isCancelled { throw LLMError.cancelled }
        lock.lock()
        callCount += 1
        let next: ScriptedReply
        if queue.isEmpty {
            next = ScriptedReply(content: "no more scripted replies", error: .transport("script exhausted"))
        } else {
            next = queue.removeFirst()
        }
        lock.unlock()

        if let err = next.error { throw err }
        if cancel.isCancelled { throw LLMError.cancelled }

        if !next.reasoning.isEmpty {
            onReasoning(next.reasoning)
            lock.lock(); reasoningChunksEmitted += 1; lock.unlock()
        }
        if !next.content.isEmpty {
            onContent(next.content)
            lock.lock(); contentChunksEmitted += 1; lock.unlock()
        }
        return AIReply(
            content: next.content,
            reasoningContent: next.reasoning,
            usage: next.usage
        )
    }
}

// MARK: - Fixtures

final class AnalysisRunTraceTests: XCTestCase {

    private func makeBars(count: Int = 40) -> [KlineBar] {
        let step: Double = 900_000
        let end: Double = 1_700_000_000_000
        return (0..<count).map { i in
            let base = 100.0 + Double(i) * 0.1
            return KlineBar(
                seq: i + 1,
                tsOpen: end - Double(i) * step,
                open: base,
                high: base + 1,
                low: base - 1,
                close: base + 0.3,
                volume: 100,
                closed: true
            )
        }
    }

    private func makeSnapshot(bars: [KlineBar]? = nil) -> AnalysisSnapshot {
        let closed = bars ?? makeBars()
        let series = makeMarketSeries(
            providerID: "fake-provider",
            exchangeOrVenue: "BINANCE",
            sourceSymbol: "BTCUSDT",
            timeframe: "15m"
        )
        let provenance = SnapshotProvenance.from(
            series: series,
            trustTier: .official,
            requestTimeUTC: Date(timeIntervalSince1970: 1_700_000_100)
        )
        return AnalysisSnapshot(
            series: series,
            closedBars: closed,
            provenance: provenance,
            k1OpenTimeUTCMs: closed.first?.tsOpen ?? 0
        )
    }

    private func makeSettings(apiKey: String = "sk-test-secret-key-ABCDEFG12345") -> AppSettings {
        var s = AppSettings()
        s.provider.apiKey = apiKey
        s.provider.model = "fake-model"
        s.provider.baseURL = "https://example.test/v1"
        s.provider.thinking = false
        s.general.enableNextBarPrediction = false
        s.validation.retryEnabled = true
        s.validation.retryMax = 2
        s.validation.retryMaxSemantic = 1
        s.validation.retryStage2 = true
        return s
    }

    private func stage1JSON(gateResult: String = "wait") -> String {
        // Minimal contract-valid Stage One payload (normalizer fills program nodes).
        """
        {
          "cycle_position": "trading_range",
          "direction": "neutral",
          "diagnosis_confidence": 55,
          "market_phase": "ranging",
          "detected_patterns": ["trading_range"],
          "key_signals": ["range_high_test"],
          "htf_context": "higher timeframe neutral",
          "entry_setup": "none",
          "strategy_files_needed": [],
          "bar_by_bar_summary": [
            {"bar":"K5","bar_type":"doji","role":"context","context_effect":"neutral"},
            {"bar":"K4","bar_type":"trend","role":"context","context_effect":"bullish"},
            {"bar":"K3","bar_type":"trend","role":"context","context_effect":"bearish"},
            {"bar":"K2","bar_type":"doji","role":"confirmation","context_effect":"neutral"},
            {"bar":"K1","bar_type":"trend","role":"signal","context_effect":"bullish"}
          ],
          "gate_trace": [],
          "gate_result": "\(gateResult)"
        }
        """
    }

    private func stage2JSONNoOrder() -> String {
        """
        {
          "decision": {
            "order_type": "不下单",
            "reasoning": "测试无方案结果",
            "diagnosis_confidence": 50,
            "diagnosis_confidence_reasoning": "结构不清晰",
            "trade_confidence": 20,
            "trade_confidence_reasoning": "无入场",
            "key_factors": ["range"],
            "watch_points": ["breakout"],
            "risk_assessment": "低"
          },
          "diagnosis_summary": {
            "cycle_position": "trading_range",
            "direction": "neutral",
            "key_signals": []
          },
          "decision_trace": [],
          "terminal": {
            "node_id": "9.0",
            "outcome": "wait",
            "label": "等待"
          },
          "next_bar_prediction": {
            "direction": null,
            "probabilities": null,
            "reasoning": "disabled",
            "unpredictable": true
          },
          "next_cycle_prediction": {
            "cycle": null,
            "direction": null,
            "probabilities": null,
            "reasoning": "disabled",
            "unpredictable": true
          }
        }
        """
    }

    private var tempDirs: [URL] = []

    override func tearDown() {
        for dir in tempDirs {
            try? FileManager.default.removeItem(at: dir)
        }
        tempDirs.removeAll()
        super.tearDown()
    }

    private func tempTraceDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("fa-trace-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        tempDirs.append(dir)
        return dir
    }

    private func makeOrchestrator(client: ScriptedLLMClient) throws -> TwoStageOrchestrator {
        TwoStageOrchestrator(client: client, traceDirectory: try tempTraceDir())
    }

    private func readTrace(_ url: URL?) throws -> JSONValue {
        let path = try XCTUnwrap(url)
        let text = try String(contentsOf: path, encoding: .utf8)
        return try JSONValue.parse(text)
    }

    func testTrackingTokenBudgetBlocksModelCallWhenPromptCannotFit() async throws {
        let llm = ScriptedLLMClient(replies: [
            .init(content: stage1JSON(gateResult: "wait"))
        ])
        let orchestrator = try makeOrchestrator(client: llm)
        let outcome = await orchestrator.submit(
            snapshot: makeSnapshot(),
            settings: makeSettings(),
            cancel: CancelToken(),
            callbacks: StreamCallbacks(),
            tokenBudgetLimit: 1
        )

        XCTAssertEqual(outcome.terminalStatus, .failed)
        XCTAssertEqual(llm.callCount, 0)
        XCTAssertEqual(outcome.usage.totalTokens, 0)
        XCTAssertTrue(outcome.errorMessage?.contains("Token 预算不足") == true)
        let trace = try readTrace(outcome.recordURL)
        XCTAssertEqual(trace["run"]["terminal_status"].stringValue, "failed")
    }

    // MARK: - Success (gate short-circuit)

    func testSuccessfulRunCreatesImmutableTraceWithSchemaAndIdentity() async throws {
        let secret = "sk-test-secret-key-ABCDEFG12345"
        let llm = ScriptedLLMClient(replies: [
            .init(content: stage1JSON(gateResult: "wait"), reasoning: "I am thinking about the range.")
        ])
        let orchestrator = try makeOrchestrator(client: llm)
        let snapshot = makeSnapshot()
        let settings = makeSettings(apiKey: secret)
        let cancel = CancelToken()
        var events: [OrchestratorEvent] = []
        var reasoningTokens = 0
        let callbacks = StreamCallbacks(
            onEvent: { events.append($0) },
            onReasoningToken: { _, _ in reasoningTokens += 1 },
            onContentToken: { _, _ in }
        )

        let runA = AnalysisRunID()
        let outcome = await orchestrator.submit(
            snapshot: snapshot,
            settings: settings,
            cancel: cancel,
            callbacks: callbacks,
            runID: runA
        )

        XCTAssertEqual(outcome.terminalStatus, .succeeded)
        XCTAssertNil(outcome.errorMessage)
        XCTAssertEqual(outcome.runID, runA)
        XCTAssertTrue(outcome.gateShortcircuited)
        XCTAssertNotNil(outcome.stage1)
        XCTAssertNotNil(outcome.stage2)
        XCTAssertGreaterThan(reasoningTokens, 0)

        // Events include run identity
        XCTAssertTrue(events.contains {
            if case .runCreated(let id) = $0 { return id == runA }
            return false
        })

        let doc = try readTrace(outcome.recordURL)
        XCTAssertEqual(doc["trace_schema_version"].stringValue, TraceSchemaVersion.current)
        XCTAssertEqual(doc["run"]["run_id"].stringValue, runA.value)
        XCTAssertEqual(doc["run"]["terminal_status"].stringValue, "succeeded")
        XCTAssertEqual(doc["run"]["model"].stringValue, "fake-model")
        XCTAssertEqual(
            doc["analysis_snapshot"]["series"]["source_symbol"].stringValue,
            "BTCUSDT"
        )
        XCTAssertEqual(
            doc["analysis_snapshot"]["provenance"]["provider_trust_tier"].stringValue,
            "official"
        )
        // Exact closed bars, no raw provider archive keys
        let bars = try XCTUnwrap(doc["analysis_snapshot"]["closed_bars"].arrayValue)
        XCTAssertEqual(bars.count, snapshot.closedBars.count)
        XCTAssertNil(doc["analysis_snapshot"]["raw_provider_response"].objectValue)
        XCTAssertNil(doc["analysis_snapshot"]["response_hash"].stringValue)
        XCTAssertNil(doc["raw_market_response"].objectValue)

        // Integrity metadata present
        let hash = try XCTUnwrap(doc["integrity"]["content_sha256"].stringValue)
        XCTAssertEqual(hash.count, 64)

        // Program override for gate short-circuit recorded
        let overrides = try XCTUnwrap(doc["program_overrides"].arrayValue)
        XCTAssertTrue(overrides.contains { $0["kind"].stringValue == "stage1_gate_short_circuit" })

        // File is plain readable JSON (not encrypted blob)
        let path = try XCTUnwrap(outcome.recordURL)
        let fileText = try String(contentsOf: path, encoding: .utf8)
        XCTAssertTrue(fileText.contains("trace_schema_version"))
        XCTAssertFalse(fileText.contains(secret), "API key must be redacted from trace file")
    }

    // MARK: - Two unique runs never overwrite

    func testTwoSubmissionsProduceDistinctImmutableRuns() async throws {
        let llm = ScriptedLLMClient(replies: [
            .init(content: stage1JSON(gateResult: "wait")),
            .init(content: stage1JSON(gateResult: "wait")),
        ])
        let orchestrator = try makeOrchestrator(client: llm)
        let snapshot = makeSnapshot()
        let settings = makeSettings()
        let cancel = CancelToken()

        let id1 = AnalysisRunID("aaaaaaaa-1111-1111-1111-111111111111")
        let id2 = AnalysisRunID("bbbbbbbb-2222-2222-2222-222222222222")
        let o1 = await orchestrator.submit(
            snapshot: snapshot, settings: settings, cancel: cancel,
            callbacks: StreamCallbacks(), runID: id1
        )
        let o2 = await orchestrator.submit(
            snapshot: snapshot, settings: settings, cancel: cancel,
            callbacks: StreamCallbacks(), runID: id2
        )

        XCTAssertEqual(o1.terminalStatus, .succeeded)
        XCTAssertEqual(o2.terminalStatus, .succeeded)
        XCTAssertNotEqual(o1.runID, o2.runID)
        let u1 = try XCTUnwrap(o1.recordURL)
        let u2 = try XCTUnwrap(o2.recordURL)
        XCTAssertNotEqual(u1.path, u2.path)
        XCTAssertTrue(FileManager.default.fileExists(atPath: u1.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: u2.path))

        let d1 = try readTrace(u1)
        let d2 = try readTrace(u2)
        XCTAssertEqual(d1["run"]["run_id"].stringValue, id1.value)
        XCTAssertEqual(d2["run"]["run_id"].stringValue, id2.value)
        // First file unchanged after second run
        XCTAssertEqual(d1["run"]["terminal_status"].stringValue, "succeeded")
    }

    // MARK: - Format / validation failure

    func testFormatFailureEndsAsFailedWithoutPlan() async throws {
        var settings = makeSettings()
        settings.validation.retryEnabled = false
        let llm = ScriptedLLMClient(replies: [
            .init(content: "this is not json at all")
        ])
        let orchestrator = try makeOrchestrator(client: llm)
        let outcome = await orchestrator.submit(
            snapshot: makeSnapshot(),
            settings: settings,
            cancel: CancelToken(),
            callbacks: StreamCallbacks()
        )

        XCTAssertEqual(outcome.terminalStatus, .failed)
        XCTAssertNotNil(outcome.errorMessage)
        XCTAssertNil(outcome.stage2)
        // Partial conclusions must not look like success
        XCTAssertNotEqual(outcome.terminalStatus, .succeeded)

        let doc = try readTrace(outcome.recordURL)
        XCTAssertEqual(doc["run"]["terminal_status"].stringValue, "failed")
        XCTAssertEqual(doc["exception"]["type"].stringValue, "validation_error")
        let attempts = try XCTUnwrap(doc["stages"]["stage1"]["attempts"].arrayValue)
        XCTAssertFalse(attempts.isEmpty)
        XCTAssertEqual(attempts[0]["validation"]["passed"].boolValue, false)
    }

    // MARK: - Cancel

    func testCancelEndsAsCancelledAndDoesNotShowAsSucceeded() async throws {
        let llm = ScriptedLLMClient(replies: [
            .init(content: "", error: .cancelled)
        ])
        let orchestrator = try makeOrchestrator(client: llm)
        let cancel = CancelToken()
        cancel.cancel()
        var sawCancelled = false
        let callbacks = StreamCallbacks(onEvent: { ev in
            if case .cancelled = ev { sawCancelled = true }
        })
        let outcome = await orchestrator.submit(
            snapshot: makeSnapshot(),
            settings: makeSettings(),
            cancel: cancel,
            callbacks: callbacks
        )
        XCTAssertEqual(outcome.terminalStatus, .cancelled)
        XCTAssertEqual(outcome.errorMessage, "已取消")
        XCTAssertTrue(sawCancelled)
        XCTAssertNil(outcome.stage1)
        let doc = try readTrace(outcome.recordURL)
        XCTAssertEqual(doc["run"]["terminal_status"].stringValue, "cancelled")
    }

    // MARK: - Model network failure

    func testNetworkFailureEndsAsFailedWithTrace() async throws {
        let llm = ScriptedLLMClient(replies: [
            .init(content: "", error: .transport("connection reset by peer"))
        ])
        let orchestrator = try makeOrchestrator(client: llm)
        let outcome = await orchestrator.submit(
            snapshot: makeSnapshot(),
            settings: makeSettings(),
            cancel: CancelToken(),
            callbacks: StreamCallbacks()
        )
        XCTAssertEqual(outcome.terminalStatus, .failed)
        XCTAssertTrue(outcome.errorMessage?.contains("connection reset") == true)
        let doc = try readTrace(outcome.recordURL)
        XCTAssertEqual(doc["exception"]["type"].stringValue, "network_error")
        XCTAssertEqual(doc["run"]["terminal_status"].stringValue, "failed")
    }

    // MARK: - Reasoning present vs absent

    func testReasoningStreamPresentWhenProviderEmitsIt() async throws {
        let llm = ScriptedLLMClient(replies: [
            .init(content: stage1JSON(gateResult: "wait"), reasoning: "step-by-step diagnosis")
        ])
        var reasoning = ""
        let callbacks = StreamCallbacks(
            onReasoningToken: { _, tok in reasoning += tok },
            onContentToken: { _, _ in }
        )
        let outcome = await (try makeOrchestrator(client: llm)).submit(
            snapshot: makeSnapshot(),
            settings: makeSettings(),
            cancel: CancelToken(),
            callbacks: callbacks
        )
        XCTAssertEqual(outcome.terminalStatus, .succeeded)
        XCTAssertEqual(reasoning, "step-by-step diagnosis")
        let doc = try readTrace(outcome.recordURL)
        let attempts = try XCTUnwrap(doc["stages"]["stage1"]["attempts"].arrayValue)
        XCTAssertEqual(
            attempts[0]["raw_response"]["reasoning_content"].stringValue,
            "step-by-step diagnosis"
        )
    }

    func testNoFabricatedReasoningWhenProviderOmitsIt() async throws {
        let llm = ScriptedLLMClient(replies: [
            .init(content: stage1JSON(gateResult: "wait"), reasoning: "")
        ])
        var reasoningCalls = 0
        let callbacks = StreamCallbacks(
            onReasoningToken: { _, _ in reasoningCalls += 1 },
            onContentToken: { _, _ in }
        )
        let outcome = await (try makeOrchestrator(client: llm)).submit(
            snapshot: makeSnapshot(),
            settings: makeSettings(),
            cancel: CancelToken(),
            callbacks: callbacks
        )
        XCTAssertEqual(outcome.terminalStatus, .succeeded)
        XCTAssertEqual(reasoningCalls, 0, "must not fabricate reasoning tokens")
        let doc = try readTrace(outcome.recordURL)
        let attempts = try XCTUnwrap(doc["stages"]["stage1"]["attempts"].arrayValue)
        XCTAssertEqual(attempts[0]["raw_response"]["reasoning_content"].stringValue, "")
    }

    // MARK: - Secret redaction

    func testSecretsRedactedFromTraceFile() async throws {
        let secret = "sk-super-secret-TOKEN-999xyz"
        // Embed secret in model content so redaction is observable beyond empty api_key field.
        let poisoned = stage1JSON(gateResult: "wait")
            .replacingOccurrences(of: "higher timeframe neutral", with: "key=\(secret)")
        let llm = ScriptedLLMClient(replies: [
            .init(content: poisoned, reasoning: "Authorization: Bearer \(secret)")
        ])
        let outcome = await (try makeOrchestrator(client: llm)).submit(
            snapshot: makeSnapshot(),
            settings: makeSettings(apiKey: secret),
            cancel: CancelToken(),
            callbacks: StreamCallbacks()
        )
        let path = try XCTUnwrap(outcome.recordURL)
        let text = try String(contentsOf: path, encoding: .utf8)
        XCTAssertFalse(text.contains(secret))
        XCTAssertTrue(text.contains("***REDACTED***") || text.contains("****"))
        // Ensure we did not store a plaintext api_key field value
        let doc = try JSONValue.parse(text)
        let storedKey = doc["meta"]["ai_provider"]["api_key"].stringValue ?? ""
        XCTAssertFalse(storedKey.contains("sk-super-secret"))
    }

    // MARK: - Full two-stage success path

    func testFullTwoStageSuccessRecordsBothStagesAndPrompts() async throws {
        let llm = ScriptedLLMClient(replies: [
            .init(content: stage1JSON(gateResult: "proceed"), reasoning: "s1 think"),
            .init(content: stage2JSONNoOrder(), reasoning: "s2 think"),
        ])
        let outcome = await (try makeOrchestrator(client: llm)).submit(
            snapshot: makeSnapshot(),
            settings: makeSettings(),
            cancel: CancelToken(),
            callbacks: StreamCallbacks()
        )
        XCTAssertEqual(outcome.terminalStatus, .succeeded)
        XCTAssertFalse(outcome.gateShortcircuited)
        XCTAssertNotNil(outcome.stage1)
        XCTAssertNotNil(outcome.stage2)

        let doc = try readTrace(outcome.recordURL)
        let s1Msgs = try XCTUnwrap(doc["stages"]["stage1"]["messages"].arrayValue)
        let s2Msgs = try XCTUnwrap(doc["stages"]["stage2"]["messages"].arrayValue)
        XCTAssertFalse(s1Msgs.isEmpty, "actual prompts must be stored")
        XCTAssertFalse(s2Msgs.isEmpty, "stage2 prompts must be stored")
        XCTAssertEqual(doc["final_output"]["stage2_decision"]["decision"]["order_type"].stringValue, "不下单")
    }

    // MARK: - Identity line helper

    func testIdentityLineIncludesRunSeriesSnapshotModel() {
        let snap = makeSnapshot()
        let id = AnalysisRunID("cccccccc-3333-3333-3333-333333333333")
        let line = AnalysisRunIdentityLine.make(
            runID: id, snapshot: snap, model: "fake-model", terminalStatus: .succeeded
        )
        XCTAssertTrue(line.contains(id.shortPrefix))
        XCTAssertTrue(line.contains("BTCUSDT"))
        XCTAssertTrue(line.contains("15m"))
        XCTAssertTrue(line.contains("fake-model"))
        XCTAssertTrue(line.contains("succeeded"))
        XCTAssertTrue(line.contains("Official"))
    }

    // MARK: - Writer path uniqueness + redaction utility

    func testTraceWriterNeverEncryptsAndUsesUniqueBasenames() throws {
        let dir = try tempTraceDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let snap = makeSnapshot()
        let run1 = AnalysisRun(
            id: AnalysisRunID("dddddddd-4444-4444-4444-444444444444"),
            snapshot: snap,
            modelID: "m",
            baseURL: "https://x",
            decisionStance: "balanced",
            startedAtUTC: Date()
        )
        var r1 = run1
        r1.finish(.succeeded)
        var b1 = AnalysisTraceBuilder(run: r1)
        b1.stage1Normalized = .object(["ok": .bool(true)])

        let run2 = AnalysisRun(
            id: AnalysisRunID("eeeeeeee-5555-5555-5555-555555555555"),
            snapshot: snap,
            modelID: "m",
            baseURL: "https://x",
            decisionStance: "balanced",
            startedAtUTC: Date()
        )
        var r2 = run2
        r2.finish(.failed)
        var b2 = AnalysisTraceBuilder(run: r2)

        let writer = AnalysisTraceWriter(directory: dir, secrets: ["secret-xyz"])
        let u1 = try XCTUnwrap(writer.write(builder: b1))
        let u2 = try XCTUnwrap(writer.write(builder: b2))
        XCTAssertNotEqual(u1.lastPathComponent, u2.lastPathComponent)
        XCTAssertTrue(u1.lastPathComponent.contains("dddddddd") || u1.lastPathComponent.contains(run1.id.shortPrefix))
        let text = try String(contentsOf: u1, encoding: .utf8)
        XCTAssertTrue(text.hasPrefix("{") || text.contains("trace_schema_version"))
    }

    func testRedactionUtilityMasksBearerAndApiKeyAssignments() {
        let secret = "abc123SECRET"
        let raw = """
        Authorization: Bearer \(secret)
        api_key: "\(secret)"
        plain \(secret) tail
        """
        let out = AnalysisTraceRedaction.sanitize(raw, secrets: [secret])
        XCTAssertFalse(out.contains(secret))
        XCTAssertTrue(out.contains("***REDACTED***") || out.contains("****"))
    }
}
