import SwiftUI

/// AI 侧边栏：自绘 tab 条 + 6 页签
/// （实时 / 决策树 / 决策树图 / 决策 / 未来走势 / 原始 / 调试）。
struct SidebarTabsView: View {
    @ObservedObject var vm: WorkbenchViewModel

    var body: some View {
        VStack(spacing: 0) {
            tabBar
            Divider().overlay(Theme.surface4)
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Theme.surface1)
    }

    private var tabBar: some View {
        HStack(spacing: 2) {
            ForEach(SidebarTab.allCases) { tab in
                tabButton(tab)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 6)
        .padding(.top, 6)
        .background(Theme.surface1)
    }

    private func tabButton(_ tab: SidebarTab) -> some View {
        let selected = vm.selectedTab == tab
        return Button {
            vm.selectedTab = tab
        } label: {
            Text(tab.title)
                .font(.system(size: 12, weight: selected ? .semibold : .regular))
                .foregroundColor(selected ? Theme.accent : Theme.fg2)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(selected ? Theme.surface3 : .clear)
                .cornerRadius(Theme.radius)
                .overlay(alignment: .bottom) {
                    if selected {
                        Rectangle()
                            .fill(Theme.accent)
                            .frame(height: 2)
                            .cornerRadius(1)
                    }
                }
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var content: some View {
        switch vm.selectedTab {
        case .stream:
            StreamPanelView(vm: vm)
        case .graph:
            DecisionGraphView(vm: vm)
        case .decision:
            DecisionPanelView(vm: vm)
        case .future:
            FutureTrendView(vm: vm)
        case .evaluation:
            EvaluationPanelView(vm: vm)
        case .raw:
            RawPanelView(vm: vm)
        case .debug:
            PromptFilesView(vm: vm)
        }
    }
}
