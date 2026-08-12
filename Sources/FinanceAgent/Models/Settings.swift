import Foundation

/// 与稳定的 settings.json 结构兼容（extra 字段忽略）。
/// api_key 迁往 Keychain，settings.json 中该字段保存为空串。
struct ProviderSettings: Codable, Equatable {
    var model: String = "deepseek-v4-flash"
    var baseURL: String = "https://api.deepseek.com"
    var apiKey: String = "" // 运行态由 Keychain 填充，落盘置空
    var thinking: Bool = true
    var reasoningEffort: String = "high" // low|medium|high|max
    var contextWindow: Int = 128_000
    /// Runtime-only completion cap used by bounded Tracking Sessions. Never persisted.
    var maxOutputTokensOverride: Int? = nil

    enum CodingKeys: String, CodingKey {
        case model, thinking
        case baseURL = "base_url"
        case reasoningEffort = "reasoning_effort"
        case contextWindow = "context_window"
    }
}

enum DecisionStance: String, Codable, CaseIterable {
    case conservative, balanced, aggressive
    case extremeAggressive = "extreme_aggressive"

    var label: String {
        switch self {
        case .conservative: return "保守"
        case .balanced: return "均衡"
        case .aggressive: return "激进"
        case .extremeAggressive: return "极度激进"
        }
    }
}

struct GeneralSettings: Codable, Equatable {
    var analysisBarCount: Int = 100 // 2..5000，仅已收盘
    var refreshIntervalMs: Int = 1000
    var contextWarningThresholdPct: Double = 80
    /// Default Market Data Provider for a fresh install (Official / Binance).
    var lastDataSource: String = MarketDataProviderID.binance
    var lastTradingviewExchange: String = "" // 空 = 自动探测
    var lastSymbol: String = "XAUUSD"
    var lastTimeframe: String = "15m"
    var alertOnOrderOpportunity: Bool = true
    /// macOS local notification on Immediate Opportunity Notice (default on; no prices in copy).
    var notifyOnImmediateOpportunity: Bool = true
    var incrementalMaxNewBars: Int = 10
    var decisionStance: DecisionStance = .balanced
    var streamPaneFontPt: Double = 11
    var chartSeqLabelFontPt: Double = 11
    var autoResumeChartAfterAnalysis: Bool = true
    /// Preference: user wants Continuous Tracking. Actual lifecycle is Tracking Session (ADR-0033).
    /// Default off; enabling requires max run count + token budget and a Series Binding.
    var keepAnalysis: Bool = false
    /// Required Tracking Budget: max Analysis Runs per Tracking Session (≥ 1).
    var trackingMaxRunCount: Int = 20
    /// Required Tracking Budget: max total tokens per Tracking Session (≥ 1).
    var trackingTokenBudget: Int = 500_000
    /// Optional estimated-cost cap; only used when price table fields are set.
    var trackingEstimatedCostCap: Double? = nil
    /// User-supplied prompt price per 1M tokens; nil ⇒ cost not displayed/set.
    var trackingPricePromptPerMillion: Double? = nil
    /// User-supplied completion price per 1M tokens; nil ⇒ cost not displayed/set.
    var trackingPriceCompletionPerMillion: Double? = nil
    var decisionConfidenceThreshold: Int = 40
    var enableNextBarPrediction: Bool = false
    var structureFlipCooldownBars: Int = 3
    /// 用户自定义/收藏的品种代码（支持 `EXCHANGE:CODE` 形式）
    var customSymbols: [String] = []

