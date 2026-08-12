import Foundation

/// 单次模型回复。
struct AIReply: Sendable {
    var content: String
    var reasoningContent: String
    var usage: AIUsage
}

enum LLMError: Error, LocalizedError {
    case cancelled
    case http(status: Int, body: String)
    case quotaExhausted(String)
    case badURL(String)
    case transport(String)
    case trackingTokenBudgetInsufficient(String)

    var errorDescription: String? {
        switch self {
        case .cancelled: return "请求已取消"
        case .http(let status, let body): return "HTTP \(status)：\(String(body.prefix(500)))"
        case .quotaExhausted(let m): return "额度耗尽：\(m)"
        case .badURL(let u): return "无效的 base_url：\(u)"
        case .transport(let m): return m
        case .trackingTokenBudgetInsufficient(let m): return m
        }
    }
}

/// 额度耗尽关键词判定。
func isQuotaExhaustedText(_ text: String?) -> Bool {
    guard let raw = text?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return false }
    let lower = raw.lowercased()
    if raw.contains("402") && (raw.contains("积分") || lower.contains("quota") || lower.contains("credit")) {
        return true
    }
    let markers = [
        "402", "积分已用完", "积分不足", "错误码: 402", "错误码:402",
        "insufficient quota", "quota exceeded", "payment required", "out of credits",
    ]
    return markers.contains { lower.contains($0.lowercased()) }
}

/// 请求体降级开关（HTTP 400 时按响应体逐项去掉不被接受的参数后重试）。
struct LLMRequestTweaks: Sendable, Equatable {
    var includeStreamOptions = true
    var includeReasoningEffort = true
    var includeThinking = true
    /// 交换 max_tokens ↔ max_completion_tokens
    var useAlternateMaxTokensField = false
    /// 上限下调（provider 报 max_tokens 超限时使用）
    var maxTokensCap: Int?
}

/// OpenAI 兼容 SSE 流式客户端（URLSession，零第三方依赖）。
/// 厂商方言全部来自 `ProviderProfile`；绝不发送 temperature/top_p/presence_penalty/frequency_penalty。
final class LLMClient: LLMStreamingClient, Sendable {
    private static let maxThinkingBudget = 524_287
    /// max_tokens 被拒时的逐级下调档位
    private static let maxTokensFallbackSteps = [16_384, 4_096]

    func streamChat(
        messages: [ChatMessage],
        provider: ProviderSettings,
        cancel: CancelToken,
        onReasoning: @escaping @Sendable (String) -> Void,
        onContent: @escaping @Sendable (String) -> Void
    ) async throws -> AIReply {
        if cancel.isCancelled { throw LLMError.cancelled }
        var tweaks = LLMRequestTweaks()
        var hints: [String] = []
        while true {
            do {
                return try await streamOnce(
                    messages: messages, provider: provider, cancel: cancel,
                    tweaks: tweaks, onReasoning: onReasoning, onContent: onContent
                )
            } catch LLMError.http(let status, let body) where status == 400 {
                guard let hint = Self.degrade(&tweaks, body: body) else {
                    let tail = hints.isEmpty ? "" : "\n" + hints.joined(separator: "\n")
                    throw LLMError.http(status: status, body: body + tail)
                }
                hints.append(hint)
                print("[LLM] \(hint)")
            }
        }
    }

    // MARK: - 400 降级策略

