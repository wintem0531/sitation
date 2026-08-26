import DesignSystem
import SwiftUI

/// Apple 客户端的主界面骨架。
///
/// 当前只实现可评审的 Presentation 层交互。项目、消息和执行步骤仍是本地预览数据，
/// 等 Persistence/AgentCore 提供 projection 后再替换数据源；视图不会越过
/// `AppEnvironment` 直接接触 runtime。
struct RootView: View {
    @Environment(AppEnvironment.self) private var environment

    @State private var section: AppSection = .projects
    @State private var selectedProjectID = ProjectPreview.samples[0].id
    @State private var selectedChatID = ChatPreview.samples[0].id
    @State private var isInspectorPresented = true
    @State private var isExecutionExpanded = true
    @State private var composerText = ""
    @State private var sentMessages: [String] = []

    private var selectedProject: ProjectPreview {
        ProjectPreview.samples.first(where: { $0.id == selectedProjectID }) ?? ProjectPreview.samples[0]
    }

    private var selectedChat: ChatPreview {
        ChatPreview.samples.first(where: { $0.id == selectedChatID }) ?? ChatPreview.samples[0]
    }

    var body: some View {
        NavigationSplitView {
            SidebarView(
                section: $section,
                selectedProjectID: $selectedProjectID,
                selectedChatID: $selectedChatID
            )
            .navigationSplitViewColumnWidth(min: 220, ideal: 232, max: 260)
        } detail: {
            HStack(spacing: 0) {
                Group {
                    switch section {
                    case .chats:
                        ChatDetailView(
                            chat: selectedChat,
                            composerText: $composerText,
                            sentMessages: $sentMessages
                        )
                    case .projects:
                        ProjectConversationView(
                            project: selectedProject,
                            isExecutionExpanded: $isExecutionExpanded,
                            composerText: $composerText,
                            sentMessages: $sentMessages
                        )
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if section == .projects, isInspectorPresented {
                    Divider()
                    ProjectInspectorView(project: selectedProject)
                        .frame(minWidth: 252, idealWidth: 276, maxWidth: 310)
                }
            }
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    if section == .projects {
                        Button {
                            withAnimation(.easeInOut(duration: 0.18)) {
                                isInspectorPresented.toggle()
                            }
                        } label: {
                            Label(
                                isInspectorPresented ? "隐藏项目详情" : "显示项目详情",
                                systemImage: "sidebar.trailing"
                            )
                        }
                        .help(isInspectorPresented ? "隐藏项目详情" : "显示项目详情")
                    }

                    Menu {
                        Button("导出项目（即将支持）") {}
                            .disabled(true)
                        Button("项目设置（即将支持）") {}
                            .disabled(true)
                    } label: {
                        Label("更多", systemImage: "ellipsis.circle")
                    }
                }
            }
        }
        .navigationSplitViewStyle(.balanced)
        .task {
            await environment.boot()
        }
    }
}

private enum AppSection: String, CaseIterable, Identifiable {
    case chats = "聊天"
    case projects = "项目"

    var id: String { rawValue }
}

private struct ProjectPreview: Identifiable, Hashable {
    let id: String
    let title: String
    let subtitle: String
    let updatedAt: String
    let isActive: Bool

    static let samples = [
        ProjectPreview(
            id: "dependency-migration",
            title: "依赖迁移计划",
            subtitle: "正在整理依赖与版本",
            updatedAt: "10:24",
            isActive: true
        ),
        ProjectPreview(
            id: "auth-refactor",
            title: "用户认证重构",
            subtitle: "上次打开于昨天",
            updatedAt: "昨天",
            isActive: false
        ),
        ProjectPreview(
            id: "payment-upgrade",
            title: "支付模块升级",
            subtitle: "尚未开始",
            updatedAt: "周一",
            isActive: false
        ),
        ProjectPreview(
            id: "data-import",
            title: "数据导入工具",
            subtitle: "需求梳理",
            updatedAt: "上周",
            isActive: false
        ),
    ]
}

private struct ChatPreview: Identifiable, Hashable {
    let id: String
    let title: String
    let updatedAt: String

