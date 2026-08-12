import CryptoKit
import Foundation

// MARK: - Snapshot identity (for Follow-up / Alternative-Model grounding)

/// Stable identity of one Analysis Snapshot used to prove Follow-up Event grounding
/// and Alternative-Model Run reuse without holding every bar twice.
struct AnalysisSnapshotIdentity: Hashable, Sendable, Codable, Equatable {
    /// Market Series identity key (provider|venue|symbol|tf|policy|…).
    let seriesIdentityKey: String
    /// Canonical open time of K1 (latest closed bar), UTC epoch milliseconds.
    let k1OpenTimeUTCMs: Double
    /// Closed-bar count supplied to the model.
    let closedBarCount: Int
    /// SHA-256 hex of ordered closed-bar open times + OHLC (detects silent bar replacement).
    let barsFingerprint: String

    init(seriesIdentityKey: String, k1OpenTimeUTCMs: Double, closedBarCount: Int, barsFingerprint: String) {
        self.seriesIdentityKey = seriesIdentityKey
        self.k1OpenTimeUTCMs = k1OpenTimeUTCMs
        self.closedBarCount = closedBarCount
        self.barsFingerprint = barsFingerprint
    }

    init(snapshot: AnalysisSnapshot) {
        seriesIdentityKey = snapshot.series.identityKey
        k1OpenTimeUTCMs = snapshot.k1OpenTimeUTCMs
        closedBarCount = snapshot.closedBars.count
        barsFingerprint = Self.fingerprint(bars: snapshot.closedBars)
    }

    /// True when both identities name the exact same frozen market evidence.
    func matches(_ other: AnalysisSnapshotIdentity) -> Bool {
        seriesIdentityKey == other.seriesIdentityKey
            && abs(k1OpenTimeUTCMs - other.k1OpenTimeUTCMs) < 0.5
            && closedBarCount == other.closedBarCount
            && barsFingerprint == other.barsFingerprint
    }

