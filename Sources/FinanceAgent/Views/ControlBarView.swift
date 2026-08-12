import SwiftUI

/// 顶部控制条：数据来源 · 交易所 · 品种 · 周期 · 获取数据 · 等待收盘 ·
/// 提交分析 · 持续跟踪 · 图表实时更新 · 恢复图表 · 决策徽标 · 设置入口。
struct ControlBarView: View {
    @ObservedObject var vm: WorkbenchViewModel
    var openAISettings: () -> Void
    var openGeneralSettings: () -> Void
    @State private var showSymbolPicker = false

    private var isCurrentSaved: Bool {
        vm.customSymbols.contains(vm.selectedSymbol.trimmingCharacters(in: .whitespaces).uppercased())
    }

    var body: some View {
        HStack(spacing: 10) {
            fieldLabel("数据来源:")
            Picker("", selection: $vm.selectedProviderID) {
                ForEach(vm.selectableProviderCatalog) { p in
                    Text("\(p.displayName) [\(p.trustTier.displayName)]")
                        .tag(p.id)
                }
            }
            .labelsHidden()
            .frame(width: 168)
            .onChange(of: vm.selectedProviderID) { vm.providerSelectionChanged() }
            .help("显式选择 Market Data Provider；不会静默故障切换")

            fieldLabel("交易所:")
            // 交易所（"" 显示为（自动））
            Picker("", selection: $vm.selectedExchange) {
                ForEach(tvExchangePresets, id: \.self) { ex in
                    Text(ex.isEmpty ? "（自动）" : ex).tag(ex)
                }
            }
            .labelsHidden()
            .frame(width: 110)
            .onChange(of: vm.selectedExchange) { vm.exchangeChanged() }
            .help("交易所（空 = 自动探测）")

            fieldLabel("品种:")
            // 品种：任意代码可直接输入（回车应用），右侧按钮管理"我的品种"
            HStack(spacing: 4) {
                TextField("品种代码", text: $vm.selectedSymbol)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 100)
                    .onSubmit { vm.startFetch() }
                    .overlay(
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(vm.isSymbolPendingApply ? Theme.warning : .clear, lineWidth: 1.5)
                    )
                    .help("输入任意代码后回车，如 TSLA / 600519 / PEPPERSTONE:NAS100")
                Button {
                    showSymbolPicker = true
                } label: {
                    Image(systemName: "list.bullet")
                        .font(.system(size: 10))
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.bordered)
                .help("我的品种 / 常用品种")
                .popover(isPresented: $showSymbolPicker, arrowEdge: .bottom) {
                    SymbolPickerPopover(vm: vm, isPresented: $showSymbolPicker)
                }
                Button {
                    vm.addCustomSymbol(vm.selectedSymbol)
                } label: {
                    Image(systemName: isCurrentSaved ? "star.fill" : "star")
                        .font(.system(size: 10))
                        .foregroundColor(isCurrentSaved ? Theme.warning : Theme.fg3)
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.bordered)
                .disabled(isCurrentSaved || vm.selectedSymbol.trimmingCharacters(in: .whitespaces).isEmpty)
                .help(isCurrentSaved ? "已在我的品种中" : "把当前品种加入我的品种")
            }

            fieldLabel("周期:")
            // 周期（改变立即切换）
            Picker("", selection: $vm.selectedTimeframe) {
                ForEach(WorkbenchViewModel.timeframes, id: \.self) { tf in
                    Text(tf).tag(tf)
                }
            }
            .labelsHidden()
            .frame(width: 70)
            .onChange(of: vm.selectedTimeframe) { vm.timeframeChanged() }

            Spacer(minLength: 4)

            Button(vm.isSearchingCandidates ? "搜索中…" : "搜索候选") { vm.searchMarketCandidates() }
                .help("跨提供方搜索 Candidate Market Series（不自动绑定）")
                .disabled(vm.isSearchingCandidates || vm.selectedSymbol.trimmingCharacters(in: .whitespaces).isEmpty)

            Button("获取数据") { vm.startFetch() }
                .buttonStyle(PrimaryActionButtonStyle(tint: Theme.success))
                .disabled(vm.connectionState == .connecting)

            Toggle("等待收盘", isOn: $vm.waitBarClose)
                .toggleStyle(.checkbox)
                .help("勾选后提交分析会等当前K线走完再开始")
                .onChange(of: vm.waitBarClose) { _, on in
                    if !on { vm.cancelPendingWait() }
                }

            // 一个按钮承担"提交 / 停止 / 取消等待"三态，避免用户找不到怎么中止
            if vm.isAnalysisRunning {
                Button(vm.stopButtonTitle) { vm.cancelAnalysis() }
                    .buttonStyle(PrimaryActionButtonStyle(tint: Theme.danger))
                    .help("停止当前分析，或放弃等待收盘")
            } else {
                Button("提交分析") { vm.submitAnalysis() }
                    .buttonStyle(PrimaryActionButtonStyle(tint: Theme.success))
                    .disabled(vm.submitDisabledReason != nil)
                    .help(vm.submitDisabledReason ?? "提交两阶段 AI 分析（⇧⌘↩）")
            }

            Toggle("持续跟踪", isOn: Binding(
                get: { vm.settings.general.keepAnalysis },
                set: { newValue in
                    var s = vm.settings
                    s.general.keepAnalysis = newValue
                    vm.updateSettings(s)
                    if !newValue { vm.cancelPendingWait() }
                }
            ))
            .toggleStyle(.checkbox)
            .help("启用有界 Tracking Session（需 Series Binding + 运行次数与 token 预算；重启不自动恢复）")

            if !vm.trackingStatusLine.isEmpty {
                Text(vm.trackingStatusLine)
                    .font(.system(size: 10))
                    .foregroundColor(Theme.fg2)
                    .lineLimit(2)
                    .help(vm.trackingStatusLine)
            }

            Button("图表实时更新") { vm.resumeLiveChart() }
                .disabled(!vm.isChartFrozen)
                .help("解除图表冻结，恢复实时刷新")

            Button("恢复图表") { vm.resumeChart() }
                .help("恢复实时刷新并适配视图")

            if !vm.decisionBadge.isEmpty {
                Text(vm.decisionBadge)
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(badgeColor)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Theme.surface3)
                    .cornerRadius(Theme.radius)
            }

