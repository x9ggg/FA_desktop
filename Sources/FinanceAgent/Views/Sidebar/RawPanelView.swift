import AppKit
import SwiftUI

/// "原始"页：轮次列表 + system/user/raw/校验信息四个只读区 + 复制按钮。
enum RawBlock: Int, CaseIterable, Identifiable {
    case system, user, response, validation
    var id: Int { rawValue }
    var title: String {
        switch self {
        case .system: return "System"
        case .user: return "User"
        case .response: return "回复"
        case .validation: return "校验"
        }
    }
}

struct RawPanelView: View {
    @ObservedObject var vm: WorkbenchViewModel
    @State private var selectedIndex = 0
    @State private var selectedBlock: RawBlock = .user

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("原始请求 / 回复")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(Theme.fg)
                Spacer()
                if !vm.rounds.isEmpty {
                    Button("复制调试信息") { vm.copyDebugBundle() }
                        .buttonStyle(.plain)
                        .font(.system(size: 11))
                        .foregroundColor(Theme.accent)
                        .help("一次复制全部轮次的 system / user / 原始回复 / 校验信息（Key 已脱敏）")
                }
            }

            if vm.rounds.isEmpty {
                Text("—（提交分析后此处展示各轮完整 Prompt 与模型原始回复）")
                    .font(.system(size: 11))
                    .foregroundColor(Theme.fg3)
                Spacer()
            } else {
                Picker("轮次", selection: $selectedIndex) {
                    ForEach(Array(vm.rounds.enumerated()), id: \.offset) { idx, round in
                        Text(roundTitle(idx: idx, round: round)).tag(idx)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()

                if let round = currentRound {
                    // 分块选择而非同屏渲染四份大文本：prompt 可达 5 万字符，
                    // 一次性铺开会明显拖慢切页
                    Picker("", selection: $selectedBlock) {
                        ForEach(RawBlock.allCases) { b in Text(b.title).tag(b) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()

                    textBlock(title: selectedBlock.title, text: blockText(round, selectedBlock))
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.surface1)
        .onChange(of: vm.rounds.count) { _, count in
            if count > 0 { selectedIndex = count - 1 }
        }
    }

    private var currentRound: AnalysisRound? {
        vm.rounds.indices.contains(selectedIndex) ? vm.rounds[selectedIndex] : vm.rounds.last
    }

    private func roundTitle(idx: Int, round: AnalysisRound) -> String {
        let stage = round.stage == .stage1 ? "Stage1 诊断" : "Stage2 决策"
        return "#\(idx + 1) \(stage)"
    }

    private func blockText(_ round: AnalysisRound, _ block: RawBlock) -> String {
        switch block {
        case .system: return round.systemPrompt
        case .user: return round.userPrompt
        case .response: return round.rawResponse
        case .validation: return round.validationInfo
        }
    }

    private func textBlock(title: String, text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(Theme.accent)
                Text("\(text.count) 字符")
                    .font(.system(size: 10))
                    .foregroundColor(Theme.fg3)
                Spacer()
                Button {
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    pb.setString(text, forType: .string)
                } label: {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 10))
                        .foregroundColor(Theme.fg3)
                }
                .buttonStyle(.plain)
                .help("复制")
            }
            MonoTextView(text: text.isEmpty ? "—" : text, fontSize: 10.5)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.bg)
                .cornerRadius(Theme.radius)
        }
    }
}
