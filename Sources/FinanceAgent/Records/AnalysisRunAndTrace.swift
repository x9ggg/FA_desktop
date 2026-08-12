import CryptoKit
import Foundation

// MARK: - Analysis Run (ADR-0005)

/// Unique identity of one immutable Analysis Run submission.
struct AnalysisRunID: Hashable, Sendable, Codable, Equatable {
    let value: String

    init(_ value: String = UUID().uuidString.lowercased()) {
        self.value = value
    }

    /// Short prefix for status surfaces and filenames (not a separate identity).
    var shortPrefix: String {
        String(value.replacingOccurrences(of: "-", with: "").prefix(8))
    }
}

/// Terminal end state of an Analysis Run. Partial work is never promoted to succeeded.
enum AnalysisRunTerminalStatus: String, Sendable, Codable, Equatable {
    case succeeded
    case failed
    case cancelled

    var displayName: String {
        switch self {
        case .succeeded: return "succeeded"
        case .failed: return "failed"
        case .cancelled: return "cancelled"
        }
    }
}

/// Immutable execution initiated by one user submission (ADR-0005).
struct AnalysisRun: Sendable, Equatable, Codable {
    let id: AnalysisRunID
    /// Eligible Analysis Snapshot bound to this run (sole market input).
    let snapshot: AnalysisSnapshot
    let modelID: String
    let baseURL: String
    let decisionStance: String
    let startedAtUTC: Date
    var terminalStatus: AnalysisRunTerminalStatus?
    var endedAtUTC: Date?

    var isTerminal: Bool { terminalStatus != nil }

    mutating func finish(_ status: AnalysisRunTerminalStatus, at date: Date = Date()) {
        terminalStatus = status
        endedAtUTC = date
    }
}

// MARK: - Trace Schema (ADR-0011, ADR-0024, ADR-0025)

/// Immutable format identifier stored on every Analysis Trace File.
enum TraceSchemaVersion {
    /// First durable Analysis Trace schema for this product train.
    static let current = "analysis-trace-v1"
}

/// One model attempt inside a stage (validation + raw response).
struct TraceValidationAttempt: Sendable, Equatable {
    var attemptIndex: Int
    var stage: AnalysisStage
    var content: String
    var reasoningContent: String
    var validationPassed: Bool
    var validationInfo: String
    var category: String?
    var missingFields: [String]
    var invalidFields: [String]
}

/// Deterministic program correction recorded in the durable Analysis Trace.
struct TraceProgramOverride: Sendable, Equatable {
    var stage: String
    var kind: String
    var detail: String
}

// MARK: - Snapshot → JSON (minimal Snapshot Provenance, ADR-0053)

enum AnalysisTraceEncoding {
    static func barJSON(_ bar: KlineBar) -> JSONValue {
        .object([
            "seq": .number(Double(bar.seq)),
            "ts_open": .number(bar.tsOpen),
            "open": .number(bar.open),
            "high": .number(bar.high),
            "low": .number(bar.low),
            "close": .number(bar.close),
            "volume": .number(bar.volume),
            "closed": .bool(bar.closed),
        ])
    }

    static func seriesJSON(_ series: MarketSeries) -> JSONValue {
        var obj: [String: JSONValue] = [
            "provider_id": .string(series.instrument.providerID),
            "exchange_or_venue": .string(series.instrument.exchangeOrVenue),
            "source_symbol": .string(series.instrument.sourceSymbol),
            "timeframe": .string(series.timeframe),
            "session_key": .string(series.session.sessionKey),
            "iana_timezone": .string(series.session.ianaTimeZone),
            "price_adjustment_policy": .string(series.priceAdjustmentPolicy.rawValue),
            "identity_key": .string(series.identityKey),
        ]
        if let derivation = series.derivation {
            obj["derivation"] = .object([
                "source_timeframe": .string(derivation.sourceTimeframe),
                "rule_version": .string(derivation.ruleVersion),
            ])
        }
        return .object(obj)
    }

