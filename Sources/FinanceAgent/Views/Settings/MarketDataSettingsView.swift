import SwiftUI

/// Market Data Provider catalog & connectivity (ADR-0054).
/// Portfolio is credential-free; settings never collect API keys/tokens for market sources.
struct MarketDataSettingsView: View {
    @ObservedObject var vm: WorkbenchViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var statusLines: [String: String] = [:]
    @State private var busyProviderID: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("行情数据源")
                .font(.system(size: 15, weight: .semibold))
                .padding(.bottom, 8)
            Text("当前组合均为免注册公开接口，无需 API Key / Token。AI 模型 Key 请在「AI 设置」中配置。")
                .font(.system(size: 11))
                .foregroundColor(Theme.fg3)
                .padding(.bottom, 12)

            // Primary/backup order is independent of LLM ProviderSettings (settings.json → market_provider_order).
            GroupBox("各市场主备顺序（配置，非自动 failover）") {
                VStack(alignment: .leading, spacing: 6) {
                    orderLine("A股", vm.settings.marketProviderOrder.aShare)
                    orderLine("港股", vm.settings.marketProviderOrder.hongKong)
                    orderLine("美股", vm.settings.marketProviderOrder.us)
                    orderLine("加密", vm.settings.marketProviderOrder.crypto)
                    Text("顺序写入 settings.json 的 market_provider_order；主源故障时仅提示备源，切换须你确认。")
                        .font(.system(size: 10))
                        .foregroundColor(Theme.fg3)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(4)
            }
            .padding(.bottom, 12)

            Text("默认仅启用 Official 源（Binance）。其余源保留完整代码，需在此显式启用；启用前可查看信任层级与已知限制。")
                .font(.system(size: 11))
                .foregroundColor(Theme.fg3)
                .padding(.bottom, 12)

            Form {
                ForEach(vm.providerCatalog) { provider in
                    Section {
                        HStack {
                            Text(provider.displayName)
                                .font(.system(size: 13, weight: .semibold))
                            Spacer()
                            Text(provider.trustTier.displayName)
                                .font(.system(size: 11, weight: .bold))
                                .foregroundColor(tierColor(provider.trustTier))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Theme.surface3)
                                .cornerRadius(4)
                        }
                        Text(provider.limitationSummary)
                            .font(.system(size: 10))
                            .foregroundColor(Theme.fg3)

                        Text(provider.id == MarketDataProviderID.binance
                             ? "公开行情接口，无需 API Key"
                             : "当前接入无需凭据")
                            .font(.system(size: 10))
                            .foregroundColor(Theme.fg3)

                        Toggle(
                            "启用此数据源",
                            isOn: Binding(
                                get: { vm.isMarketProviderEnabled(providerID: provider.id) },
                                set: { vm.setMarketProviderEnabled(providerID: provider.id, enabled: $0) }
                            )
                        )
                        .font(.system(size: 12))
                        .help(provider.trustTier == .official
                              ? "Official 源默认启用；关闭后需在此重新打开"
                              : "非 Official 源默认关闭；启用即表示你已知晓上方信任层级与限制")

                        HStack {
                            Button(busyProviderID == provider.id ? "测试中…" : "连通性测试") {
                                testConnectivity(providerID: provider.id)
                            }
                            .disabled(busyProviderID != nil)
                            if let line = statusLines[provider.id], !line.isEmpty {
                                Text(line)
                                    .font(.system(size: 10))
                                    .foregroundColor(Theme.fg2)
                                    .lineLimit(2)
                            }
                        }
                    }
                }
            }
            .formStyle(.grouped)

            HStack {
                Spacer()
                Button("完成") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 12)
        }
        .padding(20)
        .frame(width: 560, height: 640)
        .background(Theme.surface1)
    }

    private func tierColor(_ tier: ProviderTrustTier) -> Color {
        switch tier {
        case .official: return Theme.success
        case .community: return Theme.warning
        case .unofficial: return Theme.danger
        }
    }

    private func orderLine(_ market: String, _ ids: [String]) -> some View {
        let names = ids.map { id in
            InitialProviderPortfolio.descriptor(id: id)?.displayName ?? id
        }.joined(separator: " → ")
        return HStack(alignment: .top, spacing: 8) {
            Text(market)
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 36, alignment: .leading)
            Text(names.isEmpty ? "—" : names)
                .font(.system(size: 11))
                .foregroundColor(Theme.fg2)
                .textSelection(.enabled)
        }
    }

    private func testConnectivity(providerID: String) {
        busyProviderID = providerID
        statusLines[providerID] = "测试中…"
        Task { @MainActor in
            let result = await vm.testProviderConnectivity(providerID: providerID)
            busyProviderID = nil
            switch result {
            case .success(let msg):
                statusLines[providerID] = msg
            case .failure(let err):
                statusLines[providerID] = "失败：\(err.message)"
            }
        }
    }
}
