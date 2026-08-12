import SwiftUI

/// "实时"页：思考/正文同一滚动区流式展示 + 统计 + token 进度条 + 追问输入。
struct StreamPanelView: View {
    @State private var confirmClear = false
    @ObservedObject var vm: WorkbenchViewModel
    @ObservedObject private var stream: StreamViewModel
    @ObservedObject private var ledger: TokenLedger

    init(vm: WorkbenchViewModel) {
        self.vm = vm
        _stream = ObservedObject(wrappedValue: vm.stream)
        _ledger = ObservedObject(wrappedValue: vm.ledger)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            streamPane
            Divider().overlay(Theme.surface4)
            statsRow
            tokenBar
            disclaimer
            followupRow
        }
        .background(Theme.surface1)
        .confirmationDialog(
            "清空当前推理与追问显示？",
            isPresented: $confirmClear,
            titleVisibility: .visible
        ) {
            Button("清空", role: .destructive) { stream.reset() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("此操作只清屏，磁盘上的分析记录不受影响。")
        }
    }

    // MARK: 标题

    private var header: some View {
        HStack {
            Text(stream.phaseTitle)
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(Theme.fg)
            if vm.isAnalysisRunning {
                ProgressView().controlSize(.small).scaleEffect(0.6)
                Text(vm.analysisElapsedText)
                    .font(Theme.mono(11))
                    .foregroundColor(Theme.accent)
            }
            Spacer()
            Text("\(vm.settings.provider.model) · 思考=\(vm.settings.provider.thinking ? "开" : "关")")
                .font(.system(size: 10))
                .foregroundColor(Theme.fg3)
                .lineLimit(1)
            if !stream.segments.isEmpty {
                Button("清屏") { confirmClear = true }
                    .buttonStyle(.plain)
                    .font(.system(size: 11))
                    .foregroundColor(Theme.fg3)
                    .help("清空推理与追问显示（不影响已落盘记录）")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    // MARK: 流式窗格

    private var streamPane: some View {
        let fontPt = CGFloat(vm.settings.general.streamPaneFontPt)
        return MonoRichTextView(
            segments: richSegments(fontPt: fontPt),
            fontSize: fontPt,
            generation: stream.generation
        )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.bg)
    }

    private func richSegments(fontPt: CGFloat) -> [MonoRichTextView.Segment] {
        if stream.segments.isEmpty {
            return [.init(text: "\n提交分析后，模型的思考过程与正文将在此实时显示。", color: Theme.fg3)]
        }
        var out: [MonoRichTextView.Segment] = []
        for seg in stream.segments {
            if let header = seg.header {
                out.append(.init(text: "\n\(header)\n", color: Theme.accent, bold: true))
            }
            out.append(.init(text: seg.text, color: segColor(seg.kind)))
        }
        return out
    }

    private func segColor(_ kind: StreamViewModel.SegmentKind) -> Color {
        switch kind {
        case .reasoning: return Theme.fg2
        case .content: return Theme.fg
        case .notice: return Theme.warning
        }
    }

    // MARK: 统计行

    private var statsRow: some View {
        HStack {
            Text(stream.statsLine)
                .font(.system(size: 10))
                .foregroundColor(Theme.fg3)
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
    }

    // MARK: token 上下文进度条

    private var tokenBar: some View {
        let pct = max(0, min(100, ledger.contextUsedPct))
        let threshold = vm.settings.general.contextWarningThresholdPct
        let color: Color = pct >= 95 ? Theme.danger : (pct >= threshold ? Theme.warning : Theme.accent)
        return HStack(spacing: 8) {
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.surface3)
                    Capsule()
                        .fill(color)
                        .frame(width: proxy.size.width * CGFloat(pct / 100))
                }
            }
            .frame(height: 6)
            Text(String(format: "上下文 %.0f%%（按 %d 估算）", pct, vm.settings.provider.contextWindow)
                + (vm.ledger.cacheHitRate > 0 ? String(format: " · 缓存 %.0f%%", vm.ledger.cacheHitRate * 100) : ""))
                .font(Theme.mono(10))
                .foregroundColor(color)
                .frame(width: 82, alignment: .trailing)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 3)
    }

    private var disclaimer: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("实时推理流 = 进度与检查；Analysis Trace = 持久证据链（可读 JSON）")
                .font(.system(size: 10))
                .foregroundColor(Theme.fg3)
                .textSelection(.enabled)
            if !vm.analysisContextLine.isEmpty {
                Text(vm.analysisContextLine)
                    .font(Theme.mono(9))
                    .foregroundColor(Theme.fg3)
                    .lineLimit(2)
                    .textSelection(.enabled)
            }
            Text("分析仅供参考，不构成投资建议")
                .font(.system(size: 10))
                .foregroundColor(Theme.fg3)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 2)
    }

    // MARK: 追问输入

    /// 追问区：多行输入框 + 右侧竖排「发送 / 清空」（对齐 Windows 版比例）
    private var followupRow: some View {
        HStack(alignment: .top, spacing: 8) {
            TextEditor(text: $stream.followupInput)
                .font(.system(size: 12))
                .scrollContentBackground(.hidden)
                .padding(6)
                .frame(height: 72)
                .background(Theme.bg)
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.radius)
                        .stroke(Theme.surface4, lineWidth: 1)
                )
                .cornerRadius(Theme.radius)
                .overlay(alignment: .topLeading) {
                    if stream.followupInput.isEmpty {
                        Text(stream.followupEnabled
                             ? "分析完成后可继续追问…"
                             : "追问（分析完成后可用）…")
                            .font(.system(size: 12))
                            .foregroundColor(Theme.fg3)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 12)
                            .allowsHitTesting(false)
                    }
                }
                .disabled(!stream.followupEnabled || stream.followupStreaming)

            VStack(spacing: 6) {
                if stream.followupStreaming {
                    Button("停止") { vm.stopFollowup() }
                        .buttonStyle(PrimaryActionButtonStyle(tint: Theme.danger))
                        .frame(width: 64)
                } else {
                    Button("发送") { vm.sendFollowup() }
                        .buttonStyle(PrimaryActionButtonStyle(tint: Theme.accent))
                        .frame(width: 64)
                        .keyboardShortcut(.return, modifiers: [.command])
                        .disabled(!stream.followupEnabled
                            || stream.followupInput.trimmingCharacters(in: .whitespaces).isEmpty)
                }

            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Theme.surface2)
    }
}
