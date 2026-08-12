import AppKit
import SwiftUI

// MARK: - 辅助状态类型

enum StatusLevel: Equatable { case info, warn, error }

enum ConnectionState: Equatable {
    case disconnected, connecting, connected
}

enum AnalysisPhase: Equatable {
    case idle
    case waitingBarClose(Int) // 剩余秒
    case preparing
    case stage1
    case stage2
    case done
    case failed(String)

    var isRunning: Bool {
        switch self {
        case .waitingBarClose, .preparing, .stage1, .stage2: return true
        default: return false
        }
    }
}

enum SidebarTab: Int, CaseIterable, Identifiable {
    case stream, graph, decision, future, evaluation, raw, debug
    var id: Int { rawValue }
    var title: String {
        switch self {
        case .stream: return "实时"
        case .graph: return "决策树"
        case .decision: return "决策"
        case .future: return "未来走势"
        case .evaluation: return "评估"
        case .raw: return "原始"
        case .debug: return "调试"
        }
    }
}

enum FlowStepStatus: Equatable { case idle, active, done, error }

struct FlowStep: Identifiable, Equatable {
    let id: Int
    var name: String
    var status: FlowStepStatus
    var caption: String
}

struct SummaryMetrics: Equatable {
    var trend = "—"
    var currentCycle = "—"
    var nextCycle = "—"
    var support = "—"
    var resistance = "—"

    static let empty = SummaryMetrics()
}

// MARK: - 核心编排 ViewModel

@MainActor
final class WorkbenchViewModel: ObservableObject {
    static let timeframes = ["1m", "5m", "15m", "30m", "1h", "2h", "4h", "1d", "1w", "1M"]
    static let commonSymbols = [
        "XAUUSD", "XAGUSD", "EURUSD", "GBPUSD", "USDJPY",
        "BTCUSD", "ETHUSD", "US500", "NAS100", "USOIL",
    ]

    /// 我的品种（用户自定义，可增删；支持 `EXCHANGE:CODE`）
    var customSymbols: [String] { settings.general.customSymbols }

    func addCustomSymbol(_ raw: String) {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !s.isEmpty else { return }
        var next = settings
        guard !next.general.customSymbols.contains(s) else { return }
        next.general.customSymbols.append(s)
        updateSettings(next)
    }

    func removeCustomSymbol(_ s: String) {
        var next = settings
        next.general.customSymbols.removeAll { $0 == s }
        updateSettings(next)
    }

    /// 选中品种（下拉/我的品种点击）：写入输入框并立即应用
    func selectSymbol(_ s: String) {
        selectedSymbol = s
        startFetch()
    }
    static let defaultFlowSteps: [FlowStep] = [
        FlowStep(id: 0, name: "数据", status: .idle, caption: "等待连接"),
        FlowStep(id: 1, name: "快照", status: .idle, caption: "未获取"),
        FlowStep(id: 2, name: "诊断", status: .idle, caption: "等待阶段一"),
        FlowStep(id: 3, name: "决策", status: .idle, caption: "等待阶段二"),
        FlowStep(id: 4, name: "追问", status: .idle, caption: "等待完成"),
    ]

    // ── 设置 ──────────────────────────────────────────────────────────────
    @Published var settings: AppSettings

    // ── 数据态 ────────────────────────────────────────────────────────────
    @Published var connectionState: ConnectionState = .disconnected
    @Published var currentFrame: KlineFrame? // 图表当前显示帧
    @Published var liveFrame: KlineFrame? // 实时帧（含 forming）
    @Published var frozenFrame: KlineFrame? // 分析冻结帧
    @Published var isChartFrozen = false
    @Published var lastRefreshSecondsAgo: Int? // nil = 从未刷新
    @Published var probeStatus = ""
    /// 当前可用的已收盘棒数（空态与"数据不足"文案用真实数字）
    @Published private(set) var barsAvailClosed = 0
    /// 分析已耗时（mm:ss），由现成的 1s ticker 驱动，不新增定时器
    @Published private(set) var analysisElapsedText = ""
    private var analysisStartedAt: Date?
    /// In-run pause flag; Tracking Session is the durable authority (ADR-0033).
    private var keepAnalysisPausedByRetry = false
    /// Bounded Continuous Tracking lifecycle (default off; never auto-resumes after restart).
    private var trackingController = TrackingSessionController()
    /// Continuous UI line: runs / tokens / optional cost / next bar / pause reason.
    @Published private(set) var trackingStatusLine = "持续跟踪：关闭（默认）"
    /// Currently confirmed Market Series identity; never substitute the session's own key.
    @Published private(set) var activeSeriesIdentityKey: String?
    /// Session that authorized the focused run, retained even if the session pauses mid-run.
    private var currentRunTrackingSessionID: TrackingSessionID?
    /// Durable archive of completed runs + Follow-up Events (reanalysis/restart never erase evidence).
    private(set) var runArchive = AnalysisRunArchive()
    /// Link for the run currently in flight (reanalysis / alternative-model).
    @Published private(set) var currentRunLink: AnalysisRunLink?
    /// Strategy Version of the last completed / current run.
    @Published private(set) var currentStrategyVersion: StrategyVersion?
    /// Last side-by-side Model Comparison (nil until user compares ≥2 archived runs).
    @Published private(set) var lastModelComparison: ModelComparisonResult?
    /// Forecast Evaluation + Plan Replay panel content (owned by AnalysisEvidenceCoordinator).
    @Published private(set) var analysisEvidenceView = AnalysisEvidenceView.empty
    private let analysisEvidence = AnalysisEvidenceCoordinator()
    @Published var statusLine = "就绪"
    @Published var statusLevel: StatusLevel = .info
    /// 顶部红条数据源（可关闭）。错误全文放这里，状态栏只放摘要。
    @Published var lastErrorText: String?
    private var statusStamp = Date.distantPast

    // ── 分析态 ────────────────────────────────────────────────────────────
    @Published var analysisPhase: AnalysisPhase = .idle
    @Published var outcome: AnalysisOutcome?
    @Published var display: AnalysisDisplay? // 解析后的展示模型；仅 succeeded 时有值
    @Published var strategyFiles: [String] = []
    @Published var rounds: [AnalysisRound] = []
    @Published var totalUsage = AIUsage()
    @Published var decisionBadge = "" // "决策: 限价单"
    /// 决策面板顶部的"这份结论属于谁"身份行（与状态栏 / 实时面板 / Trace 文件一致）
    @Published var analysisContextLine = ""
    /// Current immutable Analysis Run identity (nil when no run is active/last).
    @Published private(set) var currentRunID: AnalysisRunID?
    /// Terminal status of the last sealed Analysis Run (nil while running or never started).
    @Published private(set) var currentRunTerminalStatus: AnalysisRunTerminalStatus?
    /// Bound Eligible Analysis Snapshot for the current/last model run.
    @Published private(set) var currentAnalysisSnapshot: AnalysisSnapshot?
    /// Data-Quality No-Plan presentation (nil unless the gate blocked model invocation).
    @Published var dataQualityNoPlan: DataQualityNoPlanOutcome?
    /// Active Market Series IANA timezone for chart Market Display Time (UTC identity stays on bars).
    @Published private(set) var chartTimeZoneID: String = "UTC"
    /// Last resolved Market Series identity shown near decision surfaces.
    @Published private(set) var activeSeriesSummary: String = ""
    /// Full portfolio catalog for settings (includes disabled sources so users can opt in).
    @Published private(set) var providerCatalog: [MarketDataProviderDescriptor] = InitialProviderPortfolio.all
    /// Providers selectable in the workbench picker (enabled + currently selected if bound).
    var selectableProviderCatalog: [MarketDataProviderDescriptor] {
        let enabled = settings.marketProviderEnablement
        var list = providerCatalog.filter { enabled.isEnabled($0.id) }
        if let current = providerCatalog.first(where: { $0.id == selectedProviderID }),
           !list.contains(where: { $0.id == current.id }) {
            // Keep an existing binding visible even if the user later disabled that source.
            list.insert(current, at: 0)
        }
        return list
    }
    /// Multi-provider candidate cards (factual; no composite score).
    @Published private(set) var candidateSummaries: [ProviderCandidateSummary] = []
    /// Confirmed Series Binding display line (provider + trust tier always visible).
    @Published private(set) var confirmedBindingSummary: String = ""
    @Published private(set) var hasConfirmedBinding = false
    @Published private(set) var isSearchingCandidates = false
    @Published private(set) var rateLimitPauseLine: String?
    @Published private(set) var bindingFaultLine: String?
    /// Backup candidates offered on binding fault (facts only; never auto-bound).
    @Published private(set) var backupCandidatesOnFault: [ProviderCandidateSummary] = []
    /// True when fault evaluation found no other covering source.
    @Published private(set) var noBackupProviderAvailable = false
    /// True after Series Switch so UI can show plan-expiry notice.
    @Published private(set) var lastSeriesSwitchExpiredPlan = false
    /// K1 open time (UTC ms) of the snapshot that produced the current Reference Trading Plan.
    private var currentPlanSnapshotK1UTCMs: Double?
    /// Immutable Trader Plan created from Plan Adoption (never rewrites the reference).
    @Published private(set) var lastTraderPlan: TraderPlan?
    /// Draft fields for "修改并另存 Trader Plan" (simple inline editor state).
    @Published var traderPlanDraftEntry: String = ""
    @Published var traderPlanDraftStop: String = ""
    @Published var traderPlanDraftTP1: String = ""
    @Published var traderPlanDraftTP2: String = ""
    @Published var showTraderPlanEditor = false

    // ── 控制 ──────────────────────────────────────────────────────────────
    @Published var selectedSymbol: String
    @Published var selectedTimeframe: String
    @Published var selectedExchange: String
    /// Selected Market Data Provider id (explicit; never silent failover).
    @Published var selectedProviderID: String
    @Published var waitBarClose = false
    @Published var selectedTab: SidebarTab = .stream

    // ── 设置弹窗（菜单命令与齿轮按钮共用同一状态）─────────────────────────
    @Published var showAISettings = false
    @Published var showGeneralSettings = false
    @Published var showMarketDataSettings = false
    @Published var showCandidatePicker = false
    /// 有追问历史时"重新分析"要先确认（创建 Reanalysis Run；旧运行与 Follow-up 归档保留）
    @Published var confirmRerun = false
    @Published private(set) var followupCount = 0
    /// Archived Follow-up Event count across all runs (history evidence, never wiped by reanalysis).
    @Published private(set) var archivedFollowUpCount = 0
    /// Archived Analysis Run count (history evidence).
    @Published private(set) var archivedRunCount = 0

    // ── UI 组件状态 ───────────────────────────────────────────────────────
    @Published var flowSteps = WorkbenchViewModel.defaultFlowSteps
    @Published var summary = SummaryMetrics.empty
    @Published var chartFitTrigger = 0 // 递增触发图表 fitView

