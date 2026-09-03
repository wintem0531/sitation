import AgentCore
import DesignSystem
import SwiftUI

struct RootView: View {
    @Environment(AppEnvironment.self) private var environment
    @State private var section: WorkspaceKind = .project
    @State private var selectedEntryID: String?
    @State private var searchText = ""
    @State private var showsCreateSheet = false
    @State private var showsSettings = false
    @State private var showsInspector = true

    private var visibleEntries: [WorkspaceEntry] {
        environment.entries.filter { entry in
            entry.kind == section && (searchText.isEmpty || entry.title.localizedCaseInsensitiveContains(searchText))
        }
    }

    private var selectedEntry: WorkspaceEntry? {
        environment.entries.first { $0.id == selectedEntryID }
    }

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 220, ideal: 244, max: 290)
        } detail: {
            HStack(spacing: 0) {
                Group {
                    if let entry = selectedEntry {
                        ConversationView(entry: entry, onShowSettings: { showsSettings = true })
                            .id(entry.id)
                    } else {
                        EmptySelectionView(kind: section, onCreate: { showsCreateSheet = true })
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if let entry = selectedEntry, entry.kind == .project, showsInspector {
                    Divider()
                    ProjectInspectorView(entry: entry)
                        .frame(minWidth: 255, idealWidth: 285, maxWidth: 330)
                }
            }
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    if selectedEntry?.kind == .project {
                        Button { showsInspector.toggle() } label: {
                            Label(showsInspector ? "隐藏详情" : "显示详情", systemImage: "sidebar.trailing")
                        }
                        .help(showsInspector ? "隐藏项目详情" : "显示项目详情")
                    }
                    Button { showsSettings = true } label: {
                        Label("模型设置", systemImage: "slider.horizontal.3")
                    }
                }
            }
        }
        .navigationSplitViewStyle(.balanced)
        .task {
            await environment.boot()
            selectFirstVisibleIfNeeded()
        }
        .onChange(of: section) { _, _ in
            searchText = ""
            selectedEntryID = visibleEntries.first?.id
        }
        .onChange(of: environment.entries) { _, _ in
            selectFirstVisibleIfNeeded()
        }
        .onReceive(NotificationCenter.default.publisher(for: .sitationNewProject)) { _ in
            section = .project
            showsCreateSheet = true
        }
        .sheet(isPresented: $showsCreateSheet) {
            NewWorkspaceSheet(initialKind: section) { kind, title in
                Task {
                    if let id = await environment.create(kind, title: title) {
                        section = kind
                        selectedEntryID = id
                    }
                }
            }
        }
        .sheet(isPresented: $showsSettings) {
            ProviderSettingsView()
        }
        .alert(
            "Sitation",
            isPresented: Binding(
                get: { environment.alertMessage != nil },
                set: { if !$0 { environment.dismissAlert() } }
            )
        ) {
            Button("好") { environment.dismissAlert() }
        } message: {
            Text(environment.alertMessage ?? "")
        }
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: Spacing.md) {
                HStack(spacing: Spacing.sm) {
                    Image(systemName: "point.3.connected.trianglepath.dotted")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(.blue)
                    Text("Sitation").font(.system(size: 20, weight: .semibold))
                    Spacer()
                }

                Picker("内容类型", selection: $section) {
                    ForEach(WorkspaceKind.allCases) { kind in Text(kind.title).tag(kind) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                Button { showsCreateSheet = true } label: {
                    Label("新建\(section.title)", systemImage: "plus")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)

                HStack(spacing: Spacing.sm) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("搜索\(section.title)", text: $searchText)
                        .textFieldStyle(.plain)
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

            List(visibleEntries, selection: $selectedEntryID) { entry in
                SidebarEntryRow(entry: entry, isRunning: environment.runningSessionIDs.contains(entry.id))
                    .tag(entry.id)
            }
            #if os(macOS)
            .listStyle(.sidebar)
            #endif
            .overlay {
                if visibleEntries.isEmpty {
                    ContentUnavailableView(
                        "还没有\(section.title)",
                        systemImage: section.systemImage,
                        description: Text("点击上方按钮创建第一个\(section.title)。")
                    )
                }
            }

            Divider()
            VStack(spacing: Spacing.sm) {
                SidebarStatusRow(
                    icon: "internaldrive",
                    label: "历史",
                    value: environment.persistenceLabel,
                    color: environment.persistenceLabel == "本地持久化" ? .green : .orange
                )
                SidebarStatusRow(icon: "cpu", label: "模型", value: environment.providerSettings.modelID, color: .blue)
            }
            .padding(Spacing.md)
        }
        .navigationTitle("")
    }

    private func selectFirstVisibleIfNeeded() {
        if let selectedEntryID, visibleEntries.contains(where: { $0.id == selectedEntryID }) { return }
        selectedEntryID = visibleEntries.first?.id
    }
}