    /// Build optional TokenPriceTable only when both unit prices are supplied.
    var trackingPriceTable: TokenPriceTable? {
        guard let p = trackingPricePromptPerMillion, let c = trackingPriceCompletionPerMillion,
              p >= 0, c >= 0 else { return nil }
        return TokenPriceTable(promptPerMillion: p, completionPerMillion: c)
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = GeneralSettings()
        analysisBarCount = (try? c.decode(Int.self, forKey: .analysisBarCount)) ?? d.analysisBarCount
        refreshIntervalMs = (try? c.decode(Int.self, forKey: .refreshIntervalMs)) ?? d.refreshIntervalMs
        contextWarningThresholdPct = (try? c.decode(Double.self, forKey: .contextWarningThresholdPct))
            ?? d.contextWarningThresholdPct
        lastDataSource = (try? c.decode(String.self, forKey: .lastDataSource)) ?? d.lastDataSource
        lastTradingviewExchange = (try? c.decode(String.self, forKey: .lastTradingviewExchange))
            ?? d.lastTradingviewExchange
        lastSymbol = (try? c.decode(String.self, forKey: .lastSymbol)) ?? d.lastSymbol
        lastTimeframe = (try? c.decode(String.self, forKey: .lastTimeframe)) ?? d.lastTimeframe
        alertOnOrderOpportunity = (try? c.decode(Bool.self, forKey: .alertOnOrderOpportunity))
            ?? d.alertOnOrderOpportunity
        notifyOnImmediateOpportunity = (try? c.decode(Bool.self, forKey: .notifyOnImmediateOpportunity))
            ?? d.notifyOnImmediateOpportunity
        incrementalMaxNewBars = (try? c.decode(Int.self, forKey: .incrementalMaxNewBars))
            ?? d.incrementalMaxNewBars
        decisionStance = (try? c.decode(DecisionStance.self, forKey: .decisionStance)) ?? d.decisionStance
        streamPaneFontPt = (try? c.decode(Double.self, forKey: .streamPaneFontPt)) ?? d.streamPaneFontPt
        chartSeqLabelFontPt = (try? c.decode(Double.self, forKey: .chartSeqLabelFontPt))
            ?? d.chartSeqLabelFontPt
        autoResumeChartAfterAnalysis = (try? c.decode(Bool.self, forKey: .autoResumeChartAfterAnalysis))
            ?? d.autoResumeChartAfterAnalysis
        keepAnalysis = (try? c.decode(Bool.self, forKey: .keepAnalysis)) ?? d.keepAnalysis
        trackingMaxRunCount = (try? c.decode(Int.self, forKey: .trackingMaxRunCount))
            ?? d.trackingMaxRunCount
        trackingTokenBudget = (try? c.decode(Int.self, forKey: .trackingTokenBudget))
            ?? d.trackingTokenBudget
        trackingEstimatedCostCap = try? c.decodeIfPresent(Double.self, forKey: .trackingEstimatedCostCap)
        trackingPricePromptPerMillion = try? c.decodeIfPresent(Double.self, forKey: .trackingPricePromptPerMillion)
        trackingPriceCompletionPerMillion = try? c.decodeIfPresent(
            Double.self, forKey: .trackingPriceCompletionPerMillion
        )
        decisionConfidenceThreshold = (try? c.decode(Int.self, forKey: .decisionConfidenceThreshold))
            ?? d.decisionConfidenceThreshold
        enableNextBarPrediction = (try? c.decode(Bool.self, forKey: .enableNextBarPrediction))
            ?? d.enableNextBarPrediction
        structureFlipCooldownBars = (try? c.decode(Int.self, forKey: .structureFlipCooldownBars))
            ?? d.structureFlipCooldownBars
        customSymbols = (try? c.decode([String].self, forKey: .customSymbols)) ?? d.customSymbols
    }

    enum CodingKeys: String, CodingKey {
        case customSymbols = "custom_symbols"
        case analysisBarCount = "analysis_bar_count"
        case refreshIntervalMs = "refresh_interval_ms"
        case contextWarningThresholdPct = "context_warning_threshold_pct"
        case lastDataSource = "last_data_source"
        case lastTradingviewExchange = "last_tradingview_exchange"
        case lastSymbol = "last_symbol"
        case lastTimeframe = "last_timeframe"
        case alertOnOrderOpportunity = "alert_on_order_opportunity"
        case notifyOnImmediateOpportunity = "notify_on_immediate_opportunity"
        case incrementalMaxNewBars = "incremental_max_new_bars"
        case decisionStance = "decision_stance"
        case streamPaneFontPt = "stream_pane_font_pt"
        case chartSeqLabelFontPt = "chart_seq_label_font_pt"
        case autoResumeChartAfterAnalysis = "auto_resume_chart_after_analysis"
        case keepAnalysis = "keep_analysis"
        case trackingMaxRunCount = "tracking_max_run_count"
        case trackingTokenBudget = "tracking_token_budget"
        case trackingEstimatedCostCap = "tracking_estimated_cost_cap"
        case trackingPricePromptPerMillion = "tracking_price_prompt_per_million"
        case trackingPriceCompletionPerMillion = "tracking_price_completion_per_million"
        case decisionConfidenceThreshold = "decision_confidence_threshold"
        case enableNextBarPrediction = "enable_next_bar_prediction"
        case structureFlipCooldownBars = "structure_flip_cooldown_bars"
    }
}

struct PromptSettings: Codable, Equatable {
    var stage2LoadFullStrategyLibrary: Bool = false
    var stage1InjectPatternBriefs: Bool = true

    enum CodingKeys: String, CodingKey {
        case stage2LoadFullStrategyLibrary = "stage2_load_full_strategy_library"
        case stage1InjectPatternBriefs = "stage1_inject_pattern_briefs"
    }
}

struct ValidationSettings: Codable, Equatable {
    var retryEnabled: Bool = true
    /// Contract retries only; product hard-cap is ProgramSafetyGate.maxContractRetries (2).
    var retryMax: Int = 2
    var retryMaxSemantic: Int = 1
    var retryStage2: Bool = true

    enum CodingKeys: String, CodingKey {
        case retryEnabled = "retry_enabled"
        case retryMax = "retry_max"
        case retryMaxSemantic = "retry_max_semantic"
        case retryStage2 = "retry_stage2"
    }
}

struct TradingViewAccount: Codable, Equatable {
    var username: String = ""
    // 密码存 Keychain
}

