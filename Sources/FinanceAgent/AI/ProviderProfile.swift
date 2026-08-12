import Foundation

/// 服务商种类。用于识别厂商方言（思考参数形式、max_tokens 字段名、是否支持 reasoning_effort 等）。
enum ProviderKind: String, CaseIterable, Sendable {
    case deepseek, openai, grok, kimi, qwen, glm, claude, generic

    var displayName: String {
        switch self {
        case .deepseek: return "DeepSeek"
        case .openai: return "OpenAI"
        case .grok: return "Grok (xAI)"
        case .kimi: return "Kimi (Moonshot)"
        case .qwen: return "通义千问"
        case .glm: return "智谱 GLM"
        case .claude: return "Claude"
        case .generic: return "自定义"
        }
    }

    /// 官方 OpenAI 兼容端点（claude/generic 由用户自填网关地址）。
    var defaultBaseURL: String {
        switch self {
        case .deepseek: return "https://api.deepseek.com"
        case .openai: return "https://api.openai.com/v1"
        case .grok: return "https://api.x.ai/v1"
        case .kimi: return "https://api.moonshot.cn/v1"
        case .qwen: return "https://dashscope.aliyuncs.com/compatible-mode/v1"
        case .glm: return "https://open.bigmodel.cn/api/paas/v4"
        case .claude, .generic: return ""
        }
    }

    var defaultModel: String {
        switch self {
        case .deepseek: return "deepseek-v4-flash"
        case .openai: return "gpt-5.1"
        case .grok: return "grok-4"
        case .kimi: return "kimi-k2-0905-preview"
        case .qwen: return "qwen-plus"
        case .glm: return "glm-4.6"
        case .claude: return "claude-opus-5"
        case .generic: return ""
        }
    }

    /// 设置界面下拉候选；仍允许手填任意模型名。
    var suggestedModels: [String] {
        switch self {
        case .deepseek: return ["deepseek-v4-flash", "deepseek-v4"]
        case .openai: return ["gpt-5.1", "gpt-5.1-mini", "gpt-5", "gpt-5-mini", "o4-mini", "gpt-4o"]
        case .grok: return ["grok-4", "grok-4-fast", "grok-3", "grok-3-mini", "grok-3-mini-fast"]
        case .kimi:
            return ["kimi-k2-0905-preview", "kimi-k2-turbo-preview",
                    "kimi-thinking-preview", "moonshot-v1-128k"]
        case .qwen: return ["qwen-plus", "qwen-max", "qwen-turbo", "qwen-plus-latest"]
        case .glm: return ["glm-4.6", "glm-4.5", "glm-4.5-air"]
        case .claude: return ["claude-opus-5", "claude-sonnet-5", "claude-opus-4-8", "claude-haiku-4-5"]
        case .generic: return []
        }
    }

    /// 上下文窗口默认值（切换服务商时回填，仅用于用量占比提示）。
    var defaultContextWindow: Int {
        switch self {
        case .deepseek: return 128_000
        case .openai: return 400_000
        case .grok: return 256_000
        case .kimi: return 256_000
        case .qwen: return 128_000
        case .glm: return 200_000
        case .claude: return 1_000_000
        case .generic: return 128_000
        }
    }

    /// 按 baseURL 优先、model 名兜底识别厂商。
    static func detect(baseURL: String, model: String) -> ProviderKind {
        let url = baseURL.lowercased()
        if !url.isEmpty {
            if url.contains("deepseek.com") { return .deepseek }
            if url.contains("api.openai.com") { return .openai }
            if url.contains("x.ai") { return .grok }
            if url.contains("moonshot") { return .kimi }
            if url.contains("dashscope") || url.contains("aliyuncs.com") { return .qwen }
            if url.contains("bigmodel.cn") || url.contains("zhipu") { return .glm }
            if url.contains("anthropic.com") { return .claude }
        }
        let m = model.lowercased()
        if m.contains("deepseek") { return .deepseek }
        if m.contains("grok") { return .grok }
        if m.contains("kimi") || m.contains("moonshot") { return .kimi }
        if m.contains("qwen") || m.contains("qwq") { return .qwen }
        if m.contains("glm") { return .glm }
        if m.contains("claude") { return .claude }
        if m.hasPrefix("gpt-") || m.hasPrefix("o1") || m.hasPrefix("o3") || m.hasPrefix("o4") {
            return .openai
        }
        return .generic
    }
}