            if vm.hasConfirmedBinding {
                Text(vm.confirmedBindingSummary)
                    .font(.system(size: 10))
                    .foregroundColor(Theme.fg2)
                    .lineLimit(1)
                    .frame(maxWidth: 180, alignment: .trailing)
                    .help("已确认 Series Binding（提供方与可信等级始终可见）")
            } else {
                Text("未绑定")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(Theme.warning)
                    .help("分析前必须确认唯一 Series Binding")
            }

            Menu {
                Button("AI 模型设置…") { openAISettings() }
                Button("行情数据源…") { vm.showMarketDataSettings = true }
                Button("其他通用设置…") { openGeneralSettings() }
            } label: {
                Image(systemName: "gearshape")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .frame(width: 24)
            .help("设置")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Theme.surface1)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.surface4).frame(height: 1)
        }
    }

    private func fieldLabel(_ t: String) -> some View {
        Text(t)
            .font(.system(size: 11))
            .foregroundColor(Theme.fg2)
            .fixedSize()
    }

    private var badgeColor: Color {
        if let d = vm.display, d.hasOrder { return Theme.success }
        if vm.isAnalysisRunning { return Theme.accent }
        return Theme.fg2
    }
}

/// 主操作按钮（对齐 Windows 版的绿色醒目按钮）
struct PrimaryActionButtonStyle: ButtonStyle {
    var tint: Color
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundColor(isEnabled ? Color(hex: 0x08130C) : Theme.fg3)
            .padding(.horizontal, 14)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: Theme.radius)
                    .fill(isEnabled
                          ? tint.opacity(configuration.isPressed ? 0.75 : 1)
                          : Theme.surface3)
            )
            .contentShape(Rectangle())
    }
}