    static func fingerprint(bars: [KlineBar]) -> String {
        var parts: [String] = []
        parts.reserveCapacity(bars.count)
        for b in bars {
            parts.append(
                "\(Int(b.tsOpen)):\(b.open):\(b.high):\(b.low):\(b.close):\(b.volume):\(b.closed ? 1 : 0)"
            )
        }
        let payload = parts.joined(separator: "|")
        let digest = SHA256.hash(data: Data(payload.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - Strategy Version (ADR-0018, ADR-0034)

/// Exact combination of model, prompts, and material program rules that owns calibration.
/// Model name alone is never a Strategy Version.
struct StrategyVersion: Hashable, Sendable, Codable, Equatable {
    let modelID: String
    let baseURL: String
    let decisionStance: String
    /// Content hash / label of the prompt bundle used for this run.
    let promptBundleHash: String
    /// Version of material normalization + safety-gate rules.
    let materialRulesVersion: String
    /// Replay-policy version used by deterministic plan evaluation.
    let replayPolicyVersion: String

    /// Stable machine identity for cohort separation and Alternative-Model linkage.
    var identityKey: String {
        [
            modelID,
            baseURL,
            decisionStance,
            promptBundleHash,
            materialRulesVersion,
            replayPolicyVersion,
        ].joined(separator: "|")
    }

    var displaySummary: String {
        "\(modelID) · stance \(decisionStance) · prompts \(String(promptBundleHash.prefix(8)))"
    }

    /// Build from current AppSettings with declared program rule versions.
    static func from(
        settings: AppSettings,
        promptBundleHash: String? = nil,
        materialRulesVersion: String = ProgramRuleVersions.materialRules,
        replayPolicyVersion: String = ProgramRuleVersions.replayPolicy
    ) -> StrategyVersion {
        StrategyVersion(
            modelID: settings.provider.model,
            baseURL: settings.provider.baseURL,
            decisionStance: settings.general.decisionStance.rawValue,
            promptBundleHash: promptBundleHash ?? PromptBundleIdentity.composedHash(settings: settings),
            materialRulesVersion: materialRulesVersion,
            replayPolicyVersion: replayPolicyVersion
        )
    }
}

/// Declared program rule versions that participate in Strategy Version identity.
enum ProgramRuleVersions {
    static let materialRules = "material-rules-v1"
    /// Replay policy is part of Strategy Version so replay evidence never crosses policy versions.
    static let replayPolicy = ReplayPolicyVersion.current.rawValue
}

/// Stable label for the shipped prompt bundle (content-addressed when resources change).
enum PromptBundleIdentity {
    /// SHA-256 over every shipped prompt path and byte, in stable path order.
    /// A prompt edit therefore creates a new Strategy Version cohort automatically.
    static let currentHash: String = {
        var hasher = SHA256()
        let fileManager = FileManager.default
        let directories = ["prompts", "prompts_internal"]

        for directory in directories {
            hasher.update(data: Data("dir:\(directory)\n".utf8))
            guard let root = FinanceAgentResourceBundle.current.resourceURL?.appendingPathComponent(directory),
                  let enumerator = fileManager.enumerator(
                    at: root,
                    includingPropertiesForKeys: [.isRegularFileKey],
                    options: [.skipsHiddenFiles]
                  ) else { continue }

            let files = enumerator.compactMap { $0 as? URL }.filter { url in
                (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
            }.sorted { $0.path < $1.path }

            for url in files {
                let relativePath = String(url.path.dropFirst(root.path.count))
                hasher.update(data: Data("file:\(directory)\(relativePath)\n".utf8))
                if let data = try? Data(contentsOf: url) {
                    hasher.update(data: data)
                } else {
                    hasher.update(data: Data("unreadable\n".utf8))
                }
            }
        }

        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }()

    /// Hash the shipped prompt bytes together with every runtime switch that materially
    /// changes prompt composition. Distinct compositions must never share a calibration cohort.
    static func composedHash(settings: AppSettings) -> String {
        let composition = [
            "resources=\(currentHash)",
            "stage1_pattern_briefs=\(settings.prompt.stage1InjectPatternBriefs)",
            "stage2_full_library=\(settings.prompt.stage2LoadFullStrategyLibrary)",
            "next_bar_prediction=\(settings.general.enableNextBarPrediction)",
        ].joined(separator: "|")
        let digest = SHA256.hash(data: Data(composition.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - Run relationship kinds

/// How a new Analysis Run relates to a prior run (never merges results).
enum AnalysisRunRelationshipKind: String, Sendable, Codable, Equatable {
    /// Fresh closed-bar snapshot; may link parent for comparison.
    case reanalysis
    /// Same Analysis Snapshot, different Strategy Version (explicit user choice / recovery).
    case alternativeModel = "alternative_model"
}

/// Immutable link recorded on a child Analysis Run.
struct AnalysisRunLink: Sendable, Codable, Equatable {
    let kind: AnalysisRunRelationshipKind
    let parentRunID: AnalysisRunID
    /// Snapshot identity of the parent (for reanalysis: old; for alternative-model: shared).
    let parentSnapshotIdentity: AnalysisSnapshotIdentity
    /// Child snapshot identity (reanalysis: new; alternative-model: must match parent).
    let childSnapshotIdentity: AnalysisSnapshotIdentity
    let parentStrategyVersion: StrategyVersion
    let childStrategyVersion: StrategyVersion
}

// MARK: - Follow-up Event (ADR-0005, ADR-0006)

/// Immutable user question + model response grounded in one Analysis Run's original snapshot.
struct FollowUpEvent: Sendable, Codable, Equatable {
    let id: String
    let sourceRunID: AnalysisRunID
    /// Frozen snapshot identity of the source Analysis Run (never refreshed).
    let snapshotIdentity: AnalysisSnapshotIdentity
    let turnNumber: Int
    let userText: String
    let assistantText: String
    let reasoningText: String?
    let createdAtUTC: Date
    let cancelled: Bool
    let usage: FollowUpUsage

    struct FollowUpUsage: Sendable, Codable, Equatable {
        var promptTokens: Int
        var cachedPromptTokens: Int
        var completionTokens: Int
        var totalTokens: Int

        init(from usage: AIUsage = AIUsage()) {
            promptTokens = usage.promptTokens
            cachedPromptTokens = usage.cachedPromptTokens
            completionTokens = usage.completionTokens
            totalTokens = usage.totalTokens
        }

        init(
            promptTokens: Int = 0,
            cachedPromptTokens: Int = 0,
            completionTokens: Int = 0,
            totalTokens: Int = 0
        ) {
            self.promptTokens = promptTokens
            self.cachedPromptTokens = cachedPromptTokens
            self.completionTokens = completionTokens
            self.totalTokens = totalTokens
        }
    }
}

// MARK: - Run relationship service (domain API)

enum RunRelationshipError: Error, Equatable, LocalizedError {
    case snapshotMismatch(expected: AnalysisSnapshotIdentity, got: AnalysisSnapshotIdentity)
    case reanalysisRequiresNewSnapshot
    case alternativeModelRequiresSameSnapshot
    case alternativeModelRequiresDifferentStrategy
    case modelFailoverForbidden
    case parentRunMissing
    case emptyUserText

    var errorDescription: String? {
        switch self {
        case .snapshotMismatch:
            return "Follow-up Event 必须使用源 Analysis Run 的原始 Analysis Snapshot，禁止刷新 K 线。"
        case .reanalysisRequiresNewSnapshot:
            return "Reanalysis Run 必须使用新的最新收盘快照，不能复用旧快照。"
        case .alternativeModelRequiresSameSnapshot:
            return "Alternative-Model Run 必须复用原 Analysis Snapshot。"
        case .alternativeModelRequiresDifferentStrategy:
            return "Alternative-Model Run 需要不同的 Strategy Version（不同模型或材料规则）。"
        case .modelFailoverForbidden:
            return "一个 Analysis Run 内禁止自动故障切换模型；请创建独立的 Alternative-Model Run。"
        case .parentRunMissing:
            return "缺少父 Analysis Run，无法建立运行关系。"
        case .emptyUserText:
            return "追问内容不能为空。"
        }
    }
}

/// Domain service: creates linked Follow-up Events / Reanalysis / Alternative-Model runs
/// with immutable snapshot identity checks. No UI; pure rules.
enum RunRelationshipService {

    // MARK: Follow-up Event

    /// Create a Follow-up Event grounded only in the source run's original snapshot.
    /// Rejects any attempt to attach a different (refreshed) snapshot.
    static func makeFollowUpEvent(
        sourceRunID: AnalysisRunID,
        sourceSnapshot: AnalysisSnapshot,
        proposedSnapshot: AnalysisSnapshot,
        turnNumber: Int,
        userText: String,
        assistantText: String = "",
        reasoningText: String? = nil,
        usage: AIUsage = AIUsage(),
        cancelled: Bool = false,
        now: Date = Date(),
        id: String = UUID().uuidString.lowercased()
    ) throws -> FollowUpEvent {
        let trimmed = userText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw RunRelationshipError.emptyUserText }

        let sourceID = AnalysisSnapshotIdentity(snapshot: sourceSnapshot)
        let proposedID = AnalysisSnapshotIdentity(snapshot: proposedSnapshot)
        guard sourceID.matches(proposedID) else {
            throw RunRelationshipError.snapshotMismatch(expected: sourceID, got: proposedID)
        }

        return FollowUpEvent(
            id: id,
            sourceRunID: sourceRunID,
            snapshotIdentity: sourceID,
            turnNumber: turnNumber,
            userText: trimmed,
            assistantText: assistantText,
            reasoningText: reasoningText,
            createdAtUTC: now,
            cancelled: cancelled,
            usage: FollowUpEvent.FollowUpUsage(from: usage)
        )
    }

    /// Convenience: ground follow-up solely on the source snapshot (no refresh path).
    static func makeFollowUpEventOnSourceSnapshot(
        sourceRunID: AnalysisRunID,
        sourceSnapshot: AnalysisSnapshot,
        turnNumber: Int,
        userText: String,
        assistantText: String = "",
        reasoningText: String? = nil,
        usage: AIUsage = AIUsage(),
        cancelled: Bool = false,
        now: Date = Date(),
        id: String = UUID().uuidString.lowercased()
    ) throws -> FollowUpEvent {
        try makeFollowUpEvent(
            sourceRunID: sourceRunID,
            sourceSnapshot: sourceSnapshot,
            proposedSnapshot: sourceSnapshot,
            turnNumber: turnNumber,
            userText: userText,
            assistantText: assistantText,
            reasoningText: reasoningText,
            usage: usage,
            cancelled: cancelled,
            now: now,
            id: id
        )
    }

    // MARK: Reanalysis Run

    /// Create a Reanalysis Run from a *new* closed-bar snapshot, linked to the prior run.
    static func makeReanalysisRun(
        parent: AnalysisRun,
        parentStrategy: StrategyVersion,
        newSnapshot: AnalysisSnapshot,
        childStrategy: StrategyVersion,
        runID: AnalysisRunID = AnalysisRunID(),
        startedAtUTC: Date = Date()
    ) throws -> (run: AnalysisRun, link: AnalysisRunLink) {
        let parentSnapID = AnalysisSnapshotIdentity(snapshot: parent.snapshot)
        let childSnapID = AnalysisSnapshotIdentity(snapshot: newSnapshot)
        // Reanalysis must incorporate newly closed bars (different snapshot identity).
        guard !parentSnapID.matches(childSnapID) else {
            throw RunRelationshipError.reanalysisRequiresNewSnapshot
        }

        let run = AnalysisRun(
            id: runID,
            snapshot: newSnapshot,
            modelID: childStrategy.modelID,
            baseURL: childStrategy.baseURL,
            decisionStance: childStrategy.decisionStance,
            startedAtUTC: startedAtUTC
        )
        let link = AnalysisRunLink(
            kind: .reanalysis,
            parentRunID: parent.id,
            parentSnapshotIdentity: parentSnapID,
            childSnapshotIdentity: childSnapID,
            parentStrategyVersion: parentStrategy,
            childStrategyVersion: childStrategy
        )
        return (run, link)
    }

    // MARK: Alternative-Model Run

    /// Create an Alternative-Model Run reusing the parent's snapshot under a different Strategy Version.
    static func makeAlternativeModelRun(
        parent: AnalysisRun,
        parentStrategy: StrategyVersion,
        childStrategy: StrategyVersion,
        runID: AnalysisRunID = AnalysisRunID(),
        startedAtUTC: Date = Date()
    ) throws -> (run: AnalysisRun, link: AnalysisRunLink) {
        guard parentStrategy.identityKey != childStrategy.identityKey else {
            throw RunRelationshipError.alternativeModelRequiresDifferentStrategy
        }

        let snapID = AnalysisSnapshotIdentity(snapshot: parent.snapshot)
        // Explicit reuse of the same Analysis Snapshot object (bars never refreshed).
        let run = AnalysisRun(
            id: runID,
            snapshot: parent.snapshot,
            modelID: childStrategy.modelID,
            baseURL: childStrategy.baseURL,
            decisionStance: childStrategy.decisionStance,
            startedAtUTC: startedAtUTC
        )
        let link = AnalysisRunLink(
            kind: .alternativeModel,
            parentRunID: parent.id,
            parentSnapshotIdentity: snapID,
            childSnapshotIdentity: snapID,
            parentStrategyVersion: parentStrategy,
            childStrategyVersion: childStrategy
        )
        return (run, link)
    }

    // MARK: No mid-run model failover (ADR-0034)

    /// Reject any attempt to switch models inside an in-flight Analysis Run.
    /// Recovery path is always a separate Alternative-Model Run.
    static func assertNoModelFailover(
        activeRun: AnalysisRun,
        activeStrategy: StrategyVersion,
        proposedStrategy: StrategyVersion
    ) throws {
        guard !activeRun.isTerminal else { return }
        if activeStrategy.identityKey != proposedStrategy.identityKey {
            throw RunRelationshipError.modelFailoverForbidden
        }
        if activeRun.modelID != proposedStrategy.modelID
            || activeRun.baseURL != proposedStrategy.baseURL {
            throw RunRelationshipError.modelFailoverForbidden
        }
    }

    /// Classify a user-initiated submission relative to an optional prior completed run.
    static func classifySubmission(
        priorRun: AnalysisRun?,
        priorStrategy: StrategyVersion?,
        newSnapshot: AnalysisSnapshot,
        newStrategy: StrategyVersion
    ) -> AnalysisRunRelationshipKind? {
        guard let priorRun, let priorStrategy else { return nil }
        let priorID = AnalysisSnapshotIdentity(snapshot: priorRun.snapshot)
        let newID = AnalysisSnapshotIdentity(snapshot: newSnapshot)
        if priorID.matches(newID) {
            if priorStrategy.identityKey != newStrategy.identityKey {
                return .alternativeModel
            }
            // Same snapshot + same strategy: still a new Analysis Run identity,
            // but not a special relationship (user re-ran without market/model change).
            return nil
        }
        return .reanalysis
    }
}

// MARK: - Durable run archive (preserves evidence across reanalysis and restart)

/// Retains completed Analysis Runs, links, and Follow-up Events so reanalysis never erases history.
struct AnalysisRunArchive: Sendable, Equatable {
    struct Entry: Sendable, Equatable {
        var run: AnalysisRun
        var strategyVersion: StrategyVersion
        var link: AnalysisRunLink?
        var followUpEvents: [FollowUpEvent]
        /// Optional sealed stage outputs for Model Comparison (already-produced JSON).
        var stage1Diagnosis: JSONValue?
        var stage2Decision: JSONValue?
        var recordURL: URL?
    }

    private(set) var entries: [Entry] = []

    var count: Int { entries.count }

    mutating func append(_ entry: Entry) {
        entries.append(entry)
    }

    /// Append a Follow-up Event to its source run without mutating the run itself.
    mutating func appendFollowUp(_ event: FollowUpEvent) -> Bool {
        guard let idx = entries.firstIndex(where: { $0.run.id == event.sourceRunID }) else {
            return false
        }
        entries[idx].followUpEvents.append(event)
        return true
    }

    func entry(for runID: AnalysisRunID) -> Entry? {
        entries.first { $0.run.id == runID }
    }

    /// All follow-ups across all archived runs (history evidence).
    var allFollowUpEvents: [FollowUpEvent] {
        entries.flatMap(\.followUpEvents)
    }
}

/// JSON persistence for run relationships and comparison inputs. Stage outputs are stored as
/// canonical JSON strings so the flexible `JSONValue` domain type need not acquire a second
/// serialization format. Writes are atomic; a malformed archive is ignored rather than partly
/// restoring an evidence graph.
enum AnalysisRunArchiveStore {
    private static let schemaVersion = "analysis-run-archive-v1"

    private struct Document: Codable {
        var schemaVersion: String
        var entries: [Entry]
    }

    private struct Entry: Codable {
        var run: AnalysisRun
        var strategyVersion: StrategyVersion
        var link: AnalysisRunLink?
        var followUpEvents: [FollowUpEvent]
        var stage1DiagnosisJSON: String?
        var stage2DecisionJSON: String?
        var recordPath: String?

        init(_ source: AnalysisRunArchive.Entry) {
            run = source.run
            strategyVersion = source.strategyVersion
            link = source.link
            followUpEvents = source.followUpEvents
            stage1DiagnosisJSON = source.stage1Diagnosis?.serialized()
            stage2DecisionJSON = source.stage2Decision?.serialized()
            recordPath = source.recordURL?.path
        }

        func restored() -> AnalysisRunArchive.Entry {
            AnalysisRunArchive.Entry(
                run: run,
                strategyVersion: strategyVersion,
                link: link,
                followUpEvents: followUpEvents,
                stage1Diagnosis: stage1DiagnosisJSON.flatMap { try? JSONValue.parse($0) },
                stage2Decision: stage2DecisionJSON.flatMap { try? JSONValue.parse($0) },
                recordURL: recordPath.map { URL(fileURLWithPath: $0) }
            )
        }
    }

    static func load(from url: URL = AppPaths.runArchiveJSON) -> AnalysisRunArchive {
        guard let data = try? Data(contentsOf: url),
              let document = try? JSONDecoder().decode(Document.self, from: data),
              document.schemaVersion == schemaVersion else {
            return AnalysisRunArchive()
        }
        var archive = AnalysisRunArchive()
        for entry in document.entries {
            archive.append(entry.restored())
        }
        return archive
    }

    static func save(_ archive: AnalysisRunArchive, to url: URL = AppPaths.runArchiveJSON) {
        let document = Document(
            schemaVersion: schemaVersion,
            entries: archive.entries.map(Entry.init)
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(document) else { return }
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try? data.write(to: url, options: .atomic)
    }
}