    static func provenanceJSON(_ p: SnapshotProvenance) -> JSONValue {
        var obj: [String: JSONValue] = [
            "provider_id": .string(p.providerID),
            "provider_trust_tier": .string(p.providerTrustTier.rawValue),
            "instrument": .object([
                "provider_id": .string(p.instrument.providerID),
                "exchange_or_venue": .string(p.instrument.exchangeOrVenue),
                "source_symbol": .string(p.instrument.sourceSymbol),
            ]),
            "timeframe": .string(p.timeframe),
            "price_adjustment_policy": .string(p.priceAdjustmentPolicy.rawValue),
            "request_time_utc": .string(iso8601UTC(p.requestTimeUTC)),
            "adapter_version": .string(p.adapterVersion),
        ]
        if let derivation = p.derivation {
            obj["derivation"] = .object([
                "source_timeframe": .string(derivation.sourceTimeframe),
                "rule_version": .string(derivation.ruleVersion),
            ])
        }
        // ADR-0058: optional capture delay / adjustment epoch; omit when unknown.
        if let delay = p.captureDelaySeconds {
            obj["capture_delay_seconds"] = .number(delay)
        }
        if let epoch = p.adjustmentEpochUTC {
            obj["adjustment_epoch_utc"] = .string(iso8601UTC(epoch))
        }
        return .object(obj)
    }

    static func snapshotJSON(_ snapshot: AnalysisSnapshot) -> JSONValue {
        .object([
            "series": seriesJSON(snapshot.series),
            "provenance": provenanceJSON(snapshot.provenance),
            "k1_open_time_utc_ms": .number(snapshot.k1OpenTimeUTCMs),
            // Exact normalized closed bars supplied to the model (no raw provider archive).
            "closed_bars": .array(snapshot.closedBars.map(barJSON)),
        ])
    }

    static func attemptJSON(_ a: TraceValidationAttempt) -> JSONValue {
        var obj: [String: JSONValue] = [
            "attempt_index": .number(Double(a.attemptIndex)),
            "stage": .string(a.stage.rawValue),
            "raw_response": .object([
                "content": .string(a.content),
                "reasoning_content": .string(a.reasoningContent),
            ]),
            "validation": .object([
                "passed": .bool(a.validationPassed),
                "info": .string(a.validationInfo),
            ]),
        ]
        if let category = a.category {
            if case .object(var v) = obj["validation"] {
                v["category"] = .string(category)
                obj["validation"] = .object(v)
            }
        }
        if !a.missingFields.isEmpty {
            if case .object(var v) = obj["validation"] {
                v["missing_fields"] = .array(a.missingFields.map { .string($0) })
                obj["validation"] = .object(v)
            }
        }
        if !a.invalidFields.isEmpty {
            if case .object(var v) = obj["validation"] {
                v["invalid_fields"] = .array(a.invalidFields.map { .string($0) })
                obj["validation"] = .object(v)
            }
        }
        return .object(obj)
    }

    static func overrideJSON(_ o: TraceProgramOverride) -> JSONValue {
        .object([
            "stage": .string(o.stage),
            "kind": .string(o.kind),
            "detail": .string(o.detail),
        ])
    }

    static func messageJSON(_ m: ChatMessage) -> JSONValue {
        m.asJSON
    }

    static func usageJSON(_ usage: AIUsage) -> JSONValue {
        .object([
            "prompt_tokens": .number(Double(usage.promptTokens)),
            "cached_prompt_tokens": .number(Double(usage.cachedPromptTokens)),
            "completion_tokens": .number(Double(usage.completionTokens)),
            "total_tokens": .number(Double(usage.totalTokens)),
        ])
    }

    static func iso8601UTC(_ date: Date) -> String {
        ISO8601DateFormatter.analysisTrace.string(from: date)
    }
}

private extension ISO8601DateFormatter {
    static let analysisTrace: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        f.timeZone = TimeZone(secondsFromGMT: 0)
        return f
    }()
}

// MARK: - Analysis Trace document builder