    /// 依据 400 响应体决定下一步降级；返回中文提示，nil 表示无可降级项。
    static func degrade(_ tweaks: inout LLMRequestTweaks, body: String) -> String? {
        let b = body.lowercased()
        let mentionsAlt = b.contains("max_completion_tokens")
        let mentionsMaxTokens = b.contains("max_tokens") || mentionsAlt

        if b.contains("stream_options") && tweaks.includeStreamOptions {
            tweaks.includeStreamOptions = false
            return "该服务商不支持 stream_options，已自动去掉重试（token 用量可能缺失）"
        }
        if b.contains("reasoning_effort") && tweaks.includeReasoningEffort {
            tweaks.includeReasoningEffort = false
            return "该模型不支持 reasoning_effort，已自动去掉重试（可在设置里改用其他服务商/模型）"
        }
        if (b.contains("thinking") || b.contains("output_config")) && tweaks.includeThinking {
            tweaks.includeThinking = false
            return "该模型不支持思考参数（thinking/enable_thinking/output_config），已自动去掉重试"
        }
        if mentionsMaxTokens {
            // 字段名不被接受（OpenAI 推理模型只认 max_completion_tokens）→ 换名重试
            let nameRejected = b.contains("unsupported") || b.contains("not supported")
                || b.contains("unrecognized") || b.contains("instead")
            if nameRejected && !tweaks.useAlternateMaxTokensField {
                tweaks.useAlternateMaxTokensField = true
                return "该模型不接受当前 max tokens 字段名，已自动切换为另一个字段名重试"
            }
            // 数值超上限 → 逐级下调
            for step in maxTokensFallbackSteps where (tweaks.maxTokensCap ?? .max) > step {
                tweaks.maxTokensCap = step
                return "max_tokens 超出该模型上限，已自动下调到 \(step) 重试"
            }
        }
        return nil
    }

    // MARK: - 请求体组装（纯函数，便于自检直接断言字段）

    static func buildRequestBody(
        messages: [ChatMessage],
        provider: ProviderSettings,
        tweaks: LLMRequestTweaks = LLMRequestTweaks()
    ) -> JSONValue {
        let profile = ProviderProfile.detect(provider)
        var body: [String: JSONValue] = [
            "model": .string(provider.model),
            "messages": .array(messages.map(\.asJSON)),
            "stream": .bool(true),
        ]

        // max tokens：字段名与上限均由 profile 决定
        var field = profile.maxTokensField
        if tweaks.useAlternateMaxTokensField {
            field = field == "max_tokens" ? "max_completion_tokens" : "max_tokens"
        }
        var limit = profile.maxOutputTokens
        if let runtimeCap = provider.maxOutputTokensOverride {
            limit = min(limit, max(1, runtimeCap))
        }
        if let cap = tweaks.maxTokensCap { limit = min(limit, cap) }
        body[field] = .number(Double(limit))

        if tweaks.includeStreamOptions {
            body["stream_options"] = .object(["include_usage": .bool(true)])
        }
        if tweaks.includeThinking {
            for (k, v) in thinkingFields(profile: profile, provider: provider, maxOutputTokens: limit) {
                body[k] = v
            }
        }
        if tweaks.includeReasoningEffort, let effort = effortValue(profile: profile, provider: provider) {
            body["reasoning_effort"] = .string(effort)
        }
        return .object(body)
    }

    /// 思考参数方言。
    private static func thinkingFields(
        profile: ProviderProfile,
        provider: ProviderSettings,
        maxOutputTokens: Int
    ) -> [String: JSONValue] {
        let on = provider.thinking
        switch profile.thinkingStyle {
        case .none:
            return [:]
        case .deepseekAdaptive:
            guard on else { return ["thinking": .object(["type": .string("disabled")])] }
            return [
                "thinking": .object(["type": .string("adaptive")]),
                "output_config": .object([
                    "effort": .string(profile.adaptiveOutputEffort(provider.reasoningEffort)),
                ]),
            ]
        case .anthropicBudget:
            // Anthropic 风格：budget_tokens 必须 < max_tokens；关闭时不发字段
            guard on else { return [:] }
            let budget = min(maxThinkingBudget, max(1024, maxOutputTokens - 1))
            return [
                "thinking": .object([
                    "type": .string("enabled"),
                    "budget_tokens": .number(Double(budget)),
                ]),
            ]
        case .anthropicAdaptive:
            // Claude 4.6+/5：budget_tokens 已移除，用 adaptive + effort
            guard on else { return ["thinking": .object(["type": .string("disabled")])] }
            return [
                "thinking": .object(["type": .string("adaptive")]),
                "output_config": .object([
                    "effort": .string(profile.adaptiveOutputEffort(provider.reasoningEffort)),
                ]),
            ]
        case .glmEnabled:
            return ["thinking": .object(["type": .string(on ? "enabled" : "disabled")])]
        case .qwenEnableThinking:
            return ["enable_thinking": .bool(on)]
        }
    }

