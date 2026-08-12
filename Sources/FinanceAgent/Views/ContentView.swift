import AppKit
import SwiftUI

/// 主窗口布局：
/// 控制条 / API Key 告警条 / 免责声明+刷新行 / FlowBar / SummaryStrip /
/// HSplit(图表 | 侧边栏) / 状态栏。
struct ContentView: View {
    @ObservedObject var vm: WorkbenchViewModel

    var body: some View {
        VStack(spacing: 0) {
            ControlBarView(
                vm: vm,
                openAISettings: { vm.showAISettings = true },
                openGeneralSettings: { vm.showGeneralSettings = true }
            )

            if !vm.hasAPIKey {
                apiKeyBanner
            }

            if let err = vm.lastErrorText {
                errorBanner(err)
            }

            disclaimerRow

            FlowBarView(steps: vm.flowSteps)
            SummaryStripView(metrics: vm.summary)

            // 图表 : 侧边栏 ≈ 46 : 54（对齐 Windows 版布局比例），可拖动分隔条调整
            GeometryReader { geo in
                HSplitView {
                    ChartView(vm: vm)
                        .frame(
                            minWidth: 380,
                            idealWidth: max(380, geo.size.width * 0.46),
                            maxWidth: .infinity,
                            maxHeight: .infinity
                        )
                    SidebarTabsView(vm: vm)
                        .frame(minWidth: 460, maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(width: geo.size.width, height: geo.size.height)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            statusBar
        }
        .background(Theme.bg)
        .confirmationDialog(
            "将创建 Reanalysis Run（新 Analysis Snapshot）。当前 \(vm.followupCount) 轮 Follow-up Event 与旧运行会归档保留，不会删除历史证据。",
            isPresented: $vm.confirmRerun,
            titleVisibility: .visible
        ) {
            Button("创建重新分析", role: .destructive) { vm.submitAnalysis() }
            Button("取消", role: .cancel) { vm.confirmRerun = false }
        }
        .sheet(isPresented: $vm.showAISettings) {
            AISettingsView(vm: vm)
        }
        .sheet(isPresented: $vm.showGeneralSettings) {
            GeneralSettingsView(vm: vm)
        }
        .sheet(isPresented: $vm.showMarketDataSettings) {
            MarketDataSettingsView(vm: vm)
        }
        .sheet(isPresented: $vm.showCandidatePicker) {
            CandidatePickerView(vm: vm)
        }
    }

    // MARK: - API Key 告警条（琥珀色）

    private var apiKeyBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
            Text("尚未配置 API Key：分析功能不可用。请打开右上角设置 → AI 模型设置 填写。")
                .font(.system(size: 12))
            Spacer()
            Button("去配置") { vm.showAISettings = true }
                .buttonStyle(.plain)
                .underline()
        }
        .foregroundColor(Color(hex: 0x1C1500))
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Theme.warning)
    }

    // MARK: - 失败红条（全文可选中复制 + 下一步建议 + 直达设置）

    private func errorBanner(_ err: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Image(systemName: "xmark.octagon.fill")
                Text(err)
                    .font(.system(size: 11))
                    .lineLimit(3)
                    .textSelection(.enabled)
                Spacer(minLength: 8)
                Button("复制") {
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    pb.setString(err, forType: .string)
                }
                .buttonStyle(.plain).underline()
                Button("AI 模型设置…") { vm.showAISettings = true }
                    .buttonStyle(.plain).underline()
                Button {
                    vm.lastErrorText = nil
                } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.plain)
                .help("关闭")
            }
            if let hint = WorkbenchViewModel.actionHint(for: err) {
                Text("→ " + hint)
                    .font(.system(size: 11, weight: .semibold))
            }
        }
        .foregroundColor(Color(hex: 0x1C1500))
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.danger)
    }

    // MARK: - 免责声明 + 距上次刷新

    private var disclaimerRow: some View {
        HStack {
            Text("分析仅供参考，不构成投资建议")
                .font(.system(size: 11))
                .foregroundColor(Theme.fg3)
            Spacer()
            Text(refreshText)
                .font(Theme.mono(11))
                .foregroundColor(refreshColor)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
        .background(Theme.bg)
    }

    private var refreshText: String {
        if vm.isChartFrozen { return "图表刷新已暂停" }
        guard let secs = vm.lastRefreshSecondsAgo else { return "距上次刷新: —" }
        if secs < 60 { return "距上次刷新: \(secs)s" }
        return "距上次刷新: \(secs / 60)m\(String(format: "%02d", secs % 60))s"
    }

    private var refreshColor: Color {
        if vm.isChartFrozen { return Theme.warning }
        if let secs = vm.lastRefreshSecondsAgo, secs > 10 { return Theme.danger }
        return Theme.fg2
    }

    // MARK: - 状态栏（唯一全局提示通道）

    private var statusBar: some View {
        HStack(spacing: 10) {
            Text(vm.statusLine)
                .font(.system(size: 11))
                .foregroundColor(statusColor)
                .lineLimit(2)
                .textSelection(.enabled)
                .help(vm.statusLine)
            Spacer()
            Text("\(vm.selectedSymbol) · \(vm.selectedTimeframe)")
                .font(Theme.mono(11))
                .foregroundColor(Theme.fg3)
            connectionDot
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(Theme.surface1)
        .overlay(alignment: .top) {
            Rectangle().fill(Theme.surface4).frame(height: 1)
        }
    }

    private var statusColor: Color {
        switch vm.statusLevel {
        case .error: return Theme.danger
        case .warn: return Theme.warning
        case .info: return Theme.fg2
        }
    }

    private var connectionDot: some View {
        let color: Color
        switch vm.connectionState {
        case .connected: color = Theme.success
        case .connecting: color = Theme.warning
        case .disconnected: color = Theme.fg3
        }
        return Circle().fill(color).frame(width: 8, height: 8)
    }
}