private struct SidebarEntryRow: View {
    let entry: WorkspaceEntry
    let isRunning: Bool

    var body: some View {
        HStack(alignment: .top, spacing: Spacing.sm) {
            Image(systemName: entry.kind.systemImage)
                .foregroundStyle(isRunning ? .blue : .secondary)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                Text(entry.updatedAt, style: .relative)
                    .font(Typography.metadata)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: Spacing.xs)
            if isRunning { ProgressView().controlSize(.small) }
        }
        .padding(.vertical, 3)
    }
}

private struct SidebarStatusRow: View {
    let icon: String
    let label: String
    let value: String
    let color: Color

    var body: some View {
        HStack(spacing: Spacing.sm) {
            Image(systemName: icon).frame(width: 18)
            Text(label)
            Spacer()
            Circle().fill(color).frame(width: 6, height: 6)
            Text(value).lineLimit(1)
        }
        .font(Typography.metadata)
        .foregroundStyle(.secondary)
    }
}

private struct EmptySelectionView: View {
    let kind: WorkspaceKind
    let onCreate: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label("选择或新建\(kind.title)", systemImage: kind.systemImage)
        } description: {
            Text(kind == .project ? "项目拥有独立工作区，并可使用文件工具。" : "聊天只连接模型，不会访问项目文件。")
        } actions: {
            Button("新建\(kind.title)", action: onCreate).buttonStyle(.borderedProminent)
        }
    }
}

private struct ConversationView: View {
    @Environment(AppEnvironment.self) private var environment
    let entry: WorkspaceEntry
    let onShowSettings: () -> Void
    @State private var draft = ""

    private var projection: ConversationProjection? { environment.projection(for: entry.id) }
    private var isRunning: Bool { environment.runningSessionIDs.contains(entry.id) }

    var body: some View {
        VStack(spacing: 0) {
            conversationHeader
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: Spacing.xl) {
                        if let projection, !projection.items.isEmpty {
                            ForEach(projection.items) { item in
                                ConversationItemView(item: item)
                            }
                        } else {
                            WelcomeCard(kind: entry.kind)
                        }
                        if let streaming = environment.streamingTextBySession[entry.id], !streaming.isEmpty {
                            AssistantBubble(text: streaming, isStreaming: true)
                        } else if isRunning {
                            ThinkingRow()
                        }
                        Color.clear.frame(height: 1).id("bottom")
                    }
                    .frame(maxWidth: 780, alignment: .leading)
                    .padding(.horizontal, Spacing.xl)
                    .padding(.vertical, Spacing.xl)
                    .frame(maxWidth: .infinity)
                }
                .onChange(of: projection?.lastEventID?.rawValue) { _, _ in
                    withAnimation { proxy.scrollTo("bottom", anchor: .bottom) }
                }
                .onChange(of: environment.streamingTextBySession[entry.id]) { _, _ in
                    proxy.scrollTo("bottom", anchor: .bottom)
                }
            }
            ComposerView(
                text: $draft,
                isRunning: isRunning,
                projectMode: entry.kind == .project,
                onSend: send,
                onStop: { environment.stop(entryID: entry.id) }
            )
            .frame(maxWidth: 840)
            .padding(.horizontal, Spacing.xl)
            .padding(.bottom, Spacing.lg)
        }
        .background(Color.primary.opacity(0.012))
    }

    private var conversationHeader: some View {
        HStack(spacing: Spacing.md) {
            Image(systemName: entry.kind.systemImage).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.title).font(.system(size: 15, weight: .semibold))
                Text(entry.kind == .project ? "项目 · 文件工具已启用" : "纯聊天 · 无工具")
                    .font(Typography.metadata)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button(action: onShowSettings) {
                HStack(spacing: 5) {
                    Circle().fill(.blue).frame(width: 6, height: 6)
                    Text(environment.providerSummary).lineLimit(1)
                }
            }
            .buttonStyle(.plain)
            .font(Typography.metadata)
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, Spacing.lg)
        .frame(height: 58)
    }

    private func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        draft = ""
        environment.submit(message: text, to: entry.id)
    }
}

private struct WelcomeCard: View {
    let kind: WorkspaceKind
    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            Label(kind == .project ? "开始一个 Agent 项目" : "开始对话", systemImage: kind.systemImage)
                .font(.headline)
            Text(kind == .project
                 ? "描述目标，Agent 可以在该项目的独立工作区中读取、创建和精确编辑文件。Shell/Linux VM 尚未接入。"
                 : "直接输入问题。纯聊天不会声明或运行任何本地工具。")
                .font(Typography.messageBody)
                .foregroundStyle(.secondary)
                .lineSpacing(4)
        }
        .padding(Spacing.lg)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: CornerRadius.md))
        .overlay { RoundedRectangle(cornerRadius: CornerRadius.md).stroke(SemanticColor.separator, lineWidth: 0.5) }
    }
}

