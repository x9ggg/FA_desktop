import SwiftUI

/// Forecast Evaluation, deterministic Plan Replay, and side-by-side Model Comparison.
struct EvaluationPanelView: View {
    @ObservedObject var vm: WorkbenchViewModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("事后评估")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(Theme.fg)
                Text("预测准确率、模型置信度、模型预测概率与方案回放胜率是不同指标。以下结果不会改写原 Analysis Run 或 Reference Trading Plan。")
                    .font(.system(size: 10))
                    .foregroundColor(Theme.fg3)
                    .fixedSize(horizontal: false, vertical: true)

                forecastSection
                Divider().overlay(Theme.surface4)
                replaySection
                Divider().overlay(Theme.surface4)
                comparisonSection
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Theme.surface1)
    }

    private var forecastSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Forecast Evaluation")
                .font(.system(size: 12, weight: .bold))
                .foregroundColor(SemanticColor.blue)

            if let evaluation = vm.analysisEvidenceView.currentNextBarEvaluation {
                metricCard(
                    title: "下一棒预测",
                    lines: [
                        "观测方向：\(evaluation.observedDirection.displayZH) · \(evaluation.hit ? "命中" : "未命中")",
                        String(format: "Brier Score：%.4f", evaluation.brierScore),
                        "目标棒 UTC(ms)：\(Int(evaluation.targetBarOpenTimeUTCMs))",
                    ]
                )
            } else {
                pendingLine("下一棒 Forecast Evaluation：等待目标棒收盘或当前运行未输出该预测")
            }

            if let report = vm.analysisEvidenceView.nextBarAccuracyReport {
                metricCard(title: "Next-Bar Forecast Accuracy", lines: [report.summaryLine])
            } else {
                pendingLine(
                    "Next-Bar Forecast Accuracy：暂无可用评估样本（当前 n=\(vm.analysisEvidenceView.nextBarAccuracySampleCount)）"
                )
            }

            if let evaluation = vm.analysisEvidenceView.currentCycleEvaluation {
                metricCard(
                    title: "市场周期预测（固定 +20 收盘棒）",
                    lines: [
                        "观测周期：\(evaluation.observedCycle.displayZH) · \(evaluation.hit ? "命中" : "未命中")",
                        String(format: "Brier Score：%.4f", evaluation.brierScore),
                        "Classifier：\(evaluation.classifierVersion) · Strategy Version：\(evaluation.cohort.strategyVersion)",
                    ]
                )
            } else {
                pendingLine("Cycle Forecast Evaluation：等待第 20 根目标棒收盘")
            }

            if let report = vm.analysisEvidenceView.cycleAccuracyReport {
                metricCard(title: "Cycle Forecast Accuracy", lines: [report.summaryLine])
            } else {
                pendingLine(
                    "Cycle Forecast Accuracy：暂无可用评估样本（当前 n=\(vm.analysisEvidenceView.cycleAccuracySampleCount)）"
                )
            }
        }
    }

    private var replaySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Plan Replay Outcome")
                .font(.system(size: 12, weight: .bold))
                .foregroundColor(SemanticColor.purple)
            if let replay = vm.analysisEvidenceView.currentReplayOutcome {
                let r = PlanReplayPresentation.formatRMultiple(replay.primaryPnL.rMultiple)
                metricCard(
                    title: "\(replay.displayStateLabel) · \(r)",
                    lines: [
                        replay.policyVersion.displayLabel,
                        replay.extendedTargetHit == nil ? "TP2：未命中或未设置" : "TP2：Extended Target Hit（不改变 Primary Replay P&L）",
                        replay.hypotheticalDisclaimer,
                    ]
                )
            } else {
                pendingLine("尚无可显示的方案回放；无方案或等待 Entry Window 的下一根收盘棒")
            }

            if let report = vm.analysisEvidenceView.replayWinRateReport {
                metricCard(title: "Preliminary Replay Win Rate", lines: [report.summaryLine])
            } else {
                pendingLine(
                    "Preliminary Replay Win Rate：暂无可用评估样本（当前 n=\(vm.analysisEvidenceView.replayWinRateSampleCount)）"
                )
            }
        }
    }

    private var comparisonSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Model Comparison")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(SemanticColor.yellow)
                Spacer()
                Button("对比最新同快照模型") { vm.compareLatestCompatibleRuns() }
                    .buttonStyle(.plain)
                    .font(.system(size: 10))
                    .foregroundColor(Theme.accent)
            }

            if let comparison = vm.lastModelComparison {
                Text(comparison.disclaimer)
                    .font(.system(size: 10))
                    .foregroundColor(Theme.fg3)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(alignment: .top, spacing: 8) {
                    ForEach(comparison.runs) { run in
                        runCard(run)
                    }
                }
                if !comparison.agreements.isEmpty {
                    Text("共识：" + comparison.agreements.map(\.field).joined(separator: "、"))
                        .font(.system(size: 10))
                        .foregroundColor(Theme.fg2)
                }
                ForEach(comparison.differences) { delta in
                    Text("差异 \(delta.field)：\(delta.values.joined(separator: " | "))")
                        .font(Theme.mono(10))
                        .foregroundColor(Theme.fg2)
                        .textSelection(.enabled)
                }
                ForEach(comparison.forecastConflicts) { item in
                    Text("Forecast Conflict · Run \(item.runID.shortPrefix)：\(item.conflict.note)")
                        .font(.system(size: 10))
                        .foregroundColor(Theme.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                pendingLine("选择不同模型在同一 Analysis Snapshot 上创建 Alternative-Model Run 后，可在这里并排比较；不会投票或合并方案。")
            }
        }
    }

    private func runCard(_ run: ModelComparisonRunView) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Run \(run.runID.shortPrefix)")
                .font(Theme.mono(10))
                .foregroundColor(Theme.accent)
            Text(run.strategyVersion.modelID)
                .font(.system(size: 11, weight: .bold))
                .foregroundColor(Theme.fg)
            Text("Reference Trading Plan：\(run.orderType) \(run.orderDirection ?? "—")")
                .font(.system(size: 10))
                .foregroundColor(Theme.fg2)
            Text("入场 \(number(run.entryPrice)) · 止损 \(number(run.stopLossPrice)) · TP1 \(number(run.takeProfit1))")
                .font(Theme.mono(9))
                .foregroundColor(Theme.fg3)
            if let conflict = run.forecastConflict {
                Text("Forecast Conflict：\(conflict.note)")
                    .font(.system(size: 9))
                    .foregroundColor(Theme.warning)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface2)
        .cornerRadius(Theme.radius)
    }

    private func metricCard(title: String, lines: [String]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 11, weight: .bold))
                .foregroundColor(Theme.fg)
            ForEach(lines, id: \.self) { line in
                Text(line)
                    .font(.system(size: 10))
                    .foregroundColor(Theme.fg2)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface2)
        .cornerRadius(Theme.radius)
    }

    private func pendingLine(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10))
            .foregroundColor(Theme.fg3)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func number(_ value: Double?) -> String {
        value.map { String(format: "%.6g", $0) } ?? "—"
    }
}