struct AppSettings: Codable, Equatable {
    /// LLM model connection settings (API Key path). **Not** market-data provider order.
    var provider = ProviderSettings()
    var general = GeneralSettings()
    var prompt = PromptSettings()
    var validation = ValidationSettings()
    var tradingview = TradingViewAccount()
    /// Per-market primary/backup Market Data Provider order (ADR-0010/0041: prompt only).
    /// Independent of `ProviderSettings`. Ticket 10 may reorder without code changes.
    var marketProviderOrder = MarketProviderPreferenceOrder.defaults
    /// Runtime enablement of portfolio providers (Issue #5 / PHASE2 §数据源默认值).
    /// Fresh `AppSettings()` → Official-only; missing JSON key → all enabled (upgrade path).
    var marketProviderEnablement = MarketProviderEnablement.freshInstallDefaults

    // 宽容解码：任一分组缺失/损坏时用默认值
    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        provider = (try? c.decode(ProviderSettings.self, forKey: .provider)) ?? ProviderSettings()
        general = (try? c.decode(GeneralSettings.self, forKey: .general)) ?? GeneralSettings()
        prompt = (try? c.decode(PromptSettings.self, forKey: .prompt)) ?? PromptSettings()
        validation = (try? c.decode(ValidationSettings.self, forKey: .validation)) ?? ValidationSettings()
        tradingview = (try? c.decode(TradingViewAccount.self, forKey: .tradingview)) ?? TradingViewAccount()
        marketProviderOrder = (try? c.decode(MarketProviderPreferenceOrder.self, forKey: .marketProviderOrder))
            ?? MarketProviderPreferenceOrder.defaults
        // Absent key: preserve pre-Issue-#5 behavior (all sources on). Do not silently lock upgrades to Binance-only.
        if c.contains(.marketProviderEnablement) {
            marketProviderEnablement =
                (try? c.decode(MarketProviderEnablement.self, forKey: .marketProviderEnablement))
                ?? .allPortfolioEnabled
        } else {
            marketProviderEnablement = .allPortfolioEnabled
        }
    }
    enum CodingKeys: String, CodingKey {
        case provider, general, prompt, validation, tradingview
        case marketProviderOrder = "market_provider_order"
        case marketProviderEnablement = "market_providers_enabled"
    }
}

/// 数据目录布局。默认使用仓库根目录（macOS 的上级）。
enum AppPaths {
    /// 数据根目录。独立应用默认自带数据目录；设 FA_DESKTOP_ROOT 可指向任意目录
    /// （例如指向另一份本地数据目录以共用 config/records）。
    static let root: URL = {
        if let env = ProcessInfo.processInfo.environment["FA_DESKTOP_ROOT"], !env.isEmpty {
            return URL(fileURLWithPath: (env as NSString).expandingTildeInPath)
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("FA_desktop")
    }()

    static var configDir: URL { root.appendingPathComponent("config") }
    static var settingsJSON: URL { configDir.appendingPathComponent("settings.json") }
    static var symbolAliasesJSON: URL { configDir.appendingPathComponent("tv_symbol_aliases.json") }
    static var recordsDir: URL { root.appendingPathComponent("records") }
    static var recordsPendingDir: URL { root.appendingPathComponent("records/pending") }
    static var evaluationsDir: URL { root.appendingPathComponent("records/evaluations") }
    static var runArchiveJSON: URL { recordsDir.appendingPathComponent("analysis_run_archive.json") }
    static var tradeRecordsDir: URL { root.appendingPathComponent("trade_records") }
    static var logsDir: URL { root.appendingPathComponent("logs") }

    static func ensureDirs() {
        for d in [configDir, recordsDir, recordsPendingDir, evaluationsDir, tradeRecordsDir, logsDir] {
            try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        }
    }
}

enum SettingsStore {
    static func load() -> AppSettings {
        guard let data = try? Data(contentsOf: AppPaths.settingsJSON),
              let s = try? JSONDecoder().decode(AppSettings.self, from: data)
        else { return AppSettings() }
        var out = s
        out.provider.apiKey = Keychain.read(key: "finance-agent-api-key") ?? ""
        // 兼容已下线的 DeepSeek 模型名，统一到当前默认模型。
        if out.provider.baseURL.contains("deepseek.com"),
           ["deepseek-chat", "deepseek-reasoner"].contains(out.provider.model) {
            out.provider.model = "deepseek-v4-flash"
            save(out)
        }
        return out
    }

    static func save(_ settings: AppSettings) {
        AppPaths.ensureDirs()
        if !settings.provider.apiKey.isEmpty {
            Keychain.write(key: "finance-agent-api-key", value: settings.provider.apiKey)
        }
        var toDisk = settings
        toDisk.provider.apiKey = "" // 永不明文落盘
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        if let data = try? enc.encode(toDisk) {
            try? data.write(to: AppPaths.settingsJSON)
        }
    }
}