/// 思考（reasoning）参数的方言形式。
enum ThinkingStyle: String, Sendable {
    /// 不发送任何思考字段（思考能力由模型自身决定）
    case none
    /// DeepSeek：thinking:{type:adaptive} + output_config:{effort}
    case deepseekAdaptive
    /// Anthropic 旧模型（4.5 及更早）：thinking:{type:enabled, budget_tokens}
    case anthropicBudget
    /// Anthropic 新模型（4.6+/5）：thinking:{type:adaptive} + output_config:{effort}
    /// budget_tokens 在这些模型上已移除，发送会返回 400
    case anthropicAdaptive
    /// 智谱 GLM：thinking:{type:enabled|disabled}
    case glmEnabled
    /// 通义千问（DashScope 兼容模式）：顶层 enable_thinking，仅流式有效
    case qwenEnableThinking

    /// 设置界面展示的参数键名。
    var paramLabel: String {
        switch self {
        case .none: return "不发送"
        case .deepseekAdaptive: return "thinking.adaptive+output_config"
        case .anthropicBudget: return "thinking.budget_tokens"
        case .anthropicAdaptive: return "thinking.adaptive+output_config"
        case .glmEnabled: return "thinking.type"
        case .qwenEnableThinking: return "enable_thinking"
        }
    }
}

/// 单个服务商的能力矩阵。请求体组装、前缀链判定与设置界面都以它为唯一来源。
struct ProviderProfile: Sendable, Equatable {
    var kind: ProviderKind
    var supportsReasoningEffort: Bool
    var thinkingStyle: ThinkingStyle
    /// "max_tokens" 或 "max_completion_tokens"
    var maxTokensField: String
    var maxOutputTokens: Int
    var supportsKvPrefixChain: Bool
    /// 恒为 true：本项目绝不发送 temperature/top_p/presence_penalty/frequency_penalty
    var forbidsTemperature: Bool = true

    /// 是否存在可开关的思考能力（否则界面置灰"启用思考"）。
    var supportsThinkingToggle: Bool { thinkingStyle != .none || supportsReasoningEffort }

    /// 是否有独立的思考流（reasoning_content）。OpenAI/Grok 只回正文。
    var emitsReasoningStream: Bool {
        switch kind {
        case .deepseek, .qwen, .glm, .kimi, .claude, .generic: return true
        case .openai, .grok: return false
        }
    }

    /// 把界面上的 low/medium/high/max 映射为该厂商接受的取值。
    func mappedEffort(_ raw: String) -> String {
        let v = raw.trimmingCharacters(in: .whitespaces).lowercased()
        switch kind {
        case .openai:
            switch v {
            case "none", "minimal": return "minimal"
            case "low": return "low"
            case "high", "max", "xhigh": return "high"
            default: return "medium"
            }
        case .grok:
            // xAI 仅接受 low / high
            switch v {
            case "none", "minimal", "low": return "low"
            default: return "high"
            }
        default:
            switch v {
            case "none", "minimal", "low": return "low"
            case "medium": return "medium"
            case "high": return "high"
            case "max", "xhigh": return "max"
            default: return "medium"
            }
        }
    }

    /// DeepSeek output_config.effort 只接受 low/medium/high/max。
    func adaptiveOutputEffort(_ raw: String) -> String {
        let v = raw.trimmingCharacters(in: .whitespaces).lowercased()
        switch v {
        case "none", "minimal", "low": return "low"
        case "medium": return "medium"
        case "high": return "high"
        case "max", "xhigh": return "max"
        default: return "medium"
        }
    }

    /// 界面底部排查用摘要，例如 "识别为 通义千问 · 思考=enable_thinking · max_tokens"。
    func summaryLine(thinkingOn: Bool, effort: String) -> String {
        var parts = ["识别为 \(kind.displayName)"]
        parts.append("思考=" + (thinkingOn ? thinkingStyle.paramLabel : "关闭"))
        if supportsReasoningEffort && thinkingOn {
            parts.append("reasoning_effort=\(mappedEffort(effort))")
        } else {
            parts.append("无 reasoning_effort")
        }
        parts.append("\(maxTokensField)=\(maxOutputTokens)")
        parts.append(emitsReasoningStream ? "思考流=reasoning_content" : "无思考流")
        if supportsKvPrefixChain { parts.append("前缀链缓存") }
        return parts.joined(separator: " · ")
    }