/// Builds a durable Analysis Trace document for one Analysis Run (ADR-0004, ADR-0011).
/// Live Reasoning Stream is progress-only; this document is the permanent evidence chain.
struct AnalysisTraceBuilder: Sendable {
    var run: AnalysisRun
    /// Exact Strategy Version used by this run, including Replay Policy Version.
    var strategyVersion: StrategyVersion?
    var stage1Messages: [ChatMessage] = []
    var stage2Messages: [ChatMessage] = []
    var stage1Attempts: [TraceValidationAttempt] = []
    var stage2Attempts: [TraceValidationAttempt] = []
    var programOverrides: [TraceProgramOverride] = []
    var stage1Normalized: JSONValue = .null
    var stage2Normalized: JSONValue = .null
    var strategyFiles: [String] = []
    var usage = AIUsage()
    var exception: JSONValue = .null
    /// Optional partial reason (not a second identity).
    var partialReason: String?

    mutating func appendOverride(stage: String, kind: String, detail: String) {
        programOverrides.append(TraceProgramOverride(stage: stage, kind: kind, detail: detail))
    }

    /// Assemble the Analysis Trace File body (without integrity hash).
    func documentWithoutIntegrity() -> JSONValue {
        let endedJSON: JSONValue
        if let ended = run.endedAtUTC {
            endedJSON = .string(AnalysisTraceEncoding.iso8601UTC(ended))
        } else {
            endedJSON = .null
        }
        var runObj: [String: JSONValue] = [
            "run_id": .string(run.id.value),
            "terminal_status": .string(run.terminalStatus?.rawValue ?? "running"),
            "started_at_utc": .string(AnalysisTraceEncoding.iso8601UTC(run.startedAtUTC)),
            "ended_at_utc": endedJSON,
            "model": .string(run.modelID),
            "base_url": .string(run.baseURL),
            "decision_stance": .string(run.decisionStance),
        ]
        if let partialReason {
            runObj["partial_reason"] = .string(partialReason)
        }
        if let strategyVersion {
            runObj["strategy_version"] = .object([
                "identity_key": .string(strategyVersion.identityKey),
                "model_id": .string(strategyVersion.modelID),
                "base_url": .string(strategyVersion.baseURL),
                "decision_stance": .string(strategyVersion.decisionStance),
                "prompt_bundle_hash": .string(strategyVersion.promptBundleHash),
                "material_rules_version": .string(strategyVersion.materialRulesVersion),
                "replay_policy_version": .string(strategyVersion.replayPolicyVersion),
            ])
        }

        return .object([
            "trace_schema_version": .string(TraceSchemaVersion.current),
            "run": .object(runObj),
            "analysis_snapshot": AnalysisTraceEncoding.snapshotJSON(run.snapshot),
            "stages": .object([
                "stage1": .object([
                    "messages": .array(stage1Messages.map(AnalysisTraceEncoding.messageJSON)),
                    "attempts": .array(stage1Attempts.map(AnalysisTraceEncoding.attemptJSON)),
                    "normalized_output": stage1Normalized,
                ]),
                "stage2": .object([
                    "messages": .array(stage2Messages.map(AnalysisTraceEncoding.messageJSON)),
                    "attempts": .array(stage2Attempts.map(AnalysisTraceEncoding.attemptJSON)),
                    "normalized_output": stage2Normalized,
                ]),
            ]),
            "program_overrides": .array(programOverrides.map(AnalysisTraceEncoding.overrideJSON)),
            "final_output": .object([
                "stage1_diagnosis": stage1Normalized,
                "stage2_decision": stage2Normalized,
                "strategy_files_used": .array(strategyFiles.map { .string($0) }),
            ]),
            "exception": exception,
            "usage_total": AnalysisTraceEncoding.usageJSON(usage),
            // Compatibility aliases retained for follow-up tooling / Finder inspection.
            "meta": .object([
                "run_id": .string(run.id.value),
                "trace_schema_version": .string(TraceSchemaVersion.current),
                "timestamp_local_iso": .string(TimeFormat.localISONow()),
                "timestamp_local_ms": .number(run.startedAtUTC.timeIntervalSince1970 * 1000),
                "symbol": .string(run.snapshot.series.instrument.displayLabel),
                "timeframe": .string(run.snapshot.series.timeframe),
                "bar_count": .number(Double(run.snapshot.closedBars.count)),
                "market_series_identity": .string(run.snapshot.series.identityKey),
                "provider_id": .string(run.snapshot.provenance.providerID),
                "provider_trust_tier": .string(run.snapshot.provenance.providerTrustTier.rawValue),
                "k1_open_time_utc_ms": .number(run.snapshot.k1OpenTimeUTCMs),
                "model": .string(run.modelID),
                "decision_stance": .string(run.decisionStance),
                // Never store raw API key — masked placeholder only if ever mirrored.
                "ai_provider": .object([
                    "model": .string(run.modelID),
                    "base_url": .string(run.baseURL),
                    "api_key": .string(""),
                    "thinking": .bool(false),
                    "reasoning_effort": .string(""),
                ]),
            ]),
            "kline_data": .array(run.snapshot.closedBars.map(AnalysisTraceEncoding.barJSON)),
            "stage1_messages": .array(stage1Messages.map(AnalysisTraceEncoding.messageJSON)),
            "stage1_response": stage1Attempts.last.map {
                .object([
                    "content": .string($0.content),
                    "reasoning_content": .string($0.reasoningContent),
                ])
            } ?? .null,
            "stage1_diagnosis": stage1Normalized,
            "stage2_messages": .array(stage2Messages.map(AnalysisTraceEncoding.messageJSON)),
            "stage2_response": stage2Attempts.last.map {
                .object([
                    "content": .string($0.content),
                    "reasoning_content": .string($0.reasoningContent),
                ])
            } ?? .null,
            "stage2_decision": stage2Normalized,
            "strategy_files_used": .array(strategyFiles.map { .string($0) }),
            "experience_loaded": .array([]),
            "htf_text": .string(""),
        ])
    }

