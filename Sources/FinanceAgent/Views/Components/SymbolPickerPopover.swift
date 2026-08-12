import SwiftUI

/// 品种选择弹窗：我的品种（可增删）+ 常用品种。
/// 支持任意自定义代码，也支持 `EXCHANGE:CODE` 精确指定交易所（如 `PEPPERSTONE:NAS100`）。
struct SymbolPickerPopover: View {
    @ObservedObject var vm: WorkbenchViewModel
    @Binding var isPresented: Bool
    @State private var newSymbol = ""
    @State private var pendingDelete: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // 添加自定义品种
            VStack(alignment: .leading, spacing: 4) {
                Text("添加品种")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(Theme.accent)
                HStack(spacing: 6) {
                    TextField("代码，如 TSLA / 600519 / PEPPERSTONE:NAS100", text: $newSymbol)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 250)
                        .onSubmit(addAndUse)
                    Button("添加", action: add)
                        .disabled(newSymbol.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                Text("写成 交易所:代码 可跳过自动探测，直接指定数据源")
                    .font(.system(size: 10))
                    .foregroundColor(Theme.fg3)
            }

            Divider()

            if !vm.customSymbols.isEmpty {
                Text("我的品种")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(Theme.accent)
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(vm.customSymbols, id: \.self) { s in
                            HStack(spacing: 6) {
                                Button {
                                    vm.selectSymbol(s)
                                    isPresented = false
                                } label: {
                                    Text(s)
                                        .font(Theme.mono(11))
                                        .foregroundColor(s == vm.selectedSymbol ? Theme.accent : Theme.fg)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                Button {
                                    pendingDelete = s
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.system(size: 9))
                                        .foregroundColor(Theme.fg3)
                                }
                                .buttonStyle(.plain)
                                .help("从我的品种移除")
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }
                .frame(maxHeight: 140)
                Divider()
            }

            Text("常用品种")
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(Theme.accent)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 3), spacing: 4) {
                ForEach(WorkbenchViewModel.commonSymbols, id: \.self) { s in
                    Button {
                        vm.selectSymbol(s)
                        isPresented = false
                    } label: {
                        Text(s)
                            .font(Theme.mono(11))
                            .foregroundColor(s == vm.selectedSymbol ? Theme.accent : Theme.fg)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 3)
                            .background(Theme.surface3)
                            .cornerRadius(4)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(12)
        .frame(width: 330)
        .confirmationDialog(
            "从我的品种移除 \(pendingDelete ?? "")？",
            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
            titleVisibility: .visible
        ) {
            Button("移除", role: .destructive) {
                if let s = pendingDelete { vm.removeCustomSymbol(s) }
                pendingDelete = nil
            }
            Button("取消", role: .cancel) { pendingDelete = nil }
        }
    }

    private func add() {
        let s = newSymbol.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return }
        vm.addCustomSymbol(s)
        newSymbol = ""
    }

    private func addAndUse() {
        let s = newSymbol.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return }
        vm.addCustomSymbol(s)
        newSymbol = ""
        vm.selectSymbol(s.uppercased())
        isPresented = false
    }
}