private struct ConversationItemView: View {
    let item: ConversationItem

    @ViewBuilder
    var body: some View {
        switch item {
        case let .userMessage(message):
            HStack {
                Spacer(minLength: 80)
                Text(message.text.value)
                    .font(Typography.messageBody)
                    .textSelection(.enabled)
                    .padding(.horizontal, Spacing.lg)
                    .padding(.vertical, Spacing.md)
                    .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: CornerRadius.lg))
            }
        case let .assistantMessage(message):
            AssistantBubble(text: message.text.value, isStreaming: false)
        case let .step(step):
            StepCard(step: step)
        case let .notice(notice):
            NoticeCard(notice: notice)
        }
    }
}

private struct AssistantBubble: View {
    let text: String
    let isStreaming: Bool

    var body: some View {
        HStack(alignment: .top, spacing: Spacing.md) {
            ZStack {
                RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.gradient)
                Image(systemName: "sparkles").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
            }
            .frame(width: 30, height: 30)
            VStack(alignment: .leading, spacing: Spacing.sm) {
                HStack {
                    Text("Sitation").font(.system(size: 13, weight: .semibold))
                    if isStreaming { ProgressView().controlSize(.mini) }
                }
                Text(text)
                    .font(Typography.messageBody)
                    .lineSpacing(5)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 30)
        }
    }
}

private struct ThinkingRow: View {
    var body: some View {
        HStack(spacing: Spacing.md) {
            ProgressView().controlSize(.small)
            Text("正在请求模型…").font(.system(size: 13)).foregroundStyle(.secondary)
        }
    }
}

private struct StepCard: View {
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

private struct NoticeCard: View {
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

private struct ComposerView: View {
    @Binding var text: String
    let isRunning: Bool
    let projectMode: Bool
    let onSend: () -> Void
    let onStop: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            TextField(
                projectMode ? "描述目标或让 Agent 修改项目文件…" : "输入消息…",
                text: $text,
                axis: .vertical
            )
            .textFieldStyle(.plain)
            .lineLimit(1...7)
            .font(Typography.messageBody)
            .onSubmit { if !isRunning { onSend() } }

