import DesignSystem
import RuntimeContracts
import SwiftUI

/// runtime 状态与 capability 展示。这是首个真正跑通 boot -> capability 协商的界面：
/// 它验证的不是"能显示文字"，而是上层确实只通过 capability 了解运行时，
/// 没有读 runtimeID 去分支（CLAUDE.md：runtimeID 仅用于诊断展示与日志关联）。
struct RuntimeStatusView: View {
    @Environment(AppEnvironment.self) private var environment

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.lg) {
                switch environment.bootState {
                case .notBooted:
                    statusLine("尚未启动", isRunning: false, failed: false)
                case .booting:
                    statusLine("正在启动 runtime", isRunning: true, failed: false)
                case let .ready(info):
                    statusLine("runtime 就绪", isRunning: true, failed: false)
                    runtimeSummary(info)
                    capabilityGrid(info.capabilities)
                    limitsSection(info.limits)
                case let .failed(reason):
                    // 失败原因必须显示出来。静默失败会让"缺哪个包组"这类问题
                    // 退化成一个无从下手的空白界面。
                    statusLine("runtime 启动失败", isRunning: false, failed: true)
                    Text(reason)
                        .font(Typography.terminalOutput)
                        .foregroundStyle(SemanticColor.secondaryText)
                        .textSelection(.enabled)
                }

                if let workspace = environment.workspaceRoot {
                    Divider()
                    labeledRow("工作区", workspace.absolutePath)
                }
            }
            .padding(Spacing.xl)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .navigationTitle("运行时")
    }

    private func statusLine(_ text: String, isRunning: Bool, failed: Bool) -> some View {
        HStack(spacing: Spacing.sm) {
            Circle()
                .fill(SemanticColor.runState(isRunning, failed: failed))
                .frame(width: Spacing.sm, height: Spacing.sm)
            Text(text).font(Typography.sessionTitle)
        }
    }

    private func runtimeSummary(_ info: RuntimeInfo) -> some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            labeledRow("运行时", "\(info.runtimeID) \(info.runtimeVersion)")
            labeledRow("guest 平台", info.guestPlatform.rawValue)
            labeledRow("base 镜像", info.baseImageDigest.hexValue)
        }
    }

    private func capabilityGrid(_ capabilities: RuntimeCapabilities) -> some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            Text("能力").font(Typography.sessionTitle)
            labeledRow("PTY", capabilities.pty ? "支持" : "不支持")
            labeledRow("并行执行", capabilities.parallelExec ? "支持" : "不支持")
            labeledRow("网络", capabilities.network ? "可用" : "不可用")
            labeledRow("进程快照", capabilities.processCheckpoint ? "支持" : "不支持")
            labeledRow("宿主挂载", capabilities.hostMounts ? "支持" : "不支持")
            labeledRow("包安装", packageInstallText(capabilities.packageInstall))
        }
    }

    private func limitsSection(_ limits: RuntimeLimits) -> some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            Text("限制").font(Typography.sessionTitle)
            labeledRow("最大内存", "\(limits.maxMemoryBytes / 1024 / 1024) MB")
            labeledRow("后台执行", backgroundExecutionText(limits.backgroundExecution))
        }
    }

    private func packageInstallText(_ capability: PackageInstallCapability) -> String {
        switch capability {
        case .none: "不支持"
        case .packageGroupsOnly: "仅预置包组"
        case .openRepository: "开放仓库"
        }
    }

    private func backgroundExecutionText(_ policy: BackgroundExecutionPolicy) -> String {
        switch policy {
        case .foregroundOnly: "仅前台"
        case .systemBudgeted: "系统预算内"
        case .unrestricted: "不受限"
        }
    }

    private func labeledRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.sm) {
            Text(label)
                .font(Typography.metadata)
                .foregroundStyle(SemanticColor.secondaryText)
                .frame(width: 76, alignment: .leading)
            Text(value)
                .font(Typography.terminalOutput)
                .textSelection(.enabled)
        }
    }
}
