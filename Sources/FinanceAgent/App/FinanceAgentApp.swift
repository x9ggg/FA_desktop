import AppKit
import SwiftUI

/// Process entry used by the thin `FinanceAgent` executable target.
public enum Launcher {
    public static func main() {
        if CommandLine.arguments.contains("--selftest") {
            runSelfTests()
            return
        }
        FinanceAgentApp.main()
    }
}

struct FinanceAgentApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    /// 提到 App 层持有，菜单命令才能操作同一个编排中枢
    @StateObject private var vm = WorkbenchViewModel()

    var body: some Scene {
        WindowGroup("Finance Agent — Trading Terminal（分析仅供参考，不构成投资建议）") {
            ContentView(vm: vm)
                .frame(minWidth: 1120, minHeight: 720)
                .preferredColorScheme(.dark)
        }
        .defaultSize(width: 1440, height: 900)
        .commands { AppCommands(vm: vm) }
    }
}

/// 原生菜单栏命令与快捷键。界面上的按钮保留不变，这里只是补上 macOS 用户预期的入口。
struct AppCommands: Commands {
    @ObservedObject var vm: WorkbenchViewModel

    var body: some Commands {
        // ⌘, 是 macOS 打开偏好设置的惯例键
        CommandGroup(replacing: .appSettings) {
            Button("AI 模型设置…") { vm.showAISettings = true }
            Button("行情数据源…") { vm.showMarketDataSettings = true }
                .keyboardShortcut(",", modifiers: [.command])
            Button("其他通用设置…") { vm.showGeneralSettings = true }
                .keyboardShortcut(",", modifiers: [.command, .shift])
        }

        CommandMenu("分析") {
            Button("获取数据") { vm.startFetch() }
                .keyboardShortcut("r", modifiers: [.command])
                .disabled(vm.connectionState == .connecting)

            // ⌘↩ 留给追问框的「发送」（在多行输入里按 ⌘↩ 重开分析会毁掉整段追问）
            Button(vm.isAnalysisRunning ? "分析进行中…" : "提交分析") { vm.submitAnalysis() }
                .keyboardShortcut(.return, modifiers: [.command, .shift])
                .disabled(vm.submitDisabledReason != nil)

            Divider()

            Button("在 Finder 中显示本轮记录") { vm.revealRecord() }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(vm.recordURL == nil)

            Button("打开记录目录") { vm.openRecordsFolder() }

            Divider()

            Button("取消分析") { vm.cancelAnalysis() }
                .keyboardShortcut(".", modifiers: [.command])
                .disabled(!vm.isAnalysisRunning)

            Divider()

            Toggle("持续跟踪分析（有界 Tracking Session）", isOn: Binding(
                get: { vm.settings.general.keepAnalysis },
                set: { on in
                    var s = vm.settings
                    s.general.keepAnalysis = on
                    vm.updateSettings(s)
                }
            ))
            Button("恢复 Tracking Session") { vm.resumeTrackingSession() }
        }

        CommandGroup(after: .pasteboard) {
            Divider()
            Button("在文本中查找…") { Self.findAction(.showFindInterface) }
                .keyboardShortcut("f", modifiers: [.command])
                .disabled(vm.selectedTab != .stream && vm.selectedTab != .raw)
            Button("查找下一个") { Self.findAction(.nextMatch) }
                .keyboardShortcut("g", modifiers: [.command])
                .disabled(vm.selectedTab != .stream && vm.selectedTab != .raw)
            Divider()
            Button("复制调试信息") { vm.copyDebugBundle() }
                .keyboardShortcut("d", modifiers: [.command, .shift])
        }

        CommandMenu("图表") {
            Button("恢复实时更新") { vm.resumeLiveChart() }
                .keyboardShortcut("l", modifiers: [.command, .shift])
                .disabled(!vm.isChartFrozen)

            Button("恢复默认缩放") { vm.resumeChart() }
                .keyboardShortcut("0", modifiers: [.command])
        }

        CommandGroup(after: .toolbar) {
            Divider()
            ForEach(SidebarTab.allCases) { tab in
                Button(tab.title) { vm.selectedTab = tab }
                    .keyboardShortcut(KeyEquivalent(Character("\(tab.rawValue + 1)")), modifiers: [.command])
            }
        }
    }
}

extension AppCommands {
    /// 把查找动作派发给当前聚焦的 NSTextView（实时页/原始页用的都是 NSTextView）
    static func findAction(_ action: NSTextFinder.Action) {
        let item = NSMenuItem()
        item.tag = action.rawValue
        NSApp.sendAction(#selector(NSTextView.performTextFinderAction(_:)), to: nil, from: item)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        AppPaths.ensureDirs()
        NSApp.activate(ignoringOtherApps: true)
        // 记住窗口位置与大小（系统自动持久化，重开保持上次布局）
        DispatchQueue.main.async {
            NSApp.windows.first?.setFrameAutosaveName("FinanceAgentMainWindow")
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