    static let samples = [
        ChatPreview(id: "swift-question", title: "Swift 并发问题", updatedAt: "11:08"),
        ChatPreview(id: "copy-edit", title: "润色产品说明", updatedAt: "昨天"),
        ChatPreview(id: "trip-plan", title: "整理周末计划", updatedAt: "周一"),
    ]
}

private struct SidebarView: View {
    @Binding var section: AppSection
    @Binding var selectedProjectID: String
    @Binding var selectedChatID: String
    @State private var searchText = ""

    private var filteredProjects: [ProjectPreview] {
        guard !searchText.isEmpty else { return ProjectPreview.samples }
        return ProjectPreview.samples.filter { $0.title.localizedCaseInsensitiveContains(searchText) }
    }

    private var filteredChats: [ChatPreview] {
        guard !searchText.isEmpty else { return ChatPreview.samples }
        return ChatPreview.samples.filter { $0.title.localizedCaseInsensitiveContains(searchText) }
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: Spacing.md) {
                HStack(spacing: Spacing.sm) {
                    Image(systemName: "point.3.connected.trianglepath.dotted")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(.blue)
                        .frame(width: 28, height: 28)
                    Text("Sitation")
                        .font(.system(size: 20, weight: .semibold))
                    Spacer()
                }

                Picker("内容类型", selection: $section) {
                    ForEach(AppSection.allCases) { item in
                        Text(item.rawValue).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .onChange(of: section) { _, _ in
                    searchText = ""
                }

                Button {
                    // 创建动作等待领域层落地；当前按钮只保留视觉与键盘入口。
                } label: {
                    Label(section == .projects ? "新建项目" : "新建聊天", systemImage: "plus")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .help(section == .projects ? "项目创建即将支持" : "聊天创建即将支持")

                HStack(spacing: Spacing.sm) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField(section == .projects ? "搜索项目" : "搜索聊天", text: $searchText)
                        .textFieldStyle(.plain)
                    Text("⌘K")
                        .font(Typography.metadata)
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, Spacing.md)
                .frame(height: 36)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: CornerRadius.sm))
                .overlay {
                    RoundedRectangle(cornerRadius: CornerRadius.sm)
                        .stroke(SemanticColor.separator, lineWidth: 0.5)
                }
            }
            .padding(.horizontal, Spacing.md)
            .padding(.top, Spacing.lg)
            .padding(.bottom, Spacing.md)

            Group {
                switch section {
                case .projects:
                    List(selection: $selectedProjectID) {
                    Section("最近项目") {
                        ForEach(filteredProjects) { project in
                            ProjectRow(project: project)
                                .tag(project.id)
                        }
                    }
                    }
                case .chats:
                    List(selection: $selectedChatID) {
                    Section("最近聊天") {
                        ForEach(filteredChats) { chat in
                            ChatRow(chat: chat)
                                .tag(chat.id)
                        }
                    }
                    }
                }
            }
            #if os(macOS)
            .listStyle(.sidebar)
            #endif

            Divider()
            VStack(spacing: Spacing.sm) {
                StatusRow(icon: "desktopcomputer", label: "本机", value: "开发预览", color: .green)
                StatusRow(icon: "icloud", label: "同步", value: "尚未启用", color: .secondary)
            }
            .padding(Spacing.md)
        }
        .navigationTitle("")
    }
}

private struct ProjectRow: View {
    let project: ProjectPreview

    var body: some View {
        HStack(alignment: .top, spacing: Spacing.sm) {
            Circle()
                .fill(project.isActive ? Color.blue : Color.secondary.opacity(0.35))
                .frame(width: 7, height: 7)
                .padding(.top, 6)
            VStack(alignment: .leading, spacing: 3) {
                Text(project.title)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                Text(project.subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: Spacing.xs)
            Text(project.updatedAt)
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 3)
    }
}

private struct ChatRow: View {
    let chat: ChatPreview

    var body: some View {
        HStack(spacing: Spacing.sm) {
            Image(systemName: "bubble.left")
                .foregroundStyle(.secondary)
            Text(chat.title)
                .font(.system(size: 13))
                .lineLimit(1)
            Spacer()
            Text(chat.updatedAt)
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 3)
    }
}

private struct StatusRow: View {
    let icon: String
    let label: String
    let value: String
    let color: Color