    // MARK: - 构造

    static func detect(_ provider: ProviderSettings) -> ProviderProfile {
        make(
            kind: ProviderKind.detect(baseURL: provider.baseURL, model: provider.model),
            model: provider.model
        )
    }

    static func make(kind: ProviderKind, model: String) -> ProviderProfile {
        let m = model.lowercased()
        switch kind {
        case .deepseek:
            return ProviderProfile(
                kind: kind, supportsReasoningEffort: true, thinkingStyle: .deepseekAdaptive,
                maxTokensField: "max_tokens", maxOutputTokens: 393_216, supportsKvPrefixChain: true
            )
        case .openai:
            let reasoning = isOpenAIReasoningModel(m)
            return ProviderProfile(
                kind: kind, supportsReasoningEffort: true, thinkingStyle: .none,
                // max_completion_tokens 对全部 Chat Completions 模型都可用，
                // 推理模型（gpt-5*/o 系列）则不接受 max_tokens——统一用前者最省事
                maxTokensField: "max_completion_tokens",
                maxOutputTokens: reasoning ? 128_000 : 16_384, supportsKvPrefixChain: false
            )
        case .grok:
            // grok-4 不支持 reasoning_effort（发了会 400）；仅 grok-3-mini 类小模型支持
            return ProviderProfile(
                kind: kind, supportsReasoningEffort: grokSupportsEffort(m), thinkingStyle: .none,
                maxTokensField: "max_tokens", maxOutputTokens: 131_072, supportsKvPrefixChain: false
            )
        case .kimi:
            // 思考能力由模型名决定（kimi-thinking-preview 等），无开关参数
            return ProviderProfile(
                kind: kind, supportsReasoningEffort: false, thinkingStyle: .none,
                maxTokensField: "max_tokens", maxOutputTokens: 32_768, supportsKvPrefixChain: false
            )
        case .qwen:
            return ProviderProfile(
                kind: kind, supportsReasoningEffort: false, thinkingStyle: .qwenEnableThinking,
                maxTokensField: "max_tokens", maxOutputTokens: 16_384, supportsKvPrefixChain: false
            )
        case .glm:
            return ProviderProfile(
                kind: kind, supportsReasoningEffort: false, thinkingStyle: .glmEnabled,
                maxTokensField: "max_tokens", maxOutputTokens: 98_304, supportsKvPrefixChain: false
            )
        case .claude:
            // Claude 4.6 及之后（含 5 系列）用 adaptive；4.5 及更早仍用 budget_tokens
            let m = model.lowercased()
            let usesBudgetDialect = m.contains("-4-5") || m.contains("-4-1") || m.contains("-3-")
            return ProviderProfile(
                kind: kind, supportsReasoningEffort: true,
                thinkingStyle: usesBudgetDialect ? .anthropicBudget : .anthropicAdaptive,
                maxTokensField: "max_tokens",
                maxOutputTokens: m.contains("haiku") ? 64_000 : 128_000,
                supportsKvPrefixChain: false
            )
        case .generic:
            return ProviderProfile(
                kind: kind, supportsReasoningEffort: true, thinkingStyle: .none,
                maxTokensField: "max_tokens", maxOutputTokens: 524_288, supportsKvPrefixChain: false
            )
        }
    }

    /// OpenAI 推理模型（gpt-5*/o1/o3/o4 系列）必须用 max_completion_tokens。
    static func isOpenAIReasoningModel(_ model: String) -> Bool {
        let m = model.lowercased()
        if m.hasPrefix("gpt-5") { return true }
        for p in ["o1", "o3", "o4"] where m == p || m.hasPrefix(p + "-") { return true }
        return false
    }

    /// xAI：仅 grok-3-mini 一类小模型支持 reasoning_effort。
    static func grokSupportsEffort(_ model: String) -> Bool {
        let m = model.lowercased()
        return m.contains("mini")
    }
}
