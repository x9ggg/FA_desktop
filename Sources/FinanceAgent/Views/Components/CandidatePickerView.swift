import SwiftUI

/// Side-by-side Provider Candidate Summary cards (ADR-0051).
/// Official first; no composite score or automatic binding.
struct CandidatePickerView: View {
    @ObservedObject var vm: WorkbenchViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(vm.bindingFaultLine != nil ? "主源故障 — 选择备源 Series Binding" : "选择 Candidate Market Series")
                .font(.system(size: 15, weight: .semibold))
            if let fault = vm.bindingFaultLine, !fault.isEmpty {
                Text(fault)
                    .font(.system(size: 11))
                    .foregroundColor(Theme.warning)
                    .padding(.top, 4)
            }
            Text("系统不会自动选择来源，也不会拼接/平均多个提供方。切换须由你确认；切换后旧 Reference Trading Plan 过期。")
                .font(.system(size: 11))
                .foregroundColor(Theme.fg3)
                .padding(.top, 4)
                .padding(.bottom, 12)

            if vm.candidateSummaries.isEmpty {
                if vm.bindingFaultLine != nil, vm.noBackupProviderAvailable {
                    Text(BindingFaultBackupPrompt.noBackupPhrase)
                        .foregroundColor(Theme.warning)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                } else {
                    Text(vm.isSearchingCandidates ? "搜索中…" : "暂无候选。请更换关键词后重试。")
                        .foregroundColor(Theme.fg2)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                }
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(vm.candidateSummaries) { c in
                            candidateCard(c)
                        }
                    }
                }
            }

            HStack {
                Button("重新搜索") { vm.searchMarketCandidates() }
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.top, 12)
        }
        .padding(20)
        .frame(width: 640, height: 520)
        .background(Theme.surface1)
    }

    private func candidateCard(_ c: ProviderCandidateSummary) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(c.displayLabel)
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Text(c.providerTrustTier.displayName)
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(tierColor(c.providerTrustTier))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Theme.surface3)
                    .cornerRadius(4)
            }
            Text("\(c.providerDisplayName) · \(c.exchangeOrVenue.isEmpty ? "—" : c.exchangeOrVenue):\(c.sourceSymbol)")
                .font(.system(size: 11))
                .foregroundColor(Theme.fg2)
            HStack(spacing: 12) {
                fact("周期", "\(c.timeframe)（\(c.intervalKind.displayName)）")
                fact("连续性", c.continuity.displayName)
                fact("复权", c.priceAdjustmentPolicy.displayName)
            }
            HStack(spacing: 12) {
                fact("最新收盘", latestClosedLabel(c))
                fact("访问", accessLabel(c))
            }
            // ADR-0057: capture delay is always visible; never blocks binding or plan generation.
            delayBanner(c)
            Text(c.limitationSummary)
                .font(.system(size: 10))
                .foregroundColor(Theme.fg3)
            if let note = c.note, !note.isEmpty {
                Text(note)
                    .font(.system(size: 10))
                    .foregroundColor(Theme.fg3)
            }
            HStack {
                Spacer()
                Button("确认绑定") {
                    vm.confirmCandidate(c)
                }
                .buttonStyle(PrimaryActionButtonStyle(tint: Theme.success))
            }
        }
        .padding(12)
        .background(Theme.surface2)
        .cornerRadius(Theme.radius)
        .overlay(
            RoundedRectangle(cornerRadius: Theme.radius)
                .stroke(delayWarning(c) ? Theme.warning : Theme.surface4, lineWidth: delayWarning(c) ? 1.5 : 1)
        )
    }

    private func fact(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title)
                .font(.system(size: 9))
                .foregroundColor(Theme.fg3)
            Text(value)
                .font(.system(size: 11))
                .foregroundColor(Theme.fg)
        }
    }

    private func latestClosedLabel(_ c: ProviderCandidateSummary) -> String {
        guard let t = c.latestClosedBarTimeUTC else { return "搜索后取数可知" }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f.string(from: t)
    }

    /// Prominent delay row (ADR-0057). Warning when delay exceeds one bar period.
    private func delayBanner(_ c: ProviderCandidateSummary) -> some View {
        let warn = delayWarning(c)
        let text = CaptureDelayPresentation.label(delaySeconds: c.delaySeconds)
        return HStack(spacing: 8) {
            Text(warn ? "数据延时（超过 1 个 bar 周期）" : "数据延时")
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(warn ? Theme.warning : Theme.fg2)
            Spacer()
            Text(text)
                .font(Theme.mono(12))
                .foregroundColor(warn ? Theme.warning : Theme.fg)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(warn ? Theme.warning.opacity(0.15) : Theme.surface3)
                .cornerRadius(4)
        }
        .padding(.vertical, 2)
        .accessibilityLabel(warn ? "数据延时警告 \(text)" : "数据延时 \(text)")
    }

    private func delayWarning(_ c: ProviderCandidateSummary) -> Bool {
        CaptureDelayPresentation.exceedsOneBarPeriod(
            delaySeconds: c.delaySeconds,
            timeframe: c.timeframe
        )
    }

    private func accessLabel(_ c: ProviderCandidateSummary) -> String {
        if c.requiresCredential && c.requiresPaidAccess { return "需凭据/套餐" }
        if c.requiresCredential { return "需凭据" }
        if c.requiresPaidAccess { return "可能需付费" }
        return "公开"
    }

    private func tierColor(_ tier: ProviderTrustTier) -> Color {
        switch tier {
        case .official: return Theme.success
        case .community: return Theme.warning
        case .unofficial: return Theme.danger
        }
    }
}
