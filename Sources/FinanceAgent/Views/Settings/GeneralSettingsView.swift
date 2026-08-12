import SwiftUI

/// 其他通用设置（sheet）：四分组 + TradingView 登录占位。
struct GeneralSettingsView: View {
    @ObservedObject var vm: WorkbenchViewModel
    @Environment(\.dismiss) private var dismiss

    // 交易决策
    @State private var confidenceThreshold = 40
    @State private var stance: DecisionStance = .balanced
    @State private var alertOnOrder = true
    @State private var notifyImmediateOpportunity = true
    @State private var enableNextBar = false
    // 分析行为
    @State private var barCount = 100
    @State private var incrementalMax = 10
    @State private var keepAnalysis = false
    @State private var trackingMaxRuns = 20
    @State private var trackingTokenBudget = 500_000
    @State private var trackingCostCapText = ""
    @State private var trackingPricePromptText = ""
    @State private var trackingPriceCompletionText = ""
    // 图表界面
    @State private var refreshIntervalMs = 1000
    @State private var autoResume = true
    @State private var warnThresholdPct = 80.0
    @State private var streamFontPt = 11.0
    @State private var seqFontPt = 11.0
    // TradingView 账号
    @State private var tvUsername = ""
    @State private var tvPassword = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("其他通用设置")
                .font(.system(size: 15, weight: .semibold))
                .padding(.bottom, 12)