    let stream = StreamViewModel()
    let ledger = TokenLedger()

    // ── 内部 ──────────────────────────────────────────────────────────────
    /// Unified market-data seam; never constructs a concrete provider adapter here.
    private var coordinator: MarketDataCoordinator?
    private var refreshLoop: RefreshLoop?
    private var refreshTask: Task<Void, Never>?
    private var tickerTask: Task<Void, Never>?
    private var analysisTask: Task<Void, Never>?
    private var followupTask: Task<Void, Never>?
    private var analysisCancel: CancelToken?
    private var followupCancel: CancelToken?
    private var chatSession: FreeChatSession?
    private var analysisFrame: KlineFrame? // 冻结分析帧（追问快照来源）
    private var latestRawBars: [KlineBar] = []
    private var lastRefreshDate: Date?
    private var subscribedSymbol: String?
    private var subscribedTimeframe: String?
    private var pendingWaitSubmit = false
    private var waitFormingTs: Double?
    @Published private(set) var recordURL: URL?

    var hasAPIKey: Bool { !settings.provider.apiKey.isEmpty }
    var displayFrame: KlineFrame? { isChartFrozen ? (frozenFrame ?? currentFrame) : currentFrame }
    var isAnalysisRunning: Bool { analysisPhase.isRunning }

    /// 品种/周期改了但还没生效（没回车也没点获取数据）
    var isSymbolPendingApply: Bool {
        guard let sub = subscribedSymbol else { return false }
        return sub != selectedSymbol || subscribedTimeframe != selectedTimeframe
    }

    /// 提交按钮在运行态的文案（等待收盘时要说清是在等什么）
    var stopButtonTitle: String {
        if case .waitingBarClose(let s) = analysisPhase { return "取消等待 \(s)s" }
        return "停止分析"
    }

    var submitDisabledReason: String? {
        if !hasAPIKey { return "未配置 API Key，请先在 AI 模型设置中填写" }
        if case .waitingBarClose(let s) = analysisPhase {
            return "正在等待K线收盘（剩余 \(s)s），点 [取消等待] 可放弃"
        }
        if analysisPhase.isRunning { return "分析进行中" }
        if rateLimitPauseLine != nil { return "数据源限流暂停中，新分析已停止" }
        if bindingFaultLine != nil {
            if noBackupProviderAvailable {
                return "行情绑定故障：\(BindingFaultBackupPrompt.noBackupPhrase)，请显式切换 Series Binding"
            }
            if !backupCandidatesOnFault.isEmpty {
                let names = BindingFaultBackupPrompt.uniqueDisplayNames(backupCandidatesOnFault)
                return "行情绑定故障：\(names)也覆盖该标的，请确认后切换（不会自动换源）"
            }
            return "行情绑定故障：请显式切换 Series Binding"
        }
        if !hasConfirmedBinding {
            return "尚未确认 Series Binding：请搜索候选并确认唯一数据源"
        }
        if latestRawBars.isEmpty { return "尚未获取行情数据，请先点击 [获取数据]" }
        if isSymbolPendingApply { return "品种/周期尚未生效：请在品种框按回车或点 [获取数据]" }
        return nil
    }

    init() {
        let s = SettingsStore.load()
        settings = s
        selectedSymbol = s.general.lastSymbol
        selectedTimeframe = s.general.lastTimeframe
        selectedExchange = s.general.lastTradingviewExchange
        selectedProviderID = Self.normalizeStoredProviderID(s.general.lastDataSource)
        // Fresh install / disabled last source: land on an enabled Official (or any enabled) provider.
        if !s.marketProviderEnablement.isEnabled(selectedProviderID) {
            if let official = InitialProviderPortfolio.all.first(where: {
                $0.trustTier == .official && s.marketProviderEnablement.isEnabled($0.id)
            }) {
                selectedProviderID = official.id
            } else if let any = s.marketProviderEnablement.enabledIDs.first {
                selectedProviderID = any
            }
        }
        runArchive = AnalysisRunArchiveStore.load()
        archivedRunCount = runArchive.count
        archivedFollowUpCount = runArchive.allFollowUpEvents.count
        // token 进度条必须按用户配置的上下文窗口算，否则换 1M 模型后预警永不亮
        ledger.contextWindow = s.provider.contextWindow
        // Restore Tracking Session then force restart pause (ADR-0033: never auto-resume).
        trackingController.restorePersisted(TrackingSessionStore.load())
        // Preference may still say keepAnalysis, but session is paused until user re-authorizes.
        if trackingController.session?.status == .paused {
            // Keep budget prefs; do not treat paused-after-restart as live auto-run.
            // Same single effect path — a paused session is not runnable, so the toggle mirrors off.
            applyTrackingEffect(trackingController.effectAfterLifecycleChange(
                didPause: false,
                shouldCancelPendingWait: false,
                shouldPersistSession: false
            ))
        }
        publishTrackingStatus()
        startTicker()
        analysisEvidence.wire(
            historyProvider: { [weak self] in self?.coordinator },
            seriesIdentityKeyProvider: { [weak self] in self?.activeSeriesIdentityKey },
            preferredRunIDProvider: { [weak self] in self?.currentRunID },
            onAsyncUpdate: { [weak self] update in
                self?.applyAnalysisEvidenceUpdate(update)
            }
        )
        Task { await bootstrapMarketDataChrome() }
    }

