import SwiftUI

/// "调试"页：本次分析注入的策略 txt 文件名列表（分阶段）。
struct PromptFilesView: View {
    @ObservedObject var vm: WorkbenchViewModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text("注入的提示词文件")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(Theme.fg)

                section(
                    title: "阶段一 · 市场诊断",
                    files: [],
                    emptyNote: "阶段一使用内置诊断提示词（不注入策略库文件）。"
                )

                section(
                    title: "阶段二 · 交易决策",
                    files: vm.strategyFiles,
                    emptyNote: vm.display == nil
                        ? "提交分析后此处列出阶段二实际注入的策略文件。"
                        : "本轮未注入策略文件。"
                )

                if vm.totalUsage.totalTokens > 0 {
                    Divider().overlay(Theme.surface4)
                    Text("Token 用量")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(Theme.accent)
                    Text("""
                    prompt: \(vm.totalUsage.promptTokens)（缓存 \(vm.totalUsage.cachedPromptTokens)）
                    completion: \(vm.totalUsage.completionTokens)
                    total: \(vm.totalUsage.totalTokens)
                    """)
                    .font(Theme.mono(11))
                    .foregroundColor(Theme.fg2)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Theme.surface1)
    }

    private func section(title: String, files: [String], emptyNote: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 12, weight: .bold))
                .foregroundColor(Theme.accent)
            if files.isEmpty {
                Text(emptyNote)
                    .font(.system(size: 11))
                    .foregroundColor(Theme.fg3)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ForEach(files, id: \.self) { file in
                    HStack(spacing: 6) {
                        Image(systemName: "doc.text")
                            .font(.system(size: 10))
                            .foregroundColor(Theme.fg3)
                        Text(file)
                            .font(Theme.mono(11))
                            .foregroundColor(Theme.fg)
                    }
                }
                Text("共 \(files.count) 个文件")
                    .font(.system(size: 10))
                    .foregroundColor(Theme.fg3)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface2)
        .cornerRadius(Theme.radius)
    }
}
