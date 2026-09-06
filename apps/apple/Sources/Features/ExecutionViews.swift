import AgentCore
import DesignSystem
import SwiftUI

struct StepCard: View {
    let step: StepItem
    @State private var expanded = false

    private var stateText: String {
        switch step.state {
        case .proposed: "等待执行"
        case .running: "执行中"
        case .completed: "已完成"
        case .permissionDenied: "权限被拒"
        case .failed: "失败"
        }
    }

    private var stateColor: Color {
        switch step.state {
        case .completed: .green
        case .failed, .permissionDenied: .red
        case .running: .blue
        case .proposed: .orange
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            Button { withAnimation(.easeInOut(duration: 0.16)) { expanded.toggle() } } label: {
                HStack {
                    Image(systemName: "wrench.and.screwdriver")
                    Text(step.toolName).font(.system(size: 13, weight: .semibold))
                    Spacer()
                    Circle().fill(stateColor).frame(width: 7, height: 7)
                    Text(stateText).font(Typography.metadata).foregroundStyle(.secondary)
                    Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.caption2)
                }
            }
            .buttonStyle(.plain)
            if expanded {
                switch step.state {
                case let .failed(reason), let .permissionDenied(reason):
                    Text(reason).foregroundStyle(.red).font(.callout).textSelection(.enabled)
                default: EmptyView()
                }
                Text(step.arguments.value).font(Typography.terminalOutput).textSelection(.enabled)
                if !step.output.isEmpty { Text(step.output).font(Typography.terminalOutput).textSelection(.enabled) }
                if let result = step.result, !result.value.isEmpty {
                    Divider()
                    Text(result.value).font(Typography.terminalOutput).textSelection(.enabled)
                }
                if let status = step.exitStatus { Text(status).font(Typography.metadata).foregroundStyle(.secondary) }
            }
        }
        .padding(Spacing.md)
        .background(Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: CornerRadius.md))
        .overlay { RoundedRectangle(cornerRadius: CornerRadius.md).stroke(SemanticColor.separator, lineWidth: 0.5) }
    }
}

struct NoticeCard: View {
    let notice: NoticeItem
    var body: some View {
        Label(notice.text, systemImage: notice.kind == .blocking ? "exclamationmark.triangle" : "info.circle")
            .font(.system(size: 12))
            .foregroundStyle(notice.kind == .blocking ? Color.orange : Color.secondary)
            .padding(Spacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.orange.opacity(notice.kind == .blocking ? 0.08 : 0.03), in: RoundedRectangle(cornerRadius: CornerRadius.sm))
    }
}