    /// reasoning_effort：仅在服务商支持且用户开启思考时发送。
    private static func effortValue(
        profile: ProviderProfile,
        provider: ProviderSettings
    ) -> String? {
        guard profile.supportsReasoningEffort, provider.thinking else { return nil }
        let raw = provider.reasoningEffort.trimmingCharacters(in: .whitespaces)
        return profile.mappedEffort(raw.isEmpty ? "medium" : raw)
    }

    // MARK: - SSE 流

    private func streamOnce(
        messages: [ChatMessage],
        provider: ProviderSettings,
        cancel: CancelToken,
        tweaks: LLMRequestTweaks,
        onReasoning: @escaping @Sendable (String) -> Void,
        onContent: @escaping @Sendable (String) -> Void
    ) async throws -> AIReply {
        var base = provider.baseURL.trimmingCharacters(in: .whitespaces)
        while base.hasSuffix("/") { base.removeLast() }
        guard let url = URL(string: base + "/chat/completions") else {
            throw LLMError.badURL(provider.baseURL)
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 600
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(provider.apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        let bodyText = Self.buildRequestBody(
            messages: messages, provider: provider, tweaks: tweaks
        ).serialized()
        request.httpBody = Data(bodyText.utf8)

        let session = URLSession(configuration: {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.timeoutIntervalForRequest = 600
            cfg.timeoutIntervalForResource = 600
            return cfg
        }())
        defer { session.finishTasksAndInvalidate() }

        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (bytes, response) = try await session.bytes(for: request)
        } catch {
            if cancel.isCancelled { throw LLMError.cancelled }
            throw LLMError.transport("网络错误：\(error.localizedDescription)")
        }

        guard let http = response as? HTTPURLResponse else {
            throw LLMError.transport("非 HTTP 响应")
        }
        if http.statusCode != 200 {
            var bodyBuf = ""
            for try await line in bytes.lines {
                bodyBuf += line + "\n"
                if bodyBuf.count > 8000 { break }
            }
            if isQuotaExhaustedText(bodyBuf) || http.statusCode == 402 {
                throw LLMError.quotaExhausted(String(bodyBuf.prefix(300)))
            }
            throw LLMError.http(status: http.statusCode, body: bodyBuf)
        }

        var content = ""
        var reasoning = ""
        var usage = AIUsage()

        for try await line in bytes.lines {
            if cancel.isCancelled { throw LLMError.cancelled }
            guard line.hasPrefix("data:") else { continue }
            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if payload == "[DONE]" { break }
            guard let chunk = try? JSONValue.parse(payload) else { continue }

            // usage（末块或带 usage 的块）
            if case .object(let u) = chunk["usage"] {
                usage.promptTokens = u["prompt_tokens"]?.intValue ?? usage.promptTokens
                usage.completionTokens = u["completion_tokens"]?.intValue ?? usage.completionTokens
                usage.totalTokens = u["total_tokens"]?.intValue ?? usage.totalTokens
                if let hit = u["prompt_cache_hit_tokens"]?.intValue {
                    usage.cachedPromptTokens = hit
                } else if let cached = u["prompt_tokens_details"]?["cached_tokens"].intValue {
                    usage.cachedPromptTokens = cached
                }
            }

            guard let choices = chunk["choices"].arrayValue, let choice0 = choices.first else { continue }
            let delta = choice0["delta"]
            // reasoning_content：DeepSeek/Qwen/GLM/Kimi；reasoning：部分兼容网关用这个键
            let rawReasoning = delta["reasoning_content"].stringValue ?? delta["reasoning"].stringValue
            if let r = rawReasoning, !r.isEmpty {
                reasoning += r
                onReasoning(r)
            }
            if let c = delta["content"].stringValue, !c.isEmpty {
                content += c
                onContent(c)
            }
        }

        return AIReply(content: content, reasoningContent: reasoning, usage: usage)
    }
}