    var body: some View {
        HStack(spacing: Spacing.sm) {
            Image(systemName: icon)
                .frame(width: 18)
            Text(label)
            Spacer()
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
            Text(value)
                .foregroundStyle(.secondary)
        }
        .font(Typography.metadata)
    }
}

private struct ProjectConversationView: View {
    let project: ProjectPreview
    @Binding var isExecutionExpanded: Bool
    @Binding var composerText: String
    @Binding var sentMessages: [String]

    var body: some View {
        VStack(spacing: 0) {
            ConversationHeader(
                title: project.title,
                subtitle: "项目 · 本机预览",
                icon: "folder"
            )

            Divider()

            ScrollView {
                LazyVStack(alignment: .leading, spacing: Spacing.xl) {
                    TimestampLabel(text: "今天 10:24")
                    UserMessageBubble(text: "整理项目依赖并生成迁移计划，输出到 docs/migration-plan.md。")
                    AssistantMessage(
                        isExecutionExpanded: $isExecutionExpanded,
                        sentMessages: sentMessages
                    )
                }
                .frame(maxWidth: 760, alignment: .leading)
                .padding(.horizontal, Spacing.xl)
                .padding(.vertical, Spacing.xl)
                .frame(maxWidth: .infinity)
            }

            ComposerView(
                placeholder: "描述你想让 Sitation 完成的任务…",
                text: $composerText,
                onSend: send
            )
            .frame(maxWidth: 820)
            .padding(.horizontal, Spacing.xl)
            .padding(.bottom, Spacing.lg)
        }
        .background(Color.primary.opacity(0.018))
    }

    private func send() {
        let message = composerText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else { return }
        sentMessages.append(message)
        composerText = ""
    }
}

private struct ChatDetailView: View {
    let chat: ChatPreview
    @Binding var composerText: String
    @Binding var sentMessages: [String]

    var body: some View {
        VStack(spacing: 0) {
            ConversationHeader(title: chat.title, subtitle: "纯聊天", icon: "bubble.left")
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Spacing.xl) {
                    TimestampLabel(text: "今天 11:08")
                    UserMessageBubble(text: "Swift 里的 actor 和传统锁应该怎么选择？")
                    HStack(alignment: .top, spacing: Spacing.md) {
                        AgentAvatar()
                        VStack(alignment: .leading, spacing: Spacing.sm) {
                            Text("Sitation")
                                .font(.system(size: 14, weight: .semibold))
                            Text("如果状态天然属于一个异步对象，优先使用 actor；如果只是保护很小的同步临界区，锁通常更直接。纯聊天模式不会启动本地运行环境，也不会创建项目文件。")
                                .font(Typography.messageBody)
                                .lineSpacing(5)
                                .textSelection(.enabled)
                        }
                    }
                    ForEach(sentMessages, id: \.self) { text in
                        UserMessageBubble(text: text)
                    }
                }
                .frame(maxWidth: 720, alignment: .leading)
                .padding(Spacing.xl)
                .frame(maxWidth: .infinity)
            }
            ComposerView(
                placeholder: "询问任何问题…",
                text: $composerText,
                showsAgentControls: false,
                onSend: send
            )
            .frame(maxWidth: 780)
            .padding(.horizontal, Spacing.xl)
            .padding(.bottom, Spacing.lg)
        }
    }

    private func send() {
        let message = composerText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else { return }
        sentMessages.append(message)
        composerText = ""
    }
}

private struct ConversationHeader: View {
    let title: String
    let subtitle: String
    let icon: String

    var body: some View {
        HStack(spacing: Spacing.md) {
            Image(systemName: icon)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                Text(subtitle)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text("未保存的预览")
                .font(Typography.metadata)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, Spacing.lg)
        .frame(height: 52)
    }
}

private struct TimestampLabel: View {
    let text: String

    var body: some View {
        Text(text)
            .font(Typography.metadata)
            .foregroundStyle(.tertiary)
    }
}