    /// Map the persisted `tradingview` setting to its catalog id.
    private static func normalizeStoredProviderID(_ raw: String) -> String {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "", "tradingview", "tv":
            return MarketDataProviderID.tradingViewCompat
        case "binance":
            return MarketDataProviderID.binance
        default:
            // Removed credentialed providers (twelve-data / tushare-pro) fall through as raw ids
            // and will fail catalog lookup until the user picks a current provider.
            return raw
        }
    }

    private func bootstrapMarketDataChrome() async {
        let coord = ensureCoordinator()
        await coord.setPreferredProviderID(selectedProviderID)
        await coord.setMarketProviderPreferenceOrder(settings.marketProviderOrder)
        await coord.setEnabledProviderIDs(settings.marketProviderEnablement.enabledIDSet)
        let catalog = await coord.providerCatalog()
        await MainActor.run {
            self.providerCatalog = catalog
        }
        // Restore Persistent Series Binding if present (provider + trust visible).
        if let _ = try? await coord.restoreBindingIfPresent(
            alias: selectedSymbol,
            timeframe: selectedTimeframe
        ) {
            await refreshSeriesChromeFromCoordinator()
        } else {
            await refreshSeriesChromeFromCoordinator()
        }
    }

    // MARK: - 状态通道（唯一写状态栏入口）

    /// error 级在 60s 内不被 info 级（探测/刷新进度）覆盖，
    /// 否则"每秒一次的刷新进度"会把用户唯一能看到的失败原因刷掉。
    func setStatus(_ text: String, level: StatusLevel = .info) {
        if level == .info, statusLevel == .error,
           Date().timeIntervalSince(statusStamp) < 60 { return }
        statusLine = text
        statusLevel = level
        statusStamp = Date()
    }

    /// 显式降级：用户主动动作与"连败恢复"信号走这里，绕过抑制窗口。
    func clearStatusError(_ text: String) {
        statusLine = text
        statusLevel = .info
        statusStamp = Date()
        lastErrorText = nil
    }

    /// 失败上报：红条留全文（可复制）+ 实时页留一份（NSTextView 天然可选）+ 状态栏留摘要。
    private func reportFailure(_ msg: String) {
        lastErrorText = msg
        stream.appendNotice("【失败】\(msg)")
        setStatus("分析失败：\(msg.prefix(120))", level: .error)
    }

    /// 常见失败的下一步动作建议。返回 nil 表示没有可靠建议。
    static func actionHint(for msg: String) -> String? {
        let m = msg.lowercased()
        if m.contains("401") || m.contains("unauthorized") || m.contains("invalid api key") {
            return "API Key 无效或已过期 → 打开「AI 模型设置」检查"
        }
        if m.contains("model") && (m.contains("404") || m.contains("not found") || m.contains("supported")) {
            return "模型名不被该服务商接受 → 在「AI 模型设置」里从推荐列表选一个"
        }
        if m.contains("quota") || m.contains("402") || m.contains("insufficient") || m.contains("余额") {
            return "账户额度不足 → 检查服务商账户余额"
        }
        if m.contains("截断") || m.contains("未闭合") || m.contains("truncat") {
            return "输出被截断 → 可关闭思考模式，或换上下文更长的模型"
        }
        if m.contains("超时") || m.contains("timeout") || m.contains("限流") {
            return "网络超时或被限流 → 稍等几秒重试，或把刷新间隔调大 / 检查代理"
        }
        if m.contains("连接") || m.contains("网络") || m.contains("transport") {
            return "网络不可达 → 检查网络与代理设置"
        }
        return nil
    }

    // MARK: - 设置

    func updateSettings(_ new: AppSettings) {
        let old = settings
        settings = new
        SettingsStore.save(new)
        ledger.contextWindow = new.provider.contextWindow
        if old.marketProviderOrder != new.marketProviderOrder {
            Task {
                await ensureCoordinator().setMarketProviderPreferenceOrder(new.marketProviderOrder)
            }
        }
        if old.marketProviderEnablement != new.marketProviderEnablement {
            Task {
                await ensureCoordinator().setEnabledProviderIDs(new.marketProviderEnablement.enabledIDSet)
            }
            if !new.marketProviderEnablement.isEnabled(selectedProviderID) {
                if let official = InitialProviderPortfolio.all.first(where: {
                    $0.trustTier == .official && new.marketProviderEnablement.isEnabled($0.id)
                }) {
                    selectedProviderID = official.id
                    providerSelectionChanged()
                } else if let any = new.marketProviderEnablement.enabledIDs.first {
                    selectedProviderID = any
                    providerSelectionChanged()
                }
            }
        }
        if old.general.refreshIntervalMs != new.general.refreshIntervalMs
            || old.general.analysisBarCount != new.general.analysisBarCount,
            refreshLoop != nil {
            restartLoop()
        }
        // Continuous Tracking preference → explicit Tracking Session lifecycle.
        if old.general.keepAnalysis != new.general.keepAnalysis {
            if new.general.keepAnalysis {
                Task { await enableTrackingSessionFromSettings() }
            } else {
                trackingController.stop()
                TrackingSessionStore.save(trackingController.persistedState())
                cancelPendingWait()
                publishTrackingStatus()
            }
        } else if new.general.keepAnalysis {
            // Budget / price-table edits while tracking is preferred: persist budget into session
            // only by requiring re-enable; surface current line.
            publishTrackingStatus()
        }
    }

    /// Start a Tracking Session bound to the confirmed Series Binding (required budgets).
    func enableTrackingSessionFromSettings() async {
        let coord = ensureCoordinator()
        let snap = await coord.coordinationSnapshot()
        guard let binding = snap.confirmedBinding else {
            await MainActor.run {
                self.applyTrackingEffect(
                    self.trackingController.effectForEnableFailure(
                        statusLine: self.trackingController.statusDisplayLine
                    )
                )
                self.setStatus("启用持续跟踪需要先确认 Series Binding", level: .warn)
            }
            return
        }
        await MainActor.run {
            do {
                let g = self.settings.general
                let price = g.trackingPriceTable
                // Cost cap only when price table is present.
                let costCap = price == nil ? nil : g.trackingEstimatedCostCap
                let budget = try TrackingBudget(
                    maxRunCount: max(1, g.trackingMaxRunCount),
                    tokenBudget: max(1, g.trackingTokenBudget),
                    estimatedCostCap: costCap,
                    priceTable: price
                )
                let effect = try self.trackingController.start(binding: binding, budget: budget)
                self.keepAnalysisPausedByRetry = false
                self.applyTrackingEffect(effect)
                self.setStatus("Tracking Session 已启用（\(binding.displaySummary)）", level: .info)
            } catch {
                self.applyTrackingEffect(self.trackingController.effectForEnableFailure())
                self.setStatus("无法启用 Tracking Session：\(error.localizedDescription)", level: .warn)
            }
        }
    }

    private func publishTrackingStatus() {
        trackingStatusLine = trackingController.statusDisplayLine
    }

    /// Single path that applies a `TrackingEffect`: persist session, mirror tracking toggle, cancel wait, refresh status line.
    private func applyTrackingEffect(_ effect: TrackingEffect) {
        if effect.shouldPersistSession {
            TrackingSessionStore.save(trackingController.persistedState())
        }
        if settings.general.keepAnalysis != effect.keepAnalysisFlag {
            var s = settings
            s.general.keepAnalysis = effect.keepAnalysisFlag
            settings = s
            SettingsStore.save(s)
        }
        if effect.shouldCancelPendingWait {
            cancelPendingWait()
        }
        trackingStatusLine = effect.statusLine.isEmpty
            ? trackingController.statusDisplayLine
            : effect.statusLine
    }

    /// Explicit user resume after pause / restart (never automatic).
    func resumeTrackingSession() {
        do {
            let effect = try trackingController.resume(bindingSeriesIdentityKey: activeSeriesIdentityKey)
            applyTrackingEffect(effect)
            setStatus("Tracking Session 已由用户恢复", level: .info)
        } catch {
            setStatus("无法恢复 Tracking Session：\(error.localizedDescription)", level: .warn)
            publishTrackingStatus()
        }
    }

    /// Side-by-side Model Comparison of two archived runs (no merge / vote).
    func compareArchivedRuns(runID1: AnalysisRunID, runID2: AnalysisRunID) {
        guard let e1 = runArchive.entry(for: runID1),
              let e2 = runArchive.entry(for: runID2) else {
            setStatus("Model Comparison 需要两个已归档的 Analysis Run", level: .warn)
            return
        }
        let v1 = ModelComparisonService.runView(
            run: e1.run, strategyVersion: e1.strategyVersion,
            stage1: e1.stage1Diagnosis, stage2: e1.stage2Decision
        )
        let v2 = ModelComparisonService.runView(
            run: e2.run, strategyVersion: e2.strategyVersion,
            stage1: e2.stage1Diagnosis, stage2: e2.stage2Decision
        )
        do {
            let result = try ModelComparisonService.compare(runs: [v1, v2])
            lastModelComparison = result
            stream.appendNotice("【Model Comparison】\n" + result.disclaimer)
            for d in result.differences.prefix(8) {
                stream.appendNotice("· 差异 \(d.field): \(d.values.joined(separator: " | "))")
            }
            for item in result.forecastConflicts {
                stream.appendNotice(
                    "· Forecast Conflict (Run \(item.runID.shortPrefix)): \(item.conflict.note)"
                )
            }
            setStatus("Model Comparison 完成（并排，无共识方案）", level: .info)
        } catch {
            setStatus("Model Comparison 失败：\(error.localizedDescription)", level: .warn)
        }
    }

    /// User-facing convenience: compare the newest two terminal runs that share the exact
    /// Analysis Snapshot but have independent Strategy Versions.
    func compareLatestCompatibleRuns() {
        let reversed = Array(runArchive.entries.reversed())
        for (index, newer) in reversed.enumerated() {
            guard let older = reversed.dropFirst(index + 1).first(where: {
                AnalysisSnapshotIdentity(snapshot: $0.run.snapshot).matches(
                    AnalysisSnapshotIdentity(snapshot: newer.run.snapshot)
                ) && $0.strategyVersion.identityKey != newer.strategyVersion.identityKey
            }) else { continue }
            compareArchivedRuns(runID1: older.run.id, runID2: newer.run.id)
            return
        }
        setStatus("没有可对比的同快照、不同 Strategy Version 运行", level: .warn)
    }

    // MARK: - 数据获取

    /// [获取数据]：连接 → 订阅 → 启动刷新循环
    func startFetch() {
        Task { await startFetchAsync() }
    }

    private func ensureCoordinator() -> MarketDataCoordinator {
        if let coordinator { return coordinator }
        let c = MarketDataCoordinator(
            registry: DefaultMarketDataProviderRegistry(),
            clock: SystemMarketClock(),
            calendar: CompositeTradingCalendar(),
            bindings: FileSeriesBindingStore(),
            preferredProviderID: selectedProviderID,
            marketProviderOrder: settings.marketProviderOrder,
            enabledProviderIDs: settings.marketProviderEnablement.enabledIDSet
        )
        coordinator = c
        return c
    }

    // MARK: - Provider connectivity (settings UI)

    func testProviderConnectivity(providerID: String) async -> Result<String, ProviderConnectivityError> {
        let coord = ensureCoordinator()
        return await coord.testProviderConnectivity(providerID: providerID)
    }

    /// Explicit opt-in/out for a portfolio source (settings). Trust tier / limitations stay visible either way.
    func setMarketProviderEnabled(providerID: String, enabled: Bool) {
        var next = settings
        next.marketProviderEnablement.setEnabled(providerID, enabled)
        updateSettings(next)
    }

    func isMarketProviderEnabled(providerID: String) -> Bool {
        settings.marketProviderEnablement.isEnabled(providerID)
    }

    private func startFetchAsync() async {
        let coordinator = ensureCoordinator()
        // Until the coordinator confirms the requested subscription, no old binding may
        // authorize tracking or evaluate evidence for the newly requested series.
        activeSeriesIdentityKey = nil
        await coordinator.setPreferredProviderID(selectedProviderID)
        // Try restore confirmed binding for alias+timeframe before connecting.
        if !hasConfirmedBinding {
            _ = try? await coordinator.restoreBindingIfPresent(
                alias: selectedSymbol,
                timeframe: selectedTimeframe
            )
            await refreshSeriesChromeFromCoordinator()
        }
        if connectionState != .connected {
            connectionState = .connecting
            clearStatusError("正在连接数据源…")
            await coordinator.setProbeStatusHandler { [weak self] text in
                Task { @MainActor in
                    self?.probeStatus = text
                    if !text.isEmpty { self?.setStatus(text, level: .info) }
                }
            }
            do {
                try await coordinator.connect()
            } catch {
                connectionState = .disconnected
                setFlowStep(0, status: .error, caption: "连接失败")
                reportFailure("数据源连接失败：\((error as? DataSourceError)?.message ?? error.localizedDescription)")
                // Provider failure: never silent failover — surface binding fault if any.
                await refreshSeriesChromeFromCoordinator()
                return
            }
            connectionState = .connected
        }
        setFlowStep(0, status: .done, caption: "已连接")

        await coordinator.setExchange(selectedExchange)
        if subscribedSymbol != selectedSymbol || subscribedTimeframe != selectedTimeframe {
            await coordinator.unsubscribe()
            await coordinator.subscribe(symbol: selectedSymbol, timeframe: selectedTimeframe)
            subscribedSymbol = selectedSymbol
            subscribedTimeframe = selectedTimeframe
        }
        persistSelection()
        await refreshSeriesChromeFromCoordinator()
        let providerLabel = providerCatalog.first(where: { $0.id == selectedProviderID })?.displayName
            ?? selectedProviderID
        clearStatusError("已订阅 \(selectedSymbol) \(selectedTimeframe) · \(providerLabel)，正在获取数据…")
        restartLoop()
    }

    /// Search Candidate Market Series across providers (no auto-bind).
    func searchMarketCandidates() {
        Task { await searchMarketCandidatesAsync() }
    }

    private func searchMarketCandidatesAsync() async {
        isSearchingCandidates = true
        let coordinator = ensureCoordinator()
        let results = await coordinator.searchCandidates(
            query: selectedSymbol,
            timeframe: selectedTimeframe
        )
        await MainActor.run {
            self.candidateSummaries = results
            self.isSearchingCandidates = false
            self.showCandidatePicker = true
            if results.isEmpty {
                self.setStatus("未找到候选行情序列", level: .warn)
            } else {
                self.setStatus("找到 \(results.count) 个候选（官方优先，请确认唯一绑定）", level: .info)
            }
        }
    }

    /// Confirm exactly one Series Binding from a candidate card.
    func confirmCandidate(_ candidate: ProviderCandidateSummary) {
        Task { await confirmCandidateAsync(candidate) }
    }

    private func confirmCandidateAsync(_ candidate: ProviderCandidateSummary) async {
        let coordinator = ensureCoordinator()
        do {
            let binding = try await coordinator.confirmBinding(
                candidate: candidate,
                alias: selectedSymbol
            )
            selectedProviderID = binding.providerID
            selectedExchange = binding.exchangeOrVenue
            subscribedSymbol = selectedSymbol
            subscribedTimeframe = selectedTimeframe
            connectionState = .connected
            persistSelection()
            await refreshSeriesChromeFromCoordinator()
            // Series Switch expires previous Reference Trading Plan.
            let snap = await coordinator.coordinationSnapshot()
            if snap.lastSeriesSwitch?.expiresPreviousPlan == true {
                await MainActor.run {
                    self.expireCurrentPlanForSeriesSwitch(
                        to: binding.displaySummary
                    )
                }
            }
            await MainActor.run {
                self.showCandidatePicker = false
                self.clearStatusError("已确认 Series Binding：\(binding.displaySummary)")
                self.setFlowStep(0, status: .done, caption: "已绑定")
            }
            restartLoop()
        } catch {
            reportFailure("确认绑定失败：\((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)")
            await refreshSeriesChromeFromCoordinator()
        }
    }

    /// Explicit provider change from the control bar (not a silent failover).
    func providerSelectionChanged() {
        Task {
            let coordinator = ensureCoordinator()
            await coordinator.setPreferredProviderID(selectedProviderID)
            persistSelection()
            // Changing preferred provider without confirm does not bind; clear active connection so user re-fetches/confirms.
            stopLoop()
            await coordinator.disconnect()
            connectionState = .disconnected
            hasConfirmedBinding = false
            confirmedBindingSummary = ""
            activeSeriesIdentityKey = nil
            setStatus(
                "已选择提供方 \(providerCatalog.first(where: { $0.id == selectedProviderID })?.displayName ?? selectedProviderID)。请搜索并确认 Series Binding。",
                level: .info
            )
        }
    }

    /// Expire current Reference Trading Plan after Series Switch (ADR-0041 / plan lifecycle).
    private func expireCurrentPlanForSeriesSwitch(to newBindingSummary: String) {
        lastSeriesSwitchExpiredPlan = true
        markReferencePlanExpired(reason: "Series Switch → \(newBindingSummary)")
        if outcome != nil || display != nil {
            stream.appendNotice("【Series Switch】提供方已切换，旧 Reference Trading Plan 已过期；后续分析与校准样本组将使用新提供方身份。")
        }
    }

    /// When the latest closed bar is newer than the plan snapshot K1, the plan becomes Expired (ADR-0002).
    private func expirePlanIfNextClosedBarArrived(barsRaw: [KlineBar]) {
        guard let planK1 = currentPlanSnapshotK1UTCMs,
              let d = display,
              d.planLifecycle == .current,
              d.hasReferenceTradingPlan
        else { return }
        let closed = barsRaw.filter(\.closed)
        guard let latestClosed = closed.max(by: { $0.tsOpen < $1.tsOpen }) else { return }
        // Snapshot K1 is the newest closed bar at analysis time. A strictly newer closed open-time expires the plan.
        if latestClosed.tsOpen > planK1 + 0.5 {
            markReferencePlanExpired(reason: "下一根收盘棒已到达（新 K1 open=\(Int(latestClosed.tsOpen))）")
        }
    }

    private func markReferencePlanExpired(reason: String) {
        guard var d = display else {
            currentPlanSnapshotK1UTCMs = nil
            return
        }
        guard d.planLifecycle == .current else { return }
        d.markExpired()
        display = d
        currentPlanSnapshotK1UTCMs = nil
        decisionBadge = "方案已过期"
        stream.appendNotice("【Expired Trading Plan】\(reason)。原方案仅供回顾，不再作为当前 Reference Trading Plan。")
        statusLine = runStatusPrefix() + "Reference Trading Plan 已过期"
    }

    /// 切品种/周期时清掉上一轮结论——否则旧品种的四价线会画在新品种的图上。
    private func clearAnalysisContext(reason: String) {
        analysisCancel?.cancel()
        analysisTask?.cancel()
        analysisTask = nil
        followupCancel?.cancel()
        followupTask?.cancel()
        followupTask = nil
        chatSession = nil
        outcome = nil
        display = nil
        rounds = []
        strategyFiles = []
        recordURL = nil
        currentRunID = nil
        currentRunTerminalStatus = nil
        currentAnalysisSnapshot = nil
        dataQualityNoPlan = nil
        analysisFrame = nil
        frozenFrame = nil
        isChartFrozen = false
        latestRawBars = []
        liveFrame = nil
        currentFrame = nil
        summary = .empty
        decisionBadge = ""
        analysisContextLine = ""
        currentPlanSnapshotK1UTCMs = nil
        lastTraderPlan = nil
        showTraderPlanEditor = false
        pendingWaitSubmit = false
        waitFormingTs = nil
        analysisPhase = .idle
        flowSteps = WorkbenchViewModel.defaultFlowSteps
        totalUsage = AIUsage()
        ledger.reset()
        // 顺序有讲究：reset 会写"等待分析"，endFollowup 会写"追问完成"，最后才设我们要的文案
        stream.reset()
        stream.endFollowup()
        stream.followupEnabled = false
        stream.phaseTitle = "等待分析"
        clearStatusError(reason)
    }

    private func persistSelection() {
        settings.general.lastSymbol = selectedSymbol
        settings.general.lastTimeframe = selectedTimeframe
        settings.general.lastTradingviewExchange = selectedExchange
        settings.general.lastDataSource = selectedProviderID
        SettingsStore.save(settings)
    }

    /// 周期改变立即切换；品种改变需点 [获取数据]
    func timeframeChanged() {
        guard connectionState == .connected else { return }
        Task { await switchSymbolOrTimeframe() }
    }

    func switchSymbolOrTimeframe() async {
        guard let coordinator else { return }
        stopLoop()
        activeSeriesIdentityKey = nil
        if subscribedSymbol != nil {
            clearAnalysisContext(reason: "已切换到 \(selectedSymbol) \(selectedTimeframe)，上一轮结论已清除")
        }
        clearStatusError("正在切换 \(selectedSymbol) \(selectedTimeframe)…")
        await coordinator.unsubscribe()
        await coordinator.subscribe(symbol: selectedSymbol, timeframe: selectedTimeframe)
        subscribedSymbol = selectedSymbol
        subscribedTimeframe = selectedTimeframe
        persistSelection()
        restartLoop()
    }

    func exchangeChanged() {
        guard let coordinator else { return }
        Task {
            await coordinator.setExchange(selectedExchange)
            persistSelection()
        }
    }

    private func restartLoop() {
        stopLoop()
        guard let coordinator else { return }
        let loop = RefreshLoop(
            source: coordinator,
            nBars: settings.general.analysisBarCount,
            intervalMs: settings.general.refreshIntervalMs
        )
        refreshLoop = loop
        refreshTask = Task { [weak self] in
            for await event in loop.start() {
                guard let self, !Task.isCancelled else { break }
                self.handleRefreshEvent(event)
            }
        }
    }

    private func stopLoop() {
        refreshLoop?.stop()
        refreshLoop = nil
        refreshTask?.cancel()
        refreshTask = nil
    }

    private func handleRefreshEvent(_ event: RefreshEvent) {
        switch event {
        case .frame(let bars):
            latestRawBars = bars
            lastRefreshDate = Date()
            lastRefreshSecondsAgo = 0
            setFlowStep(0, status: .done, caption: "已连接")
            setFlowStep(1, status: .done, caption: "已获取")
            // Chart labels use resolved series identity when available; alias only for display name.
            Task { await refreshSeriesChromeFromCoordinator() }
            let sym = subscribedSymbol ?? selectedSymbol
            let tf = subscribedTimeframe ?? selectedTimeframe
            let want = settings.general.analysisBarCount
            let hasForming = bars.contains { !$0.closed }
            barsAvailClosed = bars.count - (hasForming ? 1 : 0)
            // 短帧照常画（只影响 UI 帧），分析帧仍由 buildAnalysisFrame / Data-Quality Gate 严格把关
            let nClosed = max(1, min(want, max(barsAvailClosed, 1)))
            if let f = buildLiveFrame(
                barsRaw: bars,
                nClosed: nClosed,
                symbol: sym,
                timeframe: tf,
                nowMs: nil
            ) {
                liveFrame = f
                if !isChartFrozen { currentFrame = f }
            }
            // ADR-0002: next closed bar expires Current Reference Trading Plan.
            expirePlanIfNextClosedBarArrived(barsRaw: bars)
            if let seriesIdentityKey = activeSeriesIdentityKey {
                let timeframe = subscribedTimeframe ?? selectedTimeframe
                let update = analysisEvidence.observe(
                    closedBarsNewestFirst: bars,
                    seriesIdentityKey: seriesIdentityKey,
                    timeframe: timeframe
                )
                applyAnalysisEvidenceUpdate(update)
            }
            checkWaitBarClose(bars: bars)
        case .status(let text):
            if text.isEmpty {
                clearStatusError("实时刷新中（\(subscribedSymbol ?? selectedSymbol) \(subscribedTimeframe ?? selectedTimeframe)）")
            } else {
                setStatus(text, level: .warn)
            }
        }
    }

    /// Pull resolved Market Series chrome (timezone, identity summary) from the coordinator.
    private func refreshSeriesChromeFromCoordinator() async {
        guard let coordinator else { return }
        let catalog = await coordinator.providerCatalog()
        let snap = await coordinator.coordinationSnapshot()
        if !catalog.isEmpty {
            providerCatalog = catalog
        }
        candidateSummaries = snap.candidateSummaries
        hasConfirmedBinding = snap.hasConfirmedBindingForActiveSeries
        if let binding = snap.confirmedBinding {
            confirmedBindingSummary = binding.displaySummary
            activeSeriesIdentityKey = binding.marketSeries.identityKey
            if selectedProviderID != binding.providerID {
                selectedProviderID = binding.providerID
            }
        } else {
            confirmedBindingSummary = ""
            hasConfirmedBinding = false
            activeSeriesIdentityKey = nil
        }
        rateLimitPauseLine = snap.rateLimitPause?.displayLine
        bindingFaultLine = snap.bindingFault
        backupCandidatesOnFault = snap.backupCandidatesOnFault
        noBackupProviderAvailable = snap.noBackupProviderAvailable
        // On binding fault with named backups, surface the existing Candidate Picker (no auto switch).
        if snap.bindingFault != nil, !snap.backupCandidatesOnFault.isEmpty {
            candidateSummaries = snap.backupCandidatesOnFault
            if !showCandidatePicker {
                showCandidatePicker = true
            }
        }
        // Tracking pause policy owned by TrackingSessionController (ADR-0033 / ADR-0052).
        let trackingObservation = TrackingObservation(
            activeSeriesIdentityKey: activeSeriesIdentityKey,
            isRateLimitPaused: snap.rateLimitPause != nil,
            bindingFaultMessage: snap.bindingFault,
            hasConfirmedBinding: snap.hasConfirmedBindingForActiveSeries
        )
        let trackingEffect = trackingController.observe(trackingObservation)
        if trackingEffect.didPause
            || trackingEffect.shouldPersistSession
            || trackingEffect.shouldCancelPendingWait {
            applyTrackingEffect(trackingEffect)
        }
        if snap.lastSeriesSwitch?.expiresPreviousPlan == true {
            lastSeriesSwitchExpiredPlan = true
        }
        if let series = snap.activeMarketSeries {
            chartTimeZoneID = series.session.ianaTimeZone
            let tier = snap.activeProviderTrustTier?.displayName
                ?? snap.confirmedBinding?.providerTrustTier.displayName
                ?? ""
            activeSeriesSummary = series.displaySummary
                + (tier.isEmpty ? "" : " · \(tier)")
        } else if let binding = snap.confirmedBinding {
            chartTimeZoneID = binding.session.ianaTimeZone
            activeSeriesSummary = binding.marketSeries.displaySummary
                + " · \(binding.providerTrustTier.displayName)"
        }
    }

    // MARK: - 秒级心跳（距上次刷新 / 倒计时）

    private func startTicker() {
        tickerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                self?.tick()
            }
        }
    }

    private func tick() {
        if let d = lastRefreshDate {
            lastRefreshSecondsAgo = Int(Date().timeIntervalSince(d))
        }
        if let start = analysisStartedAt, analysisPhase.isRunning {
            let e = Int(Date().timeIntervalSince(start))
            analysisElapsedText = String(format: "%02d:%02d", e / 60, e % 60)
        }
        if pendingWaitSubmit, let ts = waitFormingTs {
            let secs = secondsUntilBarCloses(tsOpenMs: ts, timeframe: subscribedTimeframe ?? selectedTimeframe, nowMs: nil) ?? 0
            if secs <= 0 {
                triggerWaitedSubmit()
            } else {
                analysisPhase = .waitingBarClose(secs)
                setFlowStep(2, status: .active, caption: "等待收盘 \(secs)s")
            }
        }
    }

    /// 保险丝：模型连续输出不合规 JSON 时暂停 Tracking Session（ADR-0033）。
    private func pauseKeepAnalysisIfRetrying(attempt: Int) {
        guard attempt >= TrackingSessionController.validationFailurePauseThreshold else { return }
        keepAnalysisPausedByRetry = true
        if trackingController.session?.status == .active {
            applyTrackingEffect(
                trackingController.pauseForPolicy(reason: .consecutiveValidationFailures)
            )
        }
        setStatus("模型连续输出不合规 JSON，已暂停 Tracking Session", level: .warn)
        stream.appendNotice(
            "【Tracking Session 已暂停】连续校验失败 \(attempt) 次（\(TrackingPauseReason.consecutiveValidationFailures.displayLabel)）"
        )
    }

    /// 放弃"等待收盘后自动提交"
    func cancelPendingWait() {
        guard pendingWaitSubmit else { return }
        pendingWaitSubmit = false
        waitFormingTs = nil
        if case .waitingBarClose = analysisPhase { analysisPhase = .idle }
        setStatus("已取消等待收盘", level: .info)
    }

    // MARK: - 等待收盘

    private func checkWaitBarClose(bars: [KlineBar]) {
        guard pendingWaitSubmit else { return }
        let forming = bars.first(where: { !$0.closed })
        if let ts = waitFormingTs {
            if forming == nil || forming!.tsOpen != ts {
                triggerWaitedSubmit() // 目标棒已收盘
            } else if let secs = secondsUntilBarCloses(tsOpenMs: ts, timeframe: subscribedTimeframe ?? selectedTimeframe, nowMs: nil) {
                analysisPhase = .waitingBarClose(secs)
            }
        }
    }

    private func triggerWaitedSubmit() {
        pendingWaitSubmit = false
        let closedTs = waitFormingTs
        waitFormingTs = nil
        // Tracking Session gate: only auto-run when session is active and budget remains.
        if trackingController.session != nil {
            if !trackingController.canStartRun(bindingSeriesIdentityKey: activeSeriesIdentityKey) {
                if let ts = closedTs {
                    trackingController.noteMissedTriggerBar(openTimeUTCMs: ts)
                    TrackingSessionStore.save(trackingController.persistedState())
                    publishTrackingStatus()
                }
                stream.appendNotice("【Tracking Session】错过触发棒不回补（暂停/预算/限流期间）")
                return
            }
        }
        performAnalysis()
    }

    // MARK: - 提交分析

    func submitAnalysis() {
        // 只有用户点击这条路会弹确认；持续跟踪走 triggerWaitedSubmit → performAnalysis，不被打断
        if followupCount > 0, !confirmRerun {
            confirmRerun = true
            return
        }
        confirmRerun = false
        keepAnalysisPausedByRetry = false // 用户手动重来 → 重置保险丝
        guard hasAPIKey else {
            setStatus("未配置 API Key，请先在 AI 模型设置中填写", level: .warn)
            return
        }
        guard !analysisPhase.isRunning else { return }
        if latestRawBars.isEmpty {
            setStatus("尚未获取行情数据，请先点击 [获取数据]", level: .warn)
            return
        }
        if waitBarClose, let forming = latestRawBars.first(where: { !$0.closed }) {
            pendingWaitSubmit = true
            waitFormingTs = forming.tsOpen
            let secs = secondsUntilBarCloses(tsOpenMs: forming.tsOpen, timeframe: subscribedTimeframe ?? selectedTimeframe, nowMs: nil) ?? 0
            analysisPhase = .waitingBarClose(secs)
            statusLine = "等待当前K线收盘后自动提交分析（剩余 \(secs)s）"
            return
        }
        performAnalysis()
    }

    private func performAnalysis() {
        let alias = subscribedSymbol ?? selectedSymbol
        let want = settings.general.analysisBarCount
        dataQualityNoPlan = nil
        // Enter running state immediately so double-submit is blocked while the gate runs.
        analysisPhase = .preparing
        decisionBadge = "数据质量检查…"
        statusLine = "正在检查 Market Series 与数据质量…"
        analysisStartedAt = Date()
        analysisElapsedText = "00:00"
        stream.phaseTitle = "数据质量检查…"
        setFlowStep(1, status: .active, caption: "质量闸门")

        // Resolve Market Series identity via coordinator (alias is not the snapshot identity).
        // Analysis requires an explicit confirmed Series Binding (never multi-provider bars).
        analysisTask = Task { [weak self] in
            guard let self else { return }
            let coord = self.ensureCoordinator()
            let coordSnap = await coord.coordinationSnapshot()
            if coordSnap.rateLimitPause != nil {
                await MainActor.run {
                    self.analysisPhase = .idle
                    self.decisionBadge = ""
                    self.setStatus("数据源限流暂停中，已停止新分析与 Tracking Session", level: .warn)
                }
                return
            }
            guard coordSnap.hasConfirmedBindingForActiveSeries,
                  let binding = coordSnap.confirmedBinding
            else {
                await MainActor.run {
                    self.analysisPhase = .idle
                    self.decisionBadge = ""
                    self.setStatus("请先确认唯一 Series Binding 后再提交分析", level: .warn)
                    self.showCandidatePicker = true
                }
                return
            }
            let series = binding.marketSeries
            let trust = binding.providerTrustTier

            let gate = await coord.evaluateDataQuality(
                barsRaw: self.latestRawBars,
                series: series,
                requiredClosedBarCount: want
            )

            await MainActor.run {
                self.chartTimeZoneID = series.session.ianaTimeZone
                self.activeSeriesSummary = series.displaySummary + " · \(trust.displayName)"
            }

            switch gate {
            case .ineligible(let noPlan):
                await MainActor.run {
                    self.presentDataQualityNoPlan(noPlan, aliasForChart: alias)
                }
                return
            case .eligible(let snapshot):
                // Snapshot uses resolved identity; build KlineFrame for existing orchestrator path.
                let frame = snapshot.asKlineFrame()
                await MainActor.run {
                    self.beginModelAnalysis(frame: frame, snapshot: snapshot)
                }
            }
        }
    }

    /// Present Data-Quality No-Plan without invoking the model. Bars stay chartable.
    private func presentDataQualityNoPlan(_ noPlan: DataQualityNoPlanOutcome, aliasForChart: String) {
        dataQualityNoPlan = noPlan
        outcome = nil
        display = nil
        rounds = []
        strategyFiles = []
        recordURL = nil
        currentRunID = nil
        currentRunTerminalStatus = nil
        currentAnalysisSnapshot = nil
        followupCancel?.cancel()
        followupTask?.cancel()
        followupTask = nil
        chatSession = nil
        totalUsage = AIUsage()
        ledger.reset()
        stream.reset()
        stream.endFollowup()
        stream.followupEnabled = false
        stream.phaseTitle = "Data-Quality No-Plan"
        summary = .empty
        decisionBadge = "Data-Quality No-Plan"
        analysisContextLine =
            "\(noPlan.series.displaySummary) · \(noPlan.provenance.providerTrustTier.displayName) · 未调用模型"
        resetFlowForAnalysis()
        setFlowStep(1, status: .done, caption: "已获取（不合格）")
        setFlowStep(2, status: .error, caption: "数据质量闸门")
        setFlowStep(3, status: .idle, caption: "未启动")
        selectedTab = .decision
        analysisPhase = .done
        analysisStartedAt = nil
        analysisElapsedText = ""
        followupCount = 0

        // Keep chartable bars visible; do not require an analysis frame freeze of eligible data.
        let want = max(1, settings.general.analysisBarCount)
        if let live = buildLiveFrame(
            barsRaw: noPlan.chartableBars,
            nClosed: min(want, max(1, noPlan.chartableBars.filter(\.closed).count)),
            symbol: aliasForChart,
            timeframe: noPlan.series.timeframe,
            nowMs: nil
        ) {
            liveFrame = live
            currentFrame = live
            frozenFrame = nil
            isChartFrozen = false
        }
        chartTimeZoneID = noPlan.series.session.ianaTimeZone
        activeSeriesSummary = noPlan.series.displaySummary

        let explanation = noPlan.copyableExplanation
        lastErrorText = explanation
        stream.appendNotice("【Data-Quality No-Plan】\n\(explanation)")
        setStatus(noPlan.summaryLine, level: .warn)
    }

    /// Model path after an Eligible Analysis Snapshot is established.
    /// Each call creates a new immutable Analysis Run (never overwrites a prior run).
    /// Prior runs and Follow-up Events are archived (reanalysis does not erase evidence).
    private func beginModelAnalysis(frame: KlineFrame, snapshot: AnalysisSnapshot) {
        // Seal any completed prior run into the archive before switching focus.
        archiveCurrentRunIfNeeded()

        analysisFrame = frame
        frozenFrame = frame
        currentFrame = frame
        isChartFrozen = true
        chartFitTrigger += 1
        chartTimeZoneID = snapshot.series.session.ianaTimeZone
        activeSeriesSummary = snapshot.series.displaySummary
            + " · \(snapshot.provenance.providerTrustTier.displayName)"

        let childStrategy = StrategyVersion.from(settings: settings)
        // Mid-run failover is forbidden; classify relative to last archived terminal run.
        let priorEntry = runArchive.entries.last
        let relationship = RunRelationshipService.classifySubmission(
            priorRun: priorEntry?.run,
            priorStrategy: priorEntry?.strategyVersion,
            newSnapshot: snapshot,
            newStrategy: childStrategy
        )

        let runID = AnalysisRunID()
        var link: AnalysisRunLink?
        if let prior = priorEntry, let kind = relationship {
            do {
                switch kind {
                case .reanalysis:
                    let made = try RunRelationshipService.makeReanalysisRun(
                        parent: prior.run,
                        parentStrategy: prior.strategyVersion,
                        newSnapshot: snapshot,
                        childStrategy: childStrategy,
                        runID: runID
                    )
                    link = made.link
                case .alternativeModel:
                    // Alternative-model must reuse parent's snapshot — if user submitted a
                    // new eligible snapshot that matches parent identity, use parent.snapshot.
                    let made = try RunRelationshipService.makeAlternativeModelRun(
                        parent: prior.run,
                        parentStrategy: prior.strategyVersion,
                        childStrategy: childStrategy,
                        runID: runID
                    )
                    link = made.link
                    // Ensure bars are exactly the parent's (identity already matched).
                    // snapshot argument already matches; keep using it.
                }
            } catch {
                stream.appendNotice("【运行关系】\(error.localizedDescription)")
            }
        }
        currentRunLink = link
        currentStrategyVersion = childStrategy
        let trackingBindingIsCurrent = activeSeriesIdentityKey == snapshot.series.identityKey
        currentRunTrackingSessionID = trackingBindingIsCurrent
            && trackingController.canStartRun(bindingSeriesIdentityKey: activeSeriesIdentityKey)
            ? trackingController.session?.id
            : nil

        currentRunID = runID
        currentRunTerminalStatus = nil
        currentAnalysisSnapshot = snapshot

        dataQualityNoPlan = nil
        outcome = nil
        // Never carry partial conclusions into a new run as if completed.
        display = nil
        rounds = []
        strategyFiles = []
        recordURL = nil
        followupCancel?.cancel()
        followupTask?.cancel()
        followupTask = nil
        chatSession = nil
        totalUsage = AIUsage()
        ledger.reset()
        stream.reset()
        stream.endFollowup()
        stream.followupEnabled = false
        stream.phaseTitle = "准备分析…"
        summary = .empty
        decisionBadge = "分析中…"
        analysisContextLine = AnalysisRunIdentityLine.make(
            runID: runID, snapshot: snapshot, model: settings.provider.model
        )
        resetFlowForAnalysis()
        selectedTab = .stream
        analysisPhase = .preparing
        statusLine = "Run \(runID.shortPrefix) 分析中…（\(snapshot.series.displaySummary) · \(settings.provider.model)）"
        analysisStartedAt = Date()
        analysisElapsedText = "00:00"
        // Session-local follow-up counter resets for the new run; archive retains history.
        followupCount = 0

        // Live Reasoning Stream is progress only; Analysis Trace is the durable evidence chain.
        stream.appendNotice(
            "【实时推理流】用于进度与检查，不是完整证据链。\n"
            + "【Analysis Trace】完整快照、提示、原始响应、校验与程序覆盖将落盘为可读 JSON（Schema \(TraceSchemaVersion.current)）。\n"
            + analysisContextLine
        )
        if let link {
            switch link.kind {
            case .reanalysis:
                stream.appendNotice(
                    "【Reanalysis Run】链接父 Run \(link.parentRunID.shortPrefix)；"
                    + "使用新 Analysis Snapshot。旧运行与 Follow-up Event 已归档保留"
                    + "（\(archivedRunCount) 次运行 / \(archivedFollowUpCount) 条追问）。"
                )
            case .alternativeModel:
                stream.appendNotice(
                    "【Alternative-Model Run】复用父 Run \(link.parentRunID.shortPrefix) 的 Analysis Snapshot；"
                    + "独立 Strategy Version：\(childStrategy.displaySummary)。不合并结果。"
                )
            }
        }
        if archivedRunCount > 0 {
            stream.appendNotice(
                "【历史证据】归档中有 \(archivedRunCount) 次 Analysis Run、\(archivedFollowUpCount) 条 Follow-up Event（不可被重新分析清空）。"
            )
        }

        let cancel = CancelToken()
        analysisCancel = cancel
        let currentSettings = settings
        let boundSnapshot = snapshot
        let trackingTokenBudgetLimit = currentRunTrackingSessionID == nil
            ? nil
            : trackingController.remainingTokenAllowance
        let callbacks = StreamCallbacks(
            onEvent: { [weak self] ev in
                Task { @MainActor in self?.handleOrchestratorEvent(ev) }
            },
            onReasoningToken: { [weak self] stage, tok in
                Task { @MainActor in
                    self?.stream.appendReasoning(label: StreamViewModel.label(for: stage), tok)
                }
            },
            onContentToken: { [weak self] stage, tok in
                Task { @MainActor in
                    self?.stream.appendContent(label: StreamViewModel.label(for: stage), tok)
                }
            },
            onRoundRecorded: { [weak self] round in
                Task { @MainActor in self?.rounds.append(round) }
            },
            onUsage: { [weak self] usage in
                Task { @MainActor in
                    self?.totalUsage = usage
                    self?.ledger.setTotal(usage)
                }
            }
        )
        analysisTask = Task { [weak self] in
            let orchestrator = TwoStageOrchestrator()
            let outcome = await orchestrator.submit(
                snapshot: boundSnapshot,
                settings: currentSettings,
                cancel: cancel,
                callbacks: callbacks,
                runID: runID,
                tokenBudgetLimit: trackingTokenBudgetLimit
            )
            await MainActor.run {
                self?.finishAnalysis(outcome: outcome, frame: frame, cancel: cancel)
            }
        }
    }

    /// Copy Data-Quality No-Plan explanation to the pasteboard when present.
    func copyDataQualityNoPlan() {
        guard let noPlan = dataQualityNoPlan else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(noPlan.copyableExplanation, forType: .string)
        setStatus("已复制 Data-Quality No-Plan 说明", level: .info)
    }

    private func handleOrchestratorEvent(_ event: OrchestratorEvent) {
        switch event {
        case .runCreated(let id):
            currentRunID = id
            if let snap = currentAnalysisSnapshot {
                analysisContextLine = AnalysisRunIdentityLine.make(
                    runID: id, snapshot: snap, model: settings.provider.model
                )
            }
        case .insufficientData(let msg):
            reportFailure("K线数据不足：\(msg)")
        case .stage1Started:
            analysisPhase = .stage1
            setFlowStep(2, status: .active, caption: "分析中…")
            stream.beginStage(.stage1)
            statusLine = runStatusPrefix() + "阶段一分析中…"
        case .stage1Retry(let attempt, let reason):
            setStatus(runStatusPrefix() + "阶段一重试 #\(attempt)：\(reason)", level: .warn)
            stream.appendNotice("【阶段一重试 #\(attempt)】\(reason)")
            pauseKeepAnalysisIfRetrying(attempt: attempt)
        case .stage1Failed(let msg):
            setFlowStep(2, status: .error, caption: "失败")
            reportFailure("阶段一失败：\(msg)")
        case .stage1Done:
            setFlowStep(2, status: .done, caption: "已完成")
            statusLine = runStatusPrefix() + "阶段一完成"
            // Honest progress: if no reasoning tokens arrived, do not invent private thoughts.
            if !stream.segments.contains(where: { $0.kind == .reasoning && $0.label == "阶段一" }) {
                stream.appendNotice("【阶段一】模型未提供独立推理内容；仅显示阶段进度与正文。")
            }
        case .stage2Started(let files):
            analysisPhase = .stage2
            strategyFiles = files
            setFlowStep(3, status: .active, caption: "分析中…")
            stream.beginStage(.stage2)
            statusLine = runStatusPrefix() + "阶段二分析中…"
        case .stage2Retry(let attempt, let reason):
            setStatus(runStatusPrefix() + "阶段二重试 #\(attempt)：\(reason)", level: .warn)
            pauseKeepAnalysisIfRetrying(attempt: attempt)
            stream.appendNotice("【阶段二重试 #\(attempt)】\(reason)")
        case .stage2Failed(let msg):
            setFlowStep(3, status: .error, caption: "失败")
            reportFailure("阶段二失败：\(msg)")
        case .stage2Done:
            setFlowStep(3, status: .done, caption: "已完成")
            statusLine = runStatusPrefix() + "阶段二完成"
            if !stream.segments.contains(where: { $0.kind == .reasoning && $0.label == "阶段二" }) {
                stream.appendNotice("【阶段二】模型未提供独立推理内容；仅显示阶段进度与正文。")
            }
        case .recordSaved(let url):
            recordURL = url
        case .cancelled:
            statusLine = runStatusPrefix() + "分析已取消"
        }
    }

    private func runStatusPrefix() -> String {
        if let id = currentRunID { return "Run \(id.shortPrefix) · " }
        return ""
    }

    private func finishAnalysis(outcome: AnalysisOutcome, frame: KlineFrame, cancel: CancelToken) {
        analysisTask = nil
        self.outcome = outcome
        if let id = outcome.runID { currentRunID = id }
        if let snap = outcome.snapshot { currentAnalysisSnapshot = snap }
        if recordURL == nil { recordURL = outcome.recordURL }

        let terminal = outcome.terminalStatus
            ?? (cancel.isCancelled || outcome.errorMessage == "已取消" ? .cancelled
                : (outcome.errorMessage != nil ? .failed : .succeeded))
        currentRunTerminalStatus = terminal

        if let snap = currentAnalysisSnapshot, let id = currentRunID {
            analysisContextLine = AnalysisRunIdentityLine.make(
                runID: id, snapshot: snap, model: settings.provider.model, terminalStatus: terminal
            )
        }

        // Cancelled / failed: never promote partial stage output as a completed conclusion.
        if terminal == .cancelled || cancel.isCancelled {
            display = nil
            analysisPhase = .idle
            decisionBadge = "已取消"
            stream.phaseTitle = "已取消"
            statusLine = runStatusPrefix() + "分析已取消（Analysis Trace 已保留，未被后续重试覆盖）"
            if let url = outcome.recordURL {
                stream.appendNotice("【Analysis Trace】已写入：\(url.lastPathComponent)")
            }
            sealCurrentRunIntoArchive(outcome: outcome, terminal: .cancelled)
            accountTrackingRun(outcome: outcome, validationFailed: false)
            resumeChart()
            return
        }

        if terminal == .failed || outcome.errorMessage != nil {
            let err = outcome.errorMessage ?? "分析失败"
            display = nil
            analysisPhase = .failed(err)
            decisionBadge = "失败"
            for i in flowSteps.indices where flowSteps[i].status == .active {
                flowSteps[i].status = .error
                flowSteps[i].caption = "失败"
            }
            stream.phaseTitle = "分析失败"
            if let url = outcome.recordURL {
                stream.appendNotice("【Analysis Trace】失败记录已写入：\(url.lastPathComponent)（不可覆盖）")
            }
            sealCurrentRunIntoArchive(outcome: outcome, terminal: .failed)
            let isValidationFailure = keepAnalysisPausedByRetry || err.localizedCaseInsensitiveContains("校验")
            accountTrackingRun(outcome: outcome, validationFailed: isValidationFailure)
            reportFailure(err)
            return
        }

        // ── 仅 succeeded 才扇出完整结论 ──────────────────────────────────
        if !outcome.strategyFiles.isEmpty { strategyFiles = outcome.strategyFiles }
        lastTraderPlan = nil
        showTraderPlanEditor = false
        let d = AnalysisDisplay(outcome: outcome)
        display = d
        analysisPhase = .done
        stream.phaseTitle = "分析完成"
        stream.followupEnabled = true
        setFlowStep(2, status: .done, caption: "已完成")
        setFlowStep(3, status: .done, caption: "已完成")
        setFlowStep(4, status: .active, caption: "可追问")

        summary = SummaryMetrics(
            trend: d.summaryTrend,
            currentCycle: d.summaryCycle,
            nextCycle: d.summaryNextCycle,
            support: d.summarySupport,
            resistance: d.summaryResistance
        )
        if d.hasOrder {
            decisionBadge = "方案: \(d.orderType)"
            currentPlanSnapshotK1UTCMs = outcome.snapshot?.k1OpenTimeUTCMs
                ?? currentAnalysisSnapshot?.k1OpenTimeUTCMs
        } else if let src = d.noPlanSource {
            decisionBadge = "无方案 · \(src.displayLabel)"
            currentPlanSnapshotK1UTCMs = nil
        } else {
            decisionBadge = "决策: \(d.orderType)"
            currentPlanSnapshotK1UTCMs = nil
        }
        if let snap = currentAnalysisSnapshot, let id = currentRunID {
            analysisContextLine = AnalysisRunIdentityLine.make(
                runID: id, snapshot: snap, model: settings.provider.model, terminalStatus: .succeeded
            )
        }

        // Follow-up Event session: grounded on this run's original Analysis Snapshot only.
        if let snap = currentAnalysisSnapshot, let runID = currentRunID {
            let chatRecord = JSONValue.object([
                "meta": .object([
                    "run_id": .string(runID.value),
                    "timestamp_local_ms": .number(Double(frame.snapshotTsLocalMs)),
                    "symbol": .string(frame.symbol),
                    "timeframe": .string(frame.timeframe),
                    "bar_count": .number(Double(frame.bars.count)),
                    "decision_stance": .string(settings.general.decisionStance.rawValue),
                    "model": .string(settings.provider.model),
                    "snapshot_k1_open_time_utc_ms": .number(snap.k1OpenTimeUTCMs),
                    "market_series_identity": .string(snap.series.identityKey),
                ]),
                "stage1_diagnosis": outcome.stage1 ?? .null,
                "stage2_decision": outcome.stage2 ?? .null,
            ])
            chatSession = FreeChatSession(
                record: chatRecord,
                sourceSnapshot: snap,
                settings: settings,
                sourceRunID: runID
            )
        }

        // Archive succeeded/failed terminal run as history evidence (before any further reanalysis).
        sealCurrentRunIntoArchive(outcome: outcome, terminal: terminal)
        if let runID = currentRunID ?? outcome.runID,
           let snapshot = currentAnalysisSnapshot ?? outcome.snapshot,
           let stage2 = outcome.stage2,
           let strategy = currentStrategyVersion {
            let replayPlan: ReplayPlanInput?
            if d.hasReferenceTradingPlan,
               let entry = d.entry, let stop = d.sl, let tp1 = d.tp1 {
                replayPlan = ReplayPlanInput.fromReference(
                    orderType: d.orderType,
                    direction: d.direction,
                    entry: entry,
                    stop: stop,
                    tp1: tp1,
                    tp2: d.tp2
                )
            } else {
                replayPlan = nil
            }
            let update = analysisEvidence.register(
                runID: runID,
                snapshot: snapshot,
                strategyVersion: strategy,
                stage2: stage2,
                replayPlan: replayPlan,
                sourceTraceURL: outcome.recordURL
            )
            applyAnalysisEvidenceUpdate(update)
        }

        // Tracking Session accounting (budget may pause further auto-runs).
        accountTrackingRun(outcome: outcome, validationFailed: false)

        if let url = outcome.recordURL {
            stream.appendNotice(
                "【Analysis Trace】已落盘 \(url.lastPathComponent)（Schema \(TraceSchemaVersion.current)，可读 JSON，非加密）"
            )
        }
        if let notice = d.immediateNotice {
            stream.appendNotice("【Immediate Opportunity Notice】\(notice.reason)")
        }
        if let conflict = d.analysisConflict {
            stream.appendNotice("【Analysis Conflict】\(conflict.reason)")
        }
        if !d.forecastConflictNote.isEmpty {
            stream.appendNotice("【Forecast Conflict】\(d.forecastConflictNote)")
        }

        // 参考方案提醒：提示音 + 切"决策"页（采纳 ≠ 执行）
        if selectedTab == .stream { selectedTab = .decision }
        if d.hasOrder, settings.general.alertOnOrderOpportunity {
            NSSound.beep()
            if !NSApp.isActive { NSApp.requestUserAttention(.informationalRequest) }
            statusLine = runStatusPrefix()
                + "参考方案：\(d.orderType) \(d.direction)（模型置信度 \(d.tradeConfidence.map(String.init) ?? "—")/100，未校准）"
            lastErrorText = nil
        } else if let src = d.noPlanSource {
            statusLine = runStatusPrefix() + "分析完成：无方案（\(src.displayLabel)）"
            lastErrorText = nil
        } else {
            statusLine = runStatusPrefix() + "分析完成：\(d.orderType)"
            lastErrorText = nil
        }

        // Same completion fan-out as alert sound; fixed copy only (no plan prices).
        LocalOpportunityNotifier.notifyImmediateOpportunityIfNeeded(
            settingEnabled: settings.general.notifyOnImmediateOpportunity,
            hasImmediateNotice: d.immediateNotice != nil
        )

        if settings.general.autoResumeChartAfterAnalysis {
            resumeChart()
        }

        // Tracking Session: schedule next bar only when session is active and budget remains.
        // Missed bars during pause/rate-limit are never backfilled.
        let trackingAllows = trackingController.canStartRun(
            bindingSeriesIdentityKey: activeSeriesIdentityKey
        )
        if trackingAllows, !keepAnalysisPausedByRetry,
           let forming = latestRawBars.first(where: { !$0.closed }) {
            pendingWaitSubmit = true
            waitFormingTs = forming.tsOpen
            trackingController.setNextTriggerBar(openTimeUTCMs: forming.tsOpen)
            TrackingSessionStore.save(trackingController.persistedState())
            publishTrackingStatus()
            analysisPhase = .waitingBarClose(
                secondsUntilBarCloses(tsOpenMs: forming.tsOpen, timeframe: subscribedTimeframe ?? selectedTimeframe, nowMs: nil) ?? 0
            )
        }
    }

    /// Attribute exactly one terminal Analysis Run to the Tracking Session that authorized it.
    /// The association survives a mid-run pause so usage cannot disappear from the budget.
    private func accountTrackingRun(outcome: AnalysisOutcome, validationFailed: Bool) {
        guard let sessionID = currentRunTrackingSessionID,
              trackingController.session?.id == sessionID else { return }

        var effect = trackingController.recordCompletedRun(
            usage: outcome.usage,
            validationFailed: validationFailed
        )
        if outcome.errorMessage?.contains("剩余 Token 预算不足") == true {
            let budgetEffect = trackingController.pauseForPolicy(reason: .budgetExhaustedTokens)
            if budgetEffect.didPause { effect = budgetEffect }
        }
        applyTrackingEffect(effect)
        currentRunTrackingSessionID = nil

        if trackingController.session?.status == .paused {
            stream.appendNotice(
                "【Tracking Session 已暂停】\(trackingController.session?.pauseReason?.displayLabel ?? "预算或故障")"
            )
        }
    }

    /// Seal the focused run into the archive without deleting prior evidence.
    private func sealCurrentRunIntoArchive(outcome: AnalysisOutcome, terminal: AnalysisRunTerminalStatus) {
        guard let id = currentRunID ?? outcome.runID,
              let snap = currentAnalysisSnapshot ?? outcome.snapshot else { return }
        // Avoid double-archiving the same run id.
        if runArchive.entry(for: id) != nil { return }
        var run = AnalysisRun(
            id: id,
            snapshot: snap,
            modelID: currentStrategyVersion?.modelID ?? settings.provider.model,
            baseURL: currentStrategyVersion?.baseURL ?? settings.provider.baseURL,
            decisionStance: currentStrategyVersion?.decisionStance
                ?? settings.general.decisionStance.rawValue,
            startedAtUTC: analysisStartedAt ?? Date()
        )
        run.finish(terminal)
        let strategy = currentStrategyVersion ?? StrategyVersion.from(settings: settings)
        runArchive.append(AnalysisRunArchive.Entry(
            run: run,
            strategyVersion: strategy,
            link: currentRunLink,
            followUpEvents: [],
            stage1Diagnosis: outcome.stage1,
            stage2Decision: outcome.stage2,
            recordURL: outcome.recordURL
        ))
        persistRunArchive()
        archivedRunCount = runArchive.count
        archivedFollowUpCount = runArchive.allFollowUpEvents.count
        if let link = currentRunLink, link.kind == .alternativeModel {
            compareArchivedRuns(runID1: link.parentRunID, runID2: id)
        }
    }

    /// Apply coordinator update: panel value + typed notices → Live Reasoning Stream.
    private func applyAnalysisEvidenceUpdate(_ update: AnalysisEvidenceUpdate) {
        analysisEvidenceView = update.view
        for notice in update.notices {
            stream.appendNotice(EvidenceNoticePresentation.zh(notice))
        }
    }

    /// Evaluation-panel Human Cycle Correction entry (third coordinator call site).
    func applyHumanCycleCorrection(
        runID: AnalysisRunID,
        correctedCycle: MarketCycleClass,
        note: String
    ) {
        let update = analysisEvidence.applyHumanCycleCorrection(
            runID: runID,
            correctedCycle: correctedCycle,
            note: note
        )
        applyAnalysisEvidenceUpdate(update)
    }

    /// Move any still-focused completed run into the archive before starting a new one.
    /// Follow-up Events are already appended to the archive on each send when the run is sealed.
    private func archiveCurrentRunIfNeeded() {
        if let id = currentRunID,
           runArchive.entry(for: id) == nil,
           let terminal = currentRunTerminalStatus,
           let snap = currentAnalysisSnapshot {
            var run = AnalysisRun(
                id: id,
                snapshot: snap,
                modelID: currentStrategyVersion?.modelID ?? settings.provider.model,
                baseURL: currentStrategyVersion?.baseURL ?? settings.provider.baseURL,
                decisionStance: currentStrategyVersion?.decisionStance
                    ?? settings.general.decisionStance.rawValue,
                startedAtUTC: analysisStartedAt ?? Date()
            )
            run.finish(terminal)
            let strategy = currentStrategyVersion ?? StrategyVersion.from(settings: settings)
            runArchive.append(AnalysisRunArchive.Entry(
                run: run,
                strategyVersion: strategy,
                link: currentRunLink,
                followUpEvents: [],
                stage1Diagnosis: outcome?.stage1,
                stage2Decision: outcome?.stage2,
                recordURL: recordURL
            ))
            persistRunArchive()
            archivedRunCount = runArchive.count
        }
        archivedFollowUpCount = runArchive.allFollowUpEvents.count
    }

    func cancelAnalysis() {
        pendingWaitSubmit = false
        waitFormingTs = nil
        analysisCancel?.cancel()
        analysisTask?.cancel()
        if analysisPhase.isRunning {
            analysisPhase = .idle
            decisionBadge = ""
            statusLine = "分析已取消"
        }
    }

    // MARK: - 图表冻结/恢复

    func resumeChart() {
        isChartFrozen = false
        if let live = liveFrame { currentFrame = live }
        chartFitTrigger += 1
    }

    /// [图表实时更新]（仅冻结时可用）：解除冻结但保留决策叠加
    func resumeLiveChart() {
        isChartFrozen = false
        if let live = liveFrame { currentFrame = live }
    }

    // MARK: - 追问

    func sendFollowup() {
        let text = stream.followupInput.trimmingCharacters(in: .whitespacesAndNewlines)
        // Follow-up uses FreeChatSession's frozen source snapshot only — never liveFrame.
        guard !text.isEmpty, let session = chatSession else { return }
        // 双闸门：streaming 标志 + 任务句柄。前者由追问任务自己在结束时放开，
        // 后者防止标志被意外清掉时仍然并发起第二个 send。
        guard !stream.followupStreaming, followupTask == nil else { return }
        stream.followupInput = ""
        stream.beginFollowup(userText: text)
        followupCount += 1
        setFlowStep(4, status: .active, caption: "追问中…")
        let cancel = CancelToken()
        followupCancel = cancel
        followupTask = Task { [weak self] in
            do {
                let result = try await session.send(
                    userText: text,
                    cancel: cancel,
                    onReasoning: { tok in
                        Task { @MainActor in self?.stream.appendReasoning(label: "追问", tok) }
                    },
                    onContent: { tok in
                        Task { @MainActor in self?.stream.appendContent(label: "追问", tok) }
                    }
                )
                await MainActor.run {
                    if self?.runArchive.appendFollowUp(result.event) == true {
                        self?.persistRunArchive()
                    }
                    self?.archivedFollowUpCount = self?.runArchive.allFollowUpEvents.count
                        ?? (self?.archivedFollowUpCount ?? 0) + 1
                    // If source run not yet in archive (still focused), event is kept on session
                    // and will be drained on next reanalysis; also keep a side buffer via count.
                    self?.followupTask = nil
                    self?.stream.endFollowup()
                    self?.setFlowStep(4, status: .done, caption: "已回答")
                    self?.stream.appendNotice(
                        "【Follow-up Event】已锚定源快照 fingerprint "
                        + String(result.event.snapshotIdentity.barsFingerprint.prefix(12))
                        + "…（未刷新行情）"
                    )
                }
            } catch {
                let cancelled = (error as? LLMError).map { if case .cancelled = $0 { return true } else { return false } } ?? false
                await MainActor.run {
                    self?.followupTask = nil
                    if !cancelled {
                        self?.stream.appendNotice("【追问失败】\(error.localizedDescription)")
                    }
                    self?.stream.endFollowup()
                    self?.setFlowStep(4, status: cancelled ? .idle : .error,
                                      caption: cancelled ? "已停止" : "追问失败")
                }
            }
        }
    }

    private func persistRunArchive() {
        AnalysisRunArchiveStore.save(runArchive)
    }

    /// 停止追问：只发取消信号，闸门由追问任务自己结束时放开——
    /// 提前放开会让用户在旧任务仍在飞时发起第二次 send。
    func stopFollowup() {
        followupCancel?.cancel()
        followupTask?.cancel()
    }

    // MARK: - 结论可带走（复制 / 定位记录）

    /// 在 Finder 中选中本轮记录（失败轮次也能用，指向 partial JSON）
    func revealRecord() {
        guard let u = recordURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([u])
    }

    func openRecordsFolder() {
        NSWorkspace.shared.open(AppPaths.recordsPendingDir)
    }

    /// 复制结论：把面板上的关键字段整理成可粘进交易日志的纯文本
    func copyConclusion() {
        guard let d = display else { return }
        var lines: [String] = []
        if !analysisContextLine.isEmpty { lines.append(analysisContextLine) }
        lines.append("Reference Trading Plan：\(d.orderType)\(d.direction.isEmpty || d.direction == "—" ? "" : " · " + d.direction)")
        lines.append("生命周期：\(d.planLifecycle.displayLabel)")
        if let src = d.noPlanSource {
            lines.append("No-Plan 来源：\(src.displayLabel)")
        }
        let px = [("入场", d.entry), ("止损", d.sl), ("TP1", d.tp1), ("TP2", d.tp2)]
            .compactMap { name, v -> String? in v == nil ? nil : "\(name) \(formatPrice(v))" }
        if !px.isEmpty { lines.append(px.joined(separator: " | ")) }
        if d.riskRewardText != "—" { lines.append("盈亏比：" + d.riskRewardText) }
        if let c = d.tradeConfidence {
            lines.append("模型置信度 \(c)/100（未校准，非胜率，非方案门槛）")
        }
        if !d.reasoning.isEmpty { lines.append("理由：" + d.reasoning) }
        if let trader = lastTraderPlan {
            lines.append("Trader Plan 采纳：\(trader.adoption.rawValue)")
            if !trader.differences.isEmpty {
                lines.append("差异：" + trader.differences.joined(separator: "；"))
            }
        }
        lines.append("——— 决策支持，不构成投资建议；不记录实际成交或账户盈亏")
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(lines.joined(separator: "\n"), forType: .string)
        setStatus("结论已复制到剪贴板", level: .info)
    }

    func copyImmediateOpportunityNotice() {
        guard let n = display?.immediateNotice else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(n.copyableExplanation, forType: .string)
        setStatus("即时机会提示已复制", level: .info)
    }

    func copyAnalysisConflict() {
        guard let c = display?.analysisConflict else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(c.copyableExplanation, forType: .string)
        setStatus("结论冲突证据已复制", level: .info)
    }

    // MARK: - Plan Adoption（想法采纳 ≠ 执行；不改写 Reference Trading Plan）

    func adoptReferencePlanUnchanged() {
        guard let d = display, d.hasOrder, let runID = currentRunID ?? outcome?.runID else {
            setStatus("没有可采纳的当前 Reference Trading Plan", level: .warn)
            return
        }
        let plan = PlanAdoption.acceptUnchanged(
            runID: runID,
            orderType: d.orderType,
            direction: d.direction,
            entry: d.entry,
            stop: d.sl,
            tp1: d.tp1,
            tp2: d.tp2
        )
        lastTraderPlan = plan
        stream.appendNotice("【Plan Adoption】已记录想法采纳（不表示已下单）。原 Reference Trading Plan 未被改写。")
        setStatus("已记录方案采纳（非执行）", level: .info)
    }

    func presentTraderPlanEditor() {
        guard let d = display, d.hasOrder else {
            setStatus("没有可修改的当前 Reference Trading Plan", level: .warn)
            return
        }
        traderPlanDraftEntry = d.entry.map { formatPrice($0, grouped: false) } ?? ""
        traderPlanDraftStop = d.sl.map { formatPrice($0, grouped: false) } ?? ""
        traderPlanDraftTP1 = d.tp1.map { formatPrice($0, grouped: false) } ?? ""
        traderPlanDraftTP2 = d.tp2.map { formatPrice($0, grouped: false) } ?? ""
        showTraderPlanEditor = true
    }

    /// Persist user-modified levels as a new immutable Trader Plan (source reference unchanged).
    func commitTraderPlanModification() {
        guard let d = display, d.hasOrder, let runID = currentRunID ?? outcome?.runID else { return }
        let modEntry = Double(traderPlanDraftEntry)
        let modStop = Double(traderPlanDraftStop)
        let modTP1 = Double(traderPlanDraftTP1)
        let modTP2 = Double(traderPlanDraftTP2)
        let plan = PlanAdoption.modifyAsTraderPlan(
            runID: runID,
            reference: (d.orderType, d.direction, d.entry, d.sl, d.tp1, d.tp2),
            modified: (d.orderType, d.direction, modEntry, modStop, modTP1, modTP2)
        )
        lastTraderPlan = plan
        showTraderPlanEditor = false
        // Reference display stays as original model proposal.
        stream.appendNotice(
            "【Trader Plan】已另存不可变交易者方案（差异 \(plan.differences.count) 项）。原 Reference Trading Plan 未被改写；不记录实际成交。"
        )
        setStatus("已保存 Trader Plan（非执行）", level: .info)
    }

    func rejectReferencePlan() {
        guard let runID = currentRunID ?? outcome?.runID else { return }
        lastTraderPlan = PlanAdoption.reject(runID: runID)
        showTraderPlanEditor = false
        stream.appendNotice("【Plan Adoption】交易者拒绝参考方案。不表示账户操作。")
        setStatus("已记录拒绝（非执行）", level: .info)
    }

    /// 复制整包调试信息（各轮 system/user/原始回复/校验信息 + 最近失败）
    func copyDebugBundle() {
        var out: [String] = []
        for (i, r) in rounds.enumerated() {
            out.append("======== 轮次 #\(i + 1) \(r.stage == .stage1 ? "阶段一 诊断" : "阶段二 决策") ========")
            out.append("---- SYSTEM ----\n" + r.systemPrompt)
            out.append("---- USER ----\n" + r.userPrompt)
            out.append("---- RAW RESPONSE ----\n" + r.rawResponse)
            if !r.validationInfo.isEmpty { out.append("---- 校验 ----\n" + r.validationInfo) }
        }
        if let e = lastErrorText { out.append("======== 最近失败 ========\n" + e) }
        if out.isEmpty { out.append("（本轮没有可导出的请求记录）") }
        let text = MaskSecret.sanitize(out.joined(separator: "\n\n"), apiKey: settings.provider.apiKey)
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        setStatus("调试信息已复制（\(rounds.count) 轮）", level: .info)
    }

    // MARK: - FlowBar

    private func setFlowStep(_ index: Int, status: FlowStepStatus, caption: String) {
        guard flowSteps.indices.contains(index) else { return }
        flowSteps[index].status = status
        flowSteps[index].caption = caption
    }

    private func resetFlowForAnalysis() {
        flowSteps = WorkbenchViewModel.defaultFlowSteps
        setFlowStep(0, status: .done, caption: "已连接")
        setFlowStep(1, status: .done, caption: "已冻结")
        setFlowStep(2, status: .active, caption: "准备中…")
    }
}