            HStack {
                if projectMode {
                    Label("read · write · edit", systemImage: "folder.badge.gearshape")
                        .font(Typography.metadata)
                        .foregroundStyle(.secondary)
                } else {
                    Text("不会访问本地文件").font(Typography.metadata).foregroundStyle(.secondary)
                }
                Spacer()
                if isRunning {
                    Button(action: onStop) { Label("停止", systemImage: "stop.fill") }
                        .buttonStyle(.bordered)
                } else {
                    Button(action: onSend) { Label("发送", systemImage: "arrow.up") }
                        .buttonStyle(.borderedProminent)
                        .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .padding(Spacing.md)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: CornerRadius.lg))
        .overlay { RoundedRectangle(cornerRadius: CornerRadius.lg).stroke(SemanticColor.separator, lineWidth: 0.7) }
    }
}

private struct ProjectInspectorView: View {
    @Environment(AppEnvironment.self) private var environment
    let entry: WorkspaceEntry

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.xl) {
                inspectorSection("项目") {
                    Label(entry.title, systemImage: "folder")
                    if let root = environment.workspaceRoot(for: entry.id) {
                        Text(root.absolutePath).font(Typography.terminalOutput).textSelection(.enabled)
                    }
                }
                inspectorSection("文件") {
                    let files = environment.files(for: entry.id)
                    if files.isEmpty {
                        Text("尚无文件。Agent 写入后会显示在这里。").foregroundStyle(.secondary)
                    } else {
                        ForEach(files) { file in
                            HStack {
                                Image(systemName: "doc.text").foregroundStyle(.secondary)
                                Text(file.relativePath).lineLimit(1)
                                Spacer()
                                Text(ByteCountFormatter.string(fromByteCount: Int64(file.byteCount), countStyle: .file))
                                    .font(Typography.metadata).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                inspectorSection("运行环境") {
                    runtimeSummary
                    Text("真实 Linux VM 尚未接入；当前项目只开放应用沙箱文件工具。")
                        .font(Typography.metadata)
                        .foregroundStyle(.secondary)
                }
                inspectorSection("同步") {
                    Label("仅本机", systemImage: "externaldrive")
                    Text("CloudKit 尚未启用。事件和对象已持久化到本机。")
                        .font(Typography.metadata).foregroundStyle(.secondary)
                }
            }
            .padding(Spacing.lg)
        }
        .background(Color.secondary.opacity(0.025))
    }

    @ViewBuilder
    private var runtimeSummary: some View {
        switch environment.bootState {
        case .notBooted: Label("尚未启动", systemImage: "circle")
        case .booting: Label("正在初始化", systemImage: "clock")
        case .ready: Label("Agent Core 就绪", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        case let .failed(reason): Label(reason, systemImage: "xmark.octagon").foregroundStyle(.red)
        }
    }

    private func inspectorSection<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            Text(title.uppercased()).font(Typography.metadata).foregroundStyle(.secondary)
            content().font(.system(size: 12))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct NewWorkspaceSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var kind: WorkspaceKind
    @State private var title = ""
    let onCreate: (WorkspaceKind, String) -> Void

    init(initialKind: WorkspaceKind, onCreate: @escaping (WorkspaceKind, String) -> Void) {
        _kind = State(initialValue: initialKind)
        self.onCreate = onCreate
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.lg) {
            Text("新建").font(.title2.bold())
            Picker("类型", selection: $kind) {
                ForEach(WorkspaceKind.allCases) { item in Label(item.title, systemImage: item.systemImage).tag(item) }
            }
            .pickerStyle(.segmented)
            TextField(kind == .project ? "项目名称" : "聊天名称", text: $title)
                .textFieldStyle(.roundedBorder)
                .onSubmit(create)
            Text(kind == .project ? "项目拥有独立工作区和文件工具。" : "聊天只使用模型，不会读取或修改文件。")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("创建", action: create).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        }
        .padding(Spacing.xl)
        .frame(width: 420)
    }

    private func create() {
        onCreate(kind, title)
        dismiss()
    }
}

private struct ProviderSettingsView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss
    @State private var kind: ProviderSettings.Kind = .openAICompatible
    @State private var modelID = ""
    @State private var baseURL = ""
    @State private var maxOutputTokens = "4096"
    @State private var contextWindowTokens = "200000"
    @State private var apiKey = ""

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.lg) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("模型设置").font(.title2.bold())
                    Text("端点与模型保存在本机；API key 只进入 Keychain。")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
            }
            Form {
                Picker("Provider", selection: $kind) {
                    ForEach(ProviderSettings.Kind.allCases) { item in Text(item.displayName).tag(item) }
                }
                TextField("模型", text: $modelID)
                    .disabled(kind == .offlineFake)
                TextField("Base URL", text: $baseURL)
                    .disabled(kind == .offlineFake)
                TextField("最大输出 tokens", text: $maxOutputTokens)
                    .disabled(kind == .offlineFake)
                TextField("上下文 tokens", text: $contextWindowTokens)
                    .disabled(kind == .offlineFake)
                if kind.secretSlot != nil {
                    SecureField(environment.hasProviderSecret ? "API key（已保存，留空保持不变）" : "API key（兼容端点可留空）", text: $apiKey)
                    if environment.hasProviderSecret {
                        Button("移除已保存的 API key", role: .destructive) { environment.removeProviderSecret() }
                    }
                }
            }
            if baseURL.lowercased().hasPrefix("http://") {
                Label("当前端点使用明文 HTTP，仅适合可信内网或开发环境。", systemImage: "exclamationmark.shield")
                    .font(.callout).foregroundStyle(.orange)
            }
            HStack {
                Button("使用建议的 Qwen 配置") { apply(AppEnvironment.suggestedQwenSettings) }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") {
                    let settings = ProviderSettings(
                        kind: kind,
                        modelID: modelID.trimmingCharacters(in: .whitespacesAndNewlines),
                        baseURLText: baseURL.trimmingCharacters(in: .whitespacesAndNewlines),
                        maxOutputTokens: Int(maxOutputTokens) ?? 4096,
                        contextWindowTokens: Int(contextWindowTokens) ?? 200_000
                    )
                    environment.updateProvider(settings: settings, apiKey: apiKey)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(kind != .offlineFake && (modelID.isEmpty || baseURL.isEmpty))
            }
        }
        .padding(Spacing.xl)
        .frame(minWidth: 560, minHeight: 500)
        .onAppear { apply(environment.providerSettings) }
        .onChange(of: kind) { oldValue, newValue in
            guard oldValue != newValue else { return }
            modelID = newValue.defaultModelID
            baseURL = newValue.defaultBaseURLText
        }
    }

    private func apply(_ settings: ProviderSettings) {
        kind = settings.kind
        modelID = settings.modelID
        baseURL = settings.baseURLText
        maxOutputTokens = String(settings.maxOutputTokens)
        contextWindowTokens = String(settings.contextWindowTokens)
    }
}

extension Notification.Name {
    static let sitationNewProject = Notification.Name("dev.sitation.new-project")
}