private struct UserMessageBubble: View {
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: Spacing.md) {
            Circle()
                .fill(.blue)
                .frame(width: 30, height: 30)
                .overlay {
                    Text("你")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                }
            Text(text)
                .font(Typography.messageBody)
                .padding(.horizontal, Spacing.lg)
                .padding(.vertical, Spacing.md)
                .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: CornerRadius.md))
                .overlay {
                    RoundedRectangle(cornerRadius: CornerRadius.md)
                        .stroke(SemanticColor.separator, lineWidth: 0.5)
                }
                .textSelection(.enabled)
            Spacer(minLength: Spacing.xl)
        }
    }
}

private struct AssistantMessage: View {
    @Binding var isExecutionExpanded: Bool
    let sentMessages: [String]

    var body: some View {
        HStack(alignment: .top, spacing: Spacing.md) {
            AgentAvatar()
            VStack(alignment: .leading, spacing: Spacing.md) {
                HStack(spacing: Spacing.sm) {
                    Text("Sitation")
                        .font(.system(size: 14, weight: .semibold))
                    Text("10:24")
                        .font(Typography.metadata)
                        .foregroundStyle(.tertiary)
                }

                Text("收到。我会先梳理当前项目的依赖与版本使用情况，识别潜在风险与不兼容点，然后生成分阶段的迁移计划。")
                    .font(Typography.messageBody)
                    .lineSpacing(5)
                    .textSelection(.enabled)

                VStack(alignment: .leading, spacing: Spacing.xs) {
                    Text("计划步骤")
                        .font(.system(size: 13, weight: .semibold))
                    Label("分析配置与依赖图", systemImage: "circle.fill")
                    Label("识别风险与不兼容项", systemImage: "circle.fill")
                    Label("生成迁移计划文档", systemImage: "circle.fill")
                }
                .font(.system(size: 13))
                .symbolRenderingMode(.hierarchical)

                ExecutionStepView(isExpanded: $isExecutionExpanded)

                ForEach(sentMessages, id: \.self) { message in
                    Text("已收到后续指令：“\(message)”——当前版本仅保留在界面预览中。")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct AgentAvatar: View {
    var body: some View {
        Circle()
            .fill(.blue)
            .frame(width: 30, height: 30)
            .overlay {
                Text("S")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
            }
    }
}

private struct ExecutionStepView: View {
    @Binding var isExpanded: Bool

    var body: some View {
        VStack(spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.16)) {
                    isExpanded.toggle()
                }
            } label: {
                HStack(spacing: Spacing.sm) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                    Text("分析 Package.swift")
                        .font(.system(size: 13, weight: .semibold))
                    Text("预览")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.blue)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.blue.opacity(0.08), in: Capsule())
                    Spacer()
                    Text("占位数据")
                        .font(Typography.metadata)
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
                .padding(.horizontal, Spacing.md)
                .frame(height: 40)
            }
            .buttonStyle(.plain)

            if isExpanded {
                Divider()
                VStack(alignment: .leading, spacing: Spacing.md) {
                    StepRow(number: 1, title: "读取 Package.swift", detail: "读取 1 个文件", isComplete: true)
                    StepRow(number: 2, title: "提取依赖与版本信息", detail: "等待 Agent Core 接入", isComplete: false)
                    StepRow(number: 3, title: "解析目标与产品配置", detail: "等待 Agent Core 接入", isComplete: false)

                    VStack(alignment: .leading, spacing: 3) {
                        Text("$ sed -n '1,80p' Package.swift")
                        Text("// 执行日志将在 runtime 接入后显示")
                            .foregroundStyle(.secondary)
                        Text("// 当前为界面占位内容")
                            .foregroundStyle(.secondary)
                    }
                    .font(Typography.terminalOutput)
                    .padding(Spacing.md)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: CornerRadius.sm))
                }
                .padding(Spacing.md)
            }
        }
        .background(Color.primary.opacity(0.018), in: RoundedRectangle(cornerRadius: CornerRadius.md))
        .overlay {
            RoundedRectangle(cornerRadius: CornerRadius.md)
                .stroke(SemanticColor.separator, lineWidth: 0.7)
        }
    }
}

private struct StepRow: View {
    let number: Int
    let title: String
    let detail: String
    let isComplete: Bool

