import SwiftUI

/// 5 步流程条（数据/快照/诊断/决策/追问），四态圆点 + 发光，高 52。
struct FlowBarView: View {
    var steps: [FlowStep]

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(steps.enumerated()), id: \.element.id) { index, step in
                StepView(step: step)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Theme.surface2)
                    .overlay(
                        RoundedRectangle(cornerRadius: Theme.radius)
                            .stroke(Theme.surface4, lineWidth: 1)
                    )
                    .cornerRadius(Theme.radius)
                if index < steps.count - 1 {
                    Rectangle()
                        .fill(Theme.surface4)
                        .frame(width: 22, height: 1)
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(height: 52)
        .background(Theme.surface1)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.surface4).frame(height: 1)
        }
    }

    private struct StepView: View {
        var step: FlowStep

        private var dotColor: Color {
            switch step.status {
            case .idle: return Theme.fg3
            case .active: return Theme.accent
            case .done: return Theme.success
            case .error: return Theme.danger
            }
        }

        var body: some View {
            HStack(spacing: 8) {
                ZStack {
                    if step.status == .active {
                        // 系统 spinner：自带动画与无障碍语义，同时省掉两段装饰绘制
                        ProgressView()
                            .controlSize(.small)
                            .scaleEffect(0.6)
                    } else {
                        Circle()
                            .fill(dotColor)
                            .frame(width: 10, height: 10)
                    }
                }
                .frame(width: 18, height: 18)

                VStack(alignment: .leading, spacing: 1) {
                    Text(step.name)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(step.status == .idle ? Theme.fg2 : Theme.fg)
                    Text(step.caption)
                        .font(.system(size: 10))
                        .foregroundColor(Theme.fg2)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6)
        }
    }
}
