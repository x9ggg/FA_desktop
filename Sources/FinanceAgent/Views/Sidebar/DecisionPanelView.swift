import SwiftUI

/// "决策"页：市场诊断三 chip → 诊断置信度 → 交易决策
/// （结论条 / 摘要行 / 四价行 / 置信度理由 / 分析理由）。
struct DecisionPanelView: View {
    @ObservedObject var vm: WorkbenchViewModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Text("AI 交易决策")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(Theme.fg)
                    Spacer()
                    if vm.dataQualityNoPlan != nil {
                        Button("复制说明") { vm.copyDataQualityNoPlan() }
                            .buttonStyle(.plain)
                            .font(.system(size: 11))
                            .foregroundColor(Theme.accent)
                    } else if vm.display != nil {
                        Button("复制结论") { vm.copyConclusion() }
                            .buttonStyle(.plain)
                            .font(.system(size: 11))
                            .foregroundColor(Theme.accent)
                    }
                    if vm.recordURL != nil {
                        Button("在 Finder 中显示 Trace") { vm.revealRecord() }
                            .buttonStyle(.plain)
                            .font(.system(size: 11))
                            .foregroundColor(Theme.accent)
                    }
                }
                // 这份结论属于哪个 Analysis Run / Market Series / 快照 / 模型 —— 与状态栏和 Trace 一致
                if !vm.analysisContextLine.isEmpty {
                    Text(vm.analysisContextLine)
                        .font(Theme.mono(10))
                        .foregroundColor(Theme.fg3)
                        .textSelection(.enabled)
                }
                if let status = vm.currentRunTerminalStatus {
                    Text("Analysis Run 状态：\(status.displayName)")
                        .font(Theme.mono(10))
                        .foregroundColor(status == .succeeded ? Theme.fg3 : Theme.warning)
                        .textSelection(.enabled)
                }
                if !vm.activeSeriesSummary.isEmpty {
                    Text(vm.activeSeriesSummary)
                        .font(Theme.mono(10))
                        .foregroundColor(Theme.fg3)
                        .textSelection(.enabled)
                }
                Text("实时推理流仅供进度检查；完整证据见 Analysis Trace 文件")
                    .font(.system(size: 10))
                    .foregroundColor(Theme.fg3)
                Text("分析仅供参考，不构成投资建议")
                    .font(.system(size: 10))
                    .foregroundColor(Theme.fg3)
                Divider().overlay(Theme.surface4)

                if let noPlan = vm.dataQualityNoPlan {
                    dataQualityNoPlanSection(noPlan)
                } else {
                    diagnosisSection
                    Divider().overlay(Theme.surface4)
                    tradeSection
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Theme.surface1)
    }

    private var d: AnalysisDisplay? { vm.display }

    private func dataQualityNoPlanSection(_ noPlan: DataQualityNoPlanOutcome) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Data-Quality No-Plan")
                .font(.system(size: 12, weight: .bold))
                .foregroundColor(SemanticColor.yellow)
            Text("行情未通过数据质量闸门，未调用模型，未生成 Reference Trading Plan。不合格 K 线仍可在图表中查看。")
                .font(.system(size: 11))
                .foregroundColor(Theme.fg)
                .fixedSize(horizontal: false, vertical: true)
            Text(noPlan.copyableExplanation)
                .font(Theme.mono(10))
                .foregroundColor(Theme.fg2)
                .textSelection(.enabled)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.surface2)
                .cornerRadius(Theme.radius)
            Button("复制完整说明") { vm.copyDataQualityNoPlan() }
                .buttonStyle(.plain)
                .font(.system(size: 11))
                .foregroundColor(Theme.accent)
        }
    }

    /// 决策页顶部的解释条（门槛压制 / 闸门短路）
    private func noticeBar(
        color: Color,
        text: String,
        actionTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "info.circle.fill")
                .foregroundColor(color)
                .font(.system(size: 11))
            Text(text)
                .font(.system(size: 11))
                .foregroundColor(Theme.fg)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button(actionTitle, action: action)
                .buttonStyle(.plain)
                .font(.system(size: 11))
                .foregroundColor(color)
        }
        .padding(8)
        .background(color.opacity(0.12))
        .overlay(RoundedRectangle(cornerRadius: Theme.radius).stroke(color.opacity(0.5), lineWidth: 1))
        .cornerRadius(Theme.radius)
    }

    // MARK: 市场诊断

    private var diagnosisSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("市场诊断")
                .font(.system(size: 12, weight: .bold))
                .foregroundColor(SemanticColor.blue)

            HStack(spacing: 8) {
                chip("趋势：\(d?.trendLabel ?? "—")",
                     color: d.map { CycleFormat.trendColor($0.trendLabel) } ?? Theme.fg3)
                chip("周期：\(d?.cycleText ?? "—")", color: d == nil ? Theme.fg3 : Color(hex: 0xC9D1D9))
                chip("阶段：\(d?.phaseText ?? "—")",
                     color: d == nil ? Theme.fg3
                        : (d!.phaseTransitioning ? SemanticColor.yellow : SemanticColor.blue))
            }

            if let score = d?.diagnosisConfidence {
                let color = SemanticColor.score(score)
                Text("市场判断置信度")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(Theme.fg)
                progressBar(score: score, color: color)
                Text("评分 \(score) / 100")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(color)
                if let reason = d?.diagnosisConfidenceReasoning, !reason.isEmpty {
                    Text("理由：\(reason)")
                        .font(.system(size: 12))
                        .foregroundColor(Color(hex: 0xC9D1D9))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func chip(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 12, weight: .bold))
            .foregroundColor(color)
            .lineLimit(2)
            .minimumScaleFactor(0.75)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .background(Theme.surface3)
            .cornerRadius(8)
    }

    private func progressBar(score: Int, color: Color) -> some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.surface3)
                Capsule()
                    .fill(color)
                    .frame(width: proxy.size.width * CGFloat(score) / 100)
            }
        }
        .frame(height: 10)
    }

    // MARK: 交易决策

    @ViewBuilder
    private var tradeSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Reference Trading Plan（决策支持，非自动执行）")
                .font(.system(size: 12, weight: .bold))
                .foregroundColor(Theme.fg)

            if vm.showTraderPlanEditor {
                traderPlanEditor
            }
            if let d {
                if d.planLifecycle == .expired {
                    noticeBar(
                        color: Theme.warning,
                        text: "Expired Trading Plan：下一根收盘棒已到达（或 Series Switch），此方案不再是当前方案，仅供回顾。",
                        actionTitle: "了解"
                    ) {}
                }

                if let notice = d.immediateNotice {
                    noticeBar(
                        color: SemanticColor.yellow,
                        text: "Immediate Opportunity Notice：\(notice.reason) 请重新检查当前价格。此提示不可回放，不是 Reference Trading Plan。",
                        actionTitle: "复制说明"
                    ) { vm.copyImmediateOpportunityNotice() }
                }

                if let conflict = d.analysisConflict {
                    noticeBar(
                        color: SemanticColor.red,
                        text: "Analysis Conflict：\(conflict.reason) — 不生成当前 Reference Trading Plan。",
                        actionTitle: "复制双方证据"
                    ) { vm.copyAnalysisConflict() }
                } else if d.gateShortcircuited {
                    noticeBar(
                        color: SemanticColor.blue,
                        text: "No-Plan 来源=程序闸门（Stage-One 短路，gate=\(d.gateResult)）：未调用 Stage Two 模型。",
                        actionTitle: "看决策路径"
                    ) { vm.selectedTab = .graph }
                } else if let src = d.noPlanSource, !d.hasOrder {
                    noticeBar(
                        color: SemanticColor.yellow,
                        text: "No-Plan 来源=\(src.displayLabel)。产品不记录实际成交或账户盈亏。",
                        actionTitle: "复制结论"
                    ) { vm.copyConclusion() }
                }

                if !d.forecastConflictNote.isEmpty {
                    Text("Forecast Conflict（情景矛盾）：\(d.forecastConflictNote)")
                        .font(.system(size: 10))
                        .foregroundColor(Theme.fg3)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if d.hasOrder {
                    conclusionBar(d)
                }
                summaryRow(d)
                if d.hasOrder {
                    pricesRow(d)
                    adoptionRow
                }
                if let conf = d.tradeConfidence {
                    Text("模型置信度 \(conf)/100（未校准 · 非胜率 · 非方案门槛）")
                        .font(.system(size: 11))
                        .foregroundColor(SemanticColor.score(conf))
                }
                if !d.tradeConfidenceReasoning.isEmpty, d.tradeConfidence != nil {
                    Text("置信度理由：\(d.tradeConfidenceReasoning)")
                        .font(.system(size: 12))
                        .foregroundColor(Color(hex: 0xC9D1D9))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(d.modelConfidenceDisclaimer)
                    .font(.system(size: 10))
                    .foregroundColor(Theme.fg3)
                if let trader = vm.lastTraderPlan {
                    traderPlanBlock(trader)
                }
                Text("分析理由")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(SemanticColor.purple)
                Text(d.reasoning.isEmpty ? "—" : d.reasoning)
                    .font(.system(size: 13))
                    .foregroundColor(Theme.fg)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(Theme.bg)
                    .cornerRadius(Theme.radius)
            } else {
                Text("等待分析")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(Theme.fg3)
            }
        }
    }

    /// 结论条：仅 R 倍数几何；不展示估计胜率（ADR-0003）
    private func conclusionBar(_ d: AnalysisDisplay) -> some View {
        HStack {
            Text(d.riskRewardText)
                .font(.system(size: 12, weight: .bold))
                .foregroundColor(d.riskRewardOK ? SemanticColor.green : SemanticColor.red)
            Spacer()
            Text(d.planLifecycle == .current ? "当前方案" : "已过期")
                .font(.system(size: 12, weight: .bold))
                .foregroundColor(d.planLifecycle == .current ? SemanticColor.blue : SemanticColor.gray)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Theme.surface3)
        .cornerRadius(8)
    }

    /// 摘要行：order_type + 方向 + 模型置信度（描述性）
    private func summaryRow(_ d: AnalysisDisplay) -> some View {
        let directionColor: Color = d.direction.contains("多") ? SemanticColor.green : SemanticColor.red
        return HStack(spacing: 12) {
            Text(d.hasOrder ? d.orderType : (d.noPlanSource.map { "无方案 · \($0.displayLabel)" } ?? d.orderType))
                .font(.system(size: 18, weight: .bold))
                .foregroundColor(d.hasOrder ? directionColor : SemanticColor.gray)
            if d.hasOrder {
                Text("方向 \(d.direction)")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(directionColor)
            }
            Spacer()
            if let conf = d.tradeConfidence {
                Text("模型置信度 \(conf)/100")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(SemanticColor.score(conf))
            }
        }
    }

    private func pricesRow(_ d: AnalysisDisplay) -> some View {
        HStack(spacing: 16) {
            priceCell("入场", d.entry)
            priceCell("TP1", d.tp1)
            priceCell("TP2", d.tp2)
            priceCell("止损", d.sl)
        }
    }

    private func priceCell(_ label: String, _ value: Double?) -> some View {
        Text("\(label)  \(formatPrice(value))")
            .font(Theme.mono(12))
            .foregroundColor(Color(hex: 0xC9D1D9))
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Plan Adoption：接受想法 ≠ 执行；修改另存为不可变 Trader Plan。
    private var adoptionRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("方案采纳（仅表示接受想法，不表示下单或成交）")
                .font(.system(size: 10))
                .foregroundColor(Theme.fg3)
            HStack(spacing: 10) {
                Button("采纳想法") { vm.adoptReferencePlanUnchanged() }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(SemanticColor.green)
                Button("修改并另存 Trader Plan") { vm.presentTraderPlanEditor() }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(SemanticColor.blue)
                Button("拒绝") { vm.rejectReferencePlan() }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(SemanticColor.red)
            }
        }
        .padding(.top, 4)
    }

    private var traderPlanEditor: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("修改并另存为 Trader Plan（不改写原 Reference Trading Plan）")
                .font(.system(size: 11, weight: .bold))
                .foregroundColor(SemanticColor.blue)
            TextField("入场", text: $vm.traderPlanDraftEntry)
            TextField("止损", text: $vm.traderPlanDraftStop)
            TextField("TP1", text: $vm.traderPlanDraftTP1)
            TextField("TP2（可选）", text: $vm.traderPlanDraftTP2)
            HStack {
                Button("保存 Trader Plan") { vm.commitTraderPlanModification() }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(SemanticColor.green)
                Button("取消") { vm.showTraderPlanEditor = false }
                    .buttonStyle(.plain)
                    .font(.system(size: 11))
                    .foregroundColor(Theme.fg3)
            }
            Text("保存仅记录想法差异，不表示执行或账户成交。")
                .font(.system(size: 10))
                .foregroundColor(Theme.fg3)
        }
        .padding(8)
        .background(Theme.surface2)
        .cornerRadius(Theme.radius)
    }

    private func traderPlanBlock(_ plan: TraderPlan) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Trader Plan（不可变 · 不改写原 Reference Trading Plan）")
                .font(.system(size: 11, weight: .bold))
                .foregroundColor(SemanticColor.purple)
            Text("采纳方式：\(plan.adoption.rawValue) · 源 Run \(plan.sourceRunID.shortPrefix)")
                .font(Theme.mono(10))
                .foregroundColor(Theme.fg3)
            if !plan.differences.isEmpty {
                Text("差异：\(plan.differences.joined(separator: "；"))")
                    .font(.system(size: 11))
                    .foregroundColor(Theme.fg2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(plan.note)
                .font(.system(size: 11))
                .foregroundColor(Theme.fg3)
            Text("产品不记录实际交易、经纪商成交或账户胜率。")
                .font(.system(size: 10))
                .foregroundColor(Theme.fg3)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface2)
        .cornerRadius(Theme.radius)
    }
}