    var body: some View {
        HStack(alignment: .top, spacing: Spacing.sm) {
            Image(systemName: isComplete ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(isComplete ? Color.green : Color.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(number)  \(title)")
                    .font(.system(size: 12, weight: .medium))
                Text(detail)
                    .font(Typography.metadata)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
    }
}

private struct ComposerView: View {
    let placeholder: String
    @Binding var text: String
    var showsAgentControls = true
    let onSend: () -> Void

    var body: some View {
        VStack(spacing: Spacing.md) {
            TextField(placeholder, text: $text, axis: .vertical)
                .textFieldStyle(.plain)
                .font(Typography.messageBody)
                .lineLimit(2 ... 5)
                .onSubmit(onSend)

            HStack(spacing: Spacing.sm) {
                Button {} label: {
                    Label("添加附件", systemImage: "paperclip")
                        .labelStyle(.iconOnly)
                }
                .buttonStyle(.borderless)
                .help("附件即将支持")

                if showsAgentControls {
                    Menu("Agent · 本地执行") {
                        Button("本地 Agent（开发占位）") {}
                    }
                    .menuStyle(.borderlessButton)

                    Menu("需要确认") {
                        Button("每次确认（开发占位）") {}
                    }
                    .menuStyle(.borderlessButton)
                } else {
                    Menu("默认模型") {
                        Button("模型配置即将支持") {}
                            .disabled(true)
                    }
                    .menuStyle(.borderlessButton)
                }

                Spacer()

                Button(action: onSend) {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 30, height: 30)
                        .background(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? Color.secondary : Color.blue)
                        .clipShape(RoundedRectangle(cornerRadius: CornerRadius.sm))
                }
                .buttonStyle(.plain)
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .keyboardShortcut(.return, modifiers: .command)
            }
        }
        .padding(Spacing.lg)
        .background(.background, in: RoundedRectangle(cornerRadius: CornerRadius.md))
        .overlay {
            RoundedRectangle(cornerRadius: CornerRadius.md)
                .stroke(SemanticColor.separator, lineWidth: 0.8)
        }
    }
}

private struct ProjectInspectorView: View {
    let project: ProjectPreview

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text("项目详情")
                        .font(.system(size: 15, weight: .semibold))
                    Spacer()
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .padding(Spacing.lg)

                Divider()
                InspectorCurrentTask(project: project)
                Divider()
                PlaceholderSection(
                    title: "文件变更",
                    status: "即将支持",
                    icon: "doc.badge.plus",
                    message: "文件变更展示与管理功能将在持久化层落地后接入。"
                )
                Divider()
                PlaceholderSection(
                    title: "运行环境",
                    status: "尚未接入",
                    icon: "shippingbox",
                    message: "真实 runtime 接入后，这里会显示能力与健康状态。"
                )
                Divider()
                PlaceholderSection(
                    title: "同步",
                    status: "尚未启用",
                    icon: "icloud",
                    message: "CloudKit 同步与跨设备恢复将在后续阶段提供。"
                )
            }
        }
        .background(Color.primary.opacity(0.012))
    }
}

private struct InspectorCurrentTask: View {
    let project: ProjectPreview

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            Text("当前任务")
                .font(.system(size: 14, weight: .semibold))

            InspectorValue(label: "项目", value: project.title)
            InspectorValue(label: "状态", value: "界面预览")
            InspectorValue(label: "存储", value: "仅本机")
        }
        .padding(Spacing.lg)
    }
}

private struct InspectorValue: View {
    let label: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(Typography.metadata)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 12, weight: .medium))
        }
    }
}

private struct PlaceholderSection: View {
    let title: String
    let status: String
    let icon: String
    let message: String

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.lg) {
            HStack(spacing: Spacing.sm) {
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                Text(status)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.secondary.opacity(0.08), in: Capsule())
                Spacer()
            }

            HStack(alignment: .top, spacing: Spacing.md) {
                Image(systemName: icon)
                    .font(.system(size: 22, weight: .light))
                    .foregroundStyle(.tertiary)
                    .frame(width: 30)
                Text(message)
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(Spacing.lg)
    }
}