    /// Document with integrity metadata (content SHA-256 of the body without integrity).
    func sealedDocument() -> JSONValue {
        var doc = documentWithoutIntegrity()
        let body = doc.serialized(pretty: false)
        let digest = SHA256.hash(data: Data(body.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        doc["integrity"] = .object([
            "content_sha256": .string(hex),
            "algorithm": .string("SHA-256"),
        ])
        return doc
    }
}

// MARK: - Redaction helpers

enum AnalysisTraceRedaction {
    /// Redact API keys, bearer tokens, and common auth headers before writing an Analysis Trace File.
    static func sanitize(_ text: String, secrets: [String]) -> String {
        var out = text
        for secret in secrets where !secret.isEmpty {
            out = out.replacingOccurrences(of: secret, with: MaskSecret.mask(secret))
        }
        // Authorization: Bearer <token>
        if let regex = try? NSRegularExpression(
            pattern: #"(?i)(authorization\s*[:=]\s*['\"]?bearer\s+)([^\s'\"\\]+)"#,
            options: []
        ) {
            let range = NSRange(out.startIndex..<out.endIndex, in: out)
            out = regex.stringByReplacingMatches(
                in: out, options: [], range: range, withTemplate: "$1***REDACTED***"
            )
        }
        // api_key / x-api-key style assignments with quoted values
        if let regex = try? NSRegularExpression(
            pattern: #"(?i)((?:api[_-]?key|x-api-key|access[_-]?token)\s*[:=]\s*['\"])([^'\"\\]+)(['\"])"#,
            options: []
        ) {
            let range = NSRange(out.startIndex..<out.endIndex, in: out)
            out = regex.stringByReplacingMatches(
                in: out, options: [], range: range, withTemplate: "$1***REDACTED***$3"
            )
        }
        return out
    }
}

// MARK: - Identity line (consistent across status / stream / decision / file)

enum AnalysisRunIdentityLine {
    /// User-visible identity shared by status bar, stream header, decision panel, and trace meta.
    static func make(
        runID: AnalysisRunID,
        snapshot: AnalysisSnapshot,
        model: String,
        terminalStatus: AnalysisRunTerminalStatus? = nil
    ) -> String {
        let series = snapshot.series.displaySummary
        let trust = snapshot.provenance.providerTrustTier.displayName
        let k1 = TimeFormat.epochTimeOnly(snapshot.k1OpenTimeUTCMs)
        let status = terminalStatus.map { " · \($0.displayName)" } ?? ""
        return "Run \(runID.shortPrefix) · \(series) · \(trust) · 快照 \(k1)（K1）· \(model)\(status)"
    }
}
