import SwiftUI

/// AI 模型设置（sheet）：服务商 / model / base_url / api_key / thinking / reasoning_effort。
/// 各厂商能力差异全部来自 ProviderProfile，界面据此禁用不支持的项。
struct AISettingsView: View {
    @ObservedObject var vm: WorkbenchViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var kind: ProviderKind = .deepseek
    @State private var model = ""
    @State private var baseURL = ""
    @State private var apiKey = ""
    @State private var showKey = false
    @State private var thinking = true
    @State private var reasoningEffort = "high"
    @State private var contextWindow = 128_000
    @State private var prevKind: ProviderKind = .deepseek
    @State private var keptNotice = ""
    @State private var didLoad = false

    private static let efforts = ["low", "medium", "high", "max"]

    private var profile: ProviderProfile {
        ProviderProfile.make(kind: kind, model: model)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("AI 模型设置")
                .font(.system(size: 15, weight: .semibold))
                .padding(.bottom, 12)

            Form {
                Picker("服务商", selection: $kind) {
                    ForEach(ProviderKind.allCases, id: \.self) { k in
                        Text(k.displayName).tag(k)
                    }
                }

                HStack(spacing: 6) {
                    TextField("模型 (model)", text: $model)
                    if !profile.kind.suggestedModels.isEmpty {
                        Menu {
                            ForEach(profile.kind.suggestedModels, id: \.self) { m in
                                Button(m) { model = m }
                            }
                        } label: {
                            Image(systemName: "chevron.down.circle")
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                        .help("常用模型（仍可手填任意模型名）")
                    }
                }

                TextField("Base URL", text: $baseURL)

                HStack(spacing: 6) {
                    Group {
                        if showKey {
                            TextField("API Key", text: $apiKey)
                        } else {
                            SecureField("API Key", text: $apiKey)
                        }
                    }
                    Button {
                        showKey.toggle()
                    } label: {
                        Image(systemName: showKey ? "eye.slash" : "eye")
                    }
                    .buttonStyle(.plain)
                    .help(showKey ? "隐藏" : "显示")
                }

                VStack(alignment: .leading, spacing: 2) {
                    TextField("上下文窗口 (tokens)", value: $contextWindow, format: .number)
                    Text("token 进度条按此值估算占用；换长上下文模型后记得同步调大")
                        .font(.system(size: 10))
                        .foregroundColor(Theme.fg3)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Toggle("启用思考 (thinking)", isOn: $thinking)
                        .disabled(!profile.supportsThinkingToggle)
                    if !profile.supportsThinkingToggle {
                        Text("当前服务商不支持思考开关（思考能力由模型本身决定）")
                            .font(.system(size: 10))
                            .foregroundColor(Theme.fg3)
                    }
                }

                VStack(alignment: .leading, spacing: 2) {
                    Picker("推理力度 (reasoning_effort)", selection: $reasoningEffort) {
                        ForEach(Self.efforts, id: \.self) { Text($0).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .disabled(!profile.supportsReasoningEffort)
                    if !profile.supportsReasoningEffort {
                        Text("当前服务商不支持思考强度")
                            .font(.system(size: 10))
                            .foregroundColor(Theme.fg3)
                    }
                }
            }
            .formStyle(.grouped)

            Text(profile.summaryLine(thinkingOn: thinking, effort: reasoningEffort)
                + " · 上下文窗口=\(contextWindow)")
                .font(.system(size: 10))
                .foregroundColor(Theme.fg2)
                .padding(.top, 4)

            if !keptNotice.isEmpty {
                Text(keptNotice)
                    .font(.system(size: 10))
                    .foregroundColor(Theme.warning)
                    .padding(.top, 2)
            }

            Text("API Key 保存至 macOS 钥匙串，不会明文写入 settings.json。")
                .font(.system(size: 10))
                .foregroundColor(Theme.fg3)
                .padding(.top, 2)

            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("保存") {
                    save()
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 12)
        }
        .padding(20)
        .frame(width: 520)
        .background(Theme.surface1)
        .onAppear { load() }
        .onChange(of: kind) { _, newKind in
            guard didLoad else { return }
            applyDefaults(for: newKind)
        }
    }

    private func load() {
        let p = vm.settings.provider
        model = p.model
        baseURL = p.baseURL
        apiKey = p.apiKey
        thinking = p.thinking
        reasoningEffort = p.reasoningEffort
        contextWindow = p.contextWindow
        kind = ProviderKind.detect(baseURL: p.baseURL, model: p.model)
        prevKind = kind
        didLoad = true
    }

    /// 切换服务商 → 只回填"用户没动过"的字段（仍等于上一家默认值时才覆盖），
    /// 否则手填的模型名/网关地址/窗口会被静默清掉。
    private func applyDefaults(for newKind: ProviderKind) {
        var kept: [String] = []
        if !newKind.defaultBaseURL.isEmpty {
            if baseURL.isEmpty || baseURL == prevKind.defaultBaseURL { baseURL = newKind.defaultBaseURL }
            else { kept.append("Base URL") }
        }
        if !newKind.defaultModel.isEmpty {
            if model.isEmpty || model == prevKind.defaultModel { model = newKind.defaultModel }
            else { kept.append("模型名") }
        }
        if contextWindow == prevKind.defaultContextWindow { contextWindow = newKind.defaultContextWindow }
        else { kept.append("上下文窗口") }
        keptNotice = kept.isEmpty ? "" : "已保留你填写的：" + kept.joined(separator: "、")
        prevKind = newKind
    }

    private func save() {
        var s = vm.settings
        s.provider.model = model.trimmingCharacters(in: .whitespaces)
        s.provider.baseURL = baseURL.trimmingCharacters(in: .whitespaces)
        s.provider.apiKey = apiKey.trimmingCharacters(in: .whitespaces)
        s.provider.thinking = thinking
        s.provider.reasoningEffort = reasoningEffort
        s.provider.contextWindow = max(1, contextWindow)
        vm.updateSettings(s)
    }
}