            Form {
                Section("交易决策") {
                    VStack(alignment: .leading, spacing: 2) {
                        Stepper(value: $confidenceThreshold, in: 0...100, step: 5) {
                            HStack {
                                Text("模型置信度高亮参考值")
                                Spacer()
                                Text("\(confidenceThreshold)").foregroundColor(Theme.fg2)
                            }
                        }
                        Text("仅用于界面强调；模型置信度是未校准判断，绝不会把方案强制改为不下单（ADR-0008）")
                            .font(.system(size: 10))
                            .foregroundColor(Theme.fg3)
                    }
                    Picker("交易倾向", selection: $stance) {
                        ForEach(DecisionStance.allCases, id: \.self) { s in
                            Text(s.label).tag(s)
                        }
                    }
                    Toggle("参考方案提醒（提示音 + 跳转决策页；不表示自动下单）", isOn: $alertOnOrder)
                    Toggle("即时机会本地通知（系统通知；不携带价位，请自行核对当前价）", isOn: $notifyImmediateOpportunity)
                    Toggle("下根K线预期（关闭可节省 token）", isOn: $enableNextBar)
                }

                Section("分析行为") {
                    Stepper(value: $barCount, in: 2...5000, step: 10) {
                        HStack {
                            Text("分析K线数")
                            Spacer()
                            Text("\(barCount)").foregroundColor(Theme.fg2)
                        }
                    }
                    Stepper(value: $incrementalMax, in: 0...500) {
                        HStack {
                            Text("增量分析最大新增K线（本版尚未启用）")
                            Spacer()
                            Text("\(incrementalMax)").foregroundColor(Theme.fg2)
                        }
                    }
                    .disabled(true)
                    Toggle("持续跟踪（有界 Tracking Session；默认关闭）", isOn: $keepAnalysis)
                    Stepper(value: $trackingMaxRuns, in: 1...10_000, step: 1) {
                        HStack {
                            Text("跟踪最大运行次数")
                            Spacer()
                            Text("\(trackingMaxRuns)").foregroundColor(Theme.fg2)
                        }
                    }
                    Stepper(value: $trackingTokenBudget, in: 1_000...50_000_000, step: 10_000) {
                        HStack {
                            Text("跟踪 Token 预算")
                            Spacer()
                            Text("\(trackingTokenBudget)").foregroundColor(Theme.fg2)
                        }
                    }
                    Text("预计成本上限仅在填写价格表后可用；应用重启后 Tracking Session 不会自动恢复。")
                        .font(.system(size: 10))
                        .foregroundColor(Theme.fg3)
                    TextField("Prompt 单价 / 百万 token（可选）", text: $trackingPricePromptText)
                    TextField("Completion 单价 / 百万 token（可选）", text: $trackingPriceCompletionText)
                    TextField("预计成本上限（需价格表）", text: $trackingCostCapText)
                        .disabled(trackingPricePromptText.isEmpty || trackingPriceCompletionText.isEmpty)
                    if !vm.trackingStatusLine.isEmpty {
                        Text(vm.trackingStatusLine)
                            .font(.system(size: 10))
                            .foregroundColor(Theme.fg2)
                    }
                    if vm.trackingStatusLine.contains("应用重启") || vm.trackingStatusLine.contains("已暂停") {
                        Button("恢复 Tracking Session（需用户确认）") {
                            vm.resumeTrackingSession()
                        }
                    }
                }

                Section("图表与界面") {
                    VStack(alignment: .leading, spacing: 2) {
                        Stepper(value: $refreshIntervalMs, in: 100...10000, step: 100) {
                            HStack {
                                Text("刷新间隔 (ms)")
                                Spacer()
                                Text("\(refreshIntervalMs)").foregroundColor(Theme.fg2)
                            }
                        }
                        if refreshIntervalMs < 500 {
                            Text("匿名访问易触发限流，建议 ≥1000ms，日线 ≥3000ms")
                                .font(.system(size: 10))
                                .foregroundColor(Theme.warning)
                        }
                    }
                    Toggle("分析后自动恢复图表实时刷新", isOn: $autoResume)
                    Stepper(value: $warnThresholdPct, in: 10...99, step: 5) {
                        HStack {
                            Text("上下文警告阈值 (%)")
                            Spacer()
                            Text(String(format: "%.0f", warnThresholdPct)).foregroundColor(Theme.fg2)
                        }
                    }
                    Stepper(value: $streamFontPt, in: 8...28, step: 1) {
                        HStack {
                            Text("实时窗口字号 (pt)")
                            Spacer()
                            Text(String(format: "%.0f", streamFontPt)).foregroundColor(Theme.fg2)
                        }
                    }
                    Stepper(value: $seqFontPt, in: 6...24, step: 1) {
                        HStack {
                            Text("K线序号字号 (pt)")
                            Spacer()
                            Text(String(format: "%.0f", seqFontPt)).foregroundColor(Theme.fg2)
                        }
                    }
                }

                Section("TradingView 登录（本版尚未启用）") {
                    TextField("用户名", text: $tvUsername)
                        .disabled(true)
                    SecureField("密码", text: $tvPassword)
                        .disabled(true)
                    Text("Swift 版尚未实现登录换 token，当前一律匿名访问；遇限流请把刷新间隔调大或使用代理。")
                        .font(.system(size: 10))
                        .foregroundColor(Theme.fg3)
                }
            }
            .formStyle(.grouped)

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
        .frame(width: 520, height: 780)
        .background(Theme.surface1)
        .onAppear { load() }
    }

    private func load() {
        let g = vm.settings.general
        confidenceThreshold = g.decisionConfidenceThreshold
        stance = g.decisionStance
        alertOnOrder = g.alertOnOrderOpportunity
        notifyImmediateOpportunity = g.notifyOnImmediateOpportunity
        enableNextBar = g.enableNextBarPrediction
        barCount = g.analysisBarCount
        incrementalMax = g.incrementalMaxNewBars
        keepAnalysis = g.keepAnalysis
        trackingMaxRuns = max(1, g.trackingMaxRunCount)
        trackingTokenBudget = max(1, g.trackingTokenBudget)
        trackingCostCapText = g.trackingEstimatedCostCap.map { String($0) } ?? ""
        trackingPricePromptText = g.trackingPricePromptPerMillion.map { String($0) } ?? ""
        trackingPriceCompletionText = g.trackingPriceCompletionPerMillion.map { String($0) } ?? ""
        refreshIntervalMs = g.refreshIntervalMs
        autoResume = g.autoResumeChartAfterAnalysis
        warnThresholdPct = g.contextWarningThresholdPct
        streamFontPt = g.streamPaneFontPt
        seqFontPt = g.chartSeqLabelFontPt
        tvUsername = vm.settings.tradingview.username
        tvPassword = Keychain.read(key: "finance-agent-tv-password") ?? ""
    }

    private func save() {
        var s = vm.settings
        s.general.decisionConfidenceThreshold = confidenceThreshold
        s.general.decisionStance = stance
        s.general.alertOnOrderOpportunity = alertOnOrder
        s.general.notifyOnImmediateOpportunity = notifyImmediateOpportunity
        s.general.enableNextBarPrediction = enableNextBar
        s.general.analysisBarCount = max(2, min(5000, barCount))
        s.general.incrementalMaxNewBars = max(0, min(500, incrementalMax))
        s.general.keepAnalysis = keepAnalysis
        s.general.trackingMaxRunCount = max(1, trackingMaxRuns)
        s.general.trackingTokenBudget = max(1, trackingTokenBudget)
        let promptPrice = Double(trackingPricePromptText.trimmingCharacters(in: .whitespaces))
        let completionPrice = Double(trackingPriceCompletionText.trimmingCharacters(in: .whitespaces))
        s.general.trackingPricePromptPerMillion = promptPrice
        s.general.trackingPriceCompletionPerMillion = completionPrice
        // Cost cap only when both prices are supplied (acceptance #8).
        if promptPrice != nil, completionPrice != nil,
           let cap = Double(trackingCostCapText.trimmingCharacters(in: .whitespaces)), cap > 0 {
            s.general.trackingEstimatedCostCap = cap
        } else {
            s.general.trackingEstimatedCostCap = nil
        }
        s.general.refreshIntervalMs = max(100, min(10000, refreshIntervalMs))
        s.general.autoResumeChartAfterAnalysis = autoResume
        s.general.contextWarningThresholdPct = warnThresholdPct
        s.general.streamPaneFontPt = streamFontPt
        s.general.chartSeqLabelFontPt = seqFontPt
        s.tradingview.username = tvUsername.trimmingCharacters(in: .whitespaces)
        if !tvPassword.isEmpty {
            Keychain.write(key: "finance-agent-tv-password", value: tvPassword)
        }
        vm.updateSettings(s)
    }
}
