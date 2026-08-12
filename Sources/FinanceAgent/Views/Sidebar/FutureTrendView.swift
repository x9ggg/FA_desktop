import SwiftUI

/// "未来走势"页：下根K线预期 + 下个市场周期预期。
struct FutureTrendView: View {
    @ObservedObject var vm: WorkbenchViewModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text("未来走势预期")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(Theme.fg)
                Text("Model Forecast Probability（模型预测概率）— 未校准概率，非历史频率、非方案门槛、非准确率")
                    .font(.system(size: 10))
                    .foregroundColor(Theme.fg3)
                    .fixedSize(horizontal: false, vertical: true)
                Text("预测仅供参考，不构成投资建议；与 Model Confidence / Accuracy / 回放胜率严格区分")
                    .font(.system(size: 10))
                    .foregroundColor(Theme.fg3)
                Divider().overlay(Theme.surface4)

                nextBarSection
                Divider().overlay(Theme.surface4)
                nextCycleSection
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Theme.surface1)
    }

    private var d: AnalysisDisplay? { vm.display }

    // MARK: 下一根K线预期

    @ViewBuilder
    private var nextBarSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("下一根K线预期 · Model Forecast Probability")
                .font(.system(size: 12, weight: .bold))
                .foregroundColor(Color(hex: 0x79C0FF))

            if !vm.settings.general.enableNextBarPrediction {
                Text("已在通用设置中关闭「下根K线预期」（节省 token）。开启后重新分析可查看。")
                    .font(.system(size: 11))
                    .foregroundColor(Theme.fg3)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let pred = d?.nextBar, pred.visible {
                Text(pred.headline)
                    .font(.system(size: 14, weight: .bold))
                    .foregroundColor(pred.color)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(8)
                    .background(Theme.surface3)
                    .cornerRadius(Theme.radius)
                if !pred.reasoning.isEmpty {
                    reasoningBox(pred.reasoning)
                }
            } else {
                Text("—")
                    .font(.system(size: 13))
                    .foregroundColor(Theme.fg3)
            }
        }
    }

    // MARK: 下一个市场周期预期

    @ViewBuilder
    private var nextCycleSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("市场周期预测（+20 已收盘棒）· Model Forecast Probability")
                .font(.system(size: 12, weight: .bold))
                .foregroundColor(Color(hex: 0x79C0FF))

            if let pred = d?.nextCycle, pred.visible {
                if pred.unpredictable {
                    Text("不可预测")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundColor(SemanticColor.gray)
                        .frame(maxWidth: .infinity)
                        .padding(8)
                        .background(Theme.surface3)
                        .cornerRadius(Theme.radius)
                } else {
                    // Top-3 概率 chip
                    HStack(spacing: 8) {
                        ForEach(0..<3, id: \.self) { i in
                            if i < pred.top3.count {
                                cycleChip("\(pred.top3[i].0)的概率为\(pred.top3[i].1)%", color: pred.color)
                            } else {
                                cycleChip("—", color: SemanticColor.gray)
                            }
                        }
                    }
                    Text("方向：\(pred.directionZH)")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(pred.color)
                        .frame(maxWidth: .infinity)
                    if !pred.restLine.isEmpty {
                        Text(pred.restLine)
                            .font(.system(size: 11))
                            .foregroundColor(Color(hex: 0xC9D1D9))
                            .padding(6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Theme.bg)
                            .cornerRadius(Theme.radius)
                    }
                }
                if !pred.reasoning.isEmpty {
                    reasoningBox(pred.reasoning)
                }
            } else {
                Text("—")
                    .font(.system(size: 13))
                    .foregroundColor(Theme.fg3)
            }
        }
    }

    private func cycleChip(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 12, weight: .bold))
            .foregroundColor(color)
            .lineLimit(3)
            .minimumScaleFactor(0.7)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .background(Theme.surface3)
            .cornerRadius(8)
    }

    private func reasoningBox(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 13))
            .foregroundColor(Theme.fg)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(Theme.bg)
            .cornerRadius(Theme.radius)
    }
}
