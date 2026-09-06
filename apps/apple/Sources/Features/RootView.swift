import AgentCore
import DesignSystem
import Presentation
import SwiftUI

struct RootView: View {
    @Environment(AppEnvironment.self) private var environment
    @State private var section: WorkspaceKind = .project
    @State private var selectedEntryID: String?
    @State private var searchText = ""
    @State private var showsArchived = false
    @State private var showsCreateSheet = false
    @State private var showsSettings = false
    @State private var showsReplayLab = false
    @State private var showsInspector = true
    @State private var showsCompactInspector = false
    @State private var entryToRename: WorkspaceEntry?
    @State private var newTitle = ""

    private var visibleEntries: [WorkspaceEntry] {
        environment.entries.filter {
            $0.kind == section && $0.isArchived == showsArchived && environment.matchesSearch(searchText, entry: $0)
        }.sorted(by: WorkspaceEntry.sidebarOrder)
    }
    private var selectedEntry: WorkspaceEntry? {
        environment.entries.first { $0.id == selectedEntryID }
    }

    var body: some View {
        NavigationSplitView {
            sidebar.navigationSplitViewColumnWidth(min: 220, ideal: 250, max: 290)
        } detail: {
            GeometryReader { geometry in
                HStack(spacing: 0) {
                    Group {
                        if let entry = selectedEntry {
                            ConversationView(entry: entry, onShowSettings: { showsSettings = true }).id(entry.id)
                        } else {
                            ContentUnavailableView {
                                Label(showsArchived ? "已归档的\(section.title)" : "让想法开始生长", systemImage: section.systemImage)
                            } description: {
                                Text(showsArchived ? "归档的会话会保留消息与文件，可以随时恢复。" : "新建\(section.title)，从一个问题或一个目标开始。")
                            } actions: {
                                if !showsArchived {
                                    Button("新建\(section.title)") { showsCreateSheet = true }.buttonStyle(.borderedProminent)
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    if let entry = selectedEntry, entry.kind == .project, showsInspector, geometry.size.width >= 860 {
                        Divider()
                        ProjectInspectorView(entry: entry).id(entry.id).frame(width: 292)
                    }
                }
                .toolbar {
                    ToolbarItemGroup(placement: .primaryAction) {
                        Button { showsReplayLab = true } label: { Label("重放实验", systemImage: "arrow.clockwise") }
                        if selectedEntry?.kind == .project {
                            Button {
                                if geometry.size.width >= 860 { showsInspector.toggle() }
                                else { showsCompactInspector = true }
                            } label: { Label("项目详情", systemImage: "sidebar.trailing") }
                            .help("显示或隐藏项目详情")
                        }
                        Button { showsSettings = true } label: { Label("模型设置", systemImage: "slider.horizontal.3") }
                        .help("模型设置")
                    }
                }
            }
        }
        .navigationSplitViewStyle(.balanced)
        .task { await environment.boot(); selectFirstVisibleIfNeeded() }
        .onChange(of: section) { _, _ in searchText = ""; selectedEntryID = visibleEntries.first?.id }
        .onChange(of: showsArchived) { _, _ in selectedEntryID = visibleEntries.first?.id }
        .onChange(of: environment.entries) { _, _ in selectFirstVisibleIfNeeded() }
        .onReceive(NotificationCenter.default.publisher(for: .sitationNewProject)) { _ in
            section = .project; showsCreateSheet = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .sitationNewChat)) { _ in
            section = .chat; showsCreateSheet = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .sitationSettings)) { _ in showsSettings = true }
        .sheet(isPresented: $showsCreateSheet) {
            NewWorkspaceSheet(initialKind: section) { kind, title in
                Task {
                    if let id = await environment.create(kind, title: title) {
                        showsArchived = false
                        searchText = ""
                        section = kind
                        selectedEntryID = id
                    }
                }
            }
        }
        .sheet(isPresented: $showsSettings) { ProviderSettingsView() }
        .sheet(isPresented: $showsReplayLab) {
            VStack(spacing: 0) {
                HStack { Spacer(); Button("完成") { showsReplayLab = false } }.padding()
                ReplayLabView()
            }.frame(minWidth: 300, minHeight: 520)
        }
        .sheet(isPresented: $showsCompactInspector) {
            NavigationStack {
                if let entry = selectedEntry {
                    ProjectInspectorView(entry: entry)
                        .navigationTitle("项目详情")
                        .toolbar { Button("完成") { showsCompactInspector = false } }
                }
            }
            .frame(minWidth: 300, minHeight: 460)
        }
        .alert("重命名", isPresented: Binding(get: { entryToRename != nil }, set: { if !$0 { entryToRename = nil } })) {
            TextField("名称", text: $newTitle)
            Button("取消", role: .cancel) { entryToRename = nil }
            Button("保存") {
                if let entryToRename { environment.rename(entryID: entryToRename.id, title: newTitle) }
                entryToRename = nil
            }.disabled(newTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .alert("Sitation", isPresented: Binding(
            get: { environment.alertMessage != nil }, set: { if !$0 { environment.dismissAlert() } }
        )) { Button("好") { environment.dismissAlert() } }
        message: { Text(environment.alertMessage ?? "") }
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: Spacing.lg) {
                HStack(spacing: 10) {
                    Image(systemName: "point.3.connected.trianglepath.dotted")
                        .font(.system(size: 22, weight: .medium)).foregroundStyle(Color.accentColor)
                    Text("Sitation").font(.system(size: 22, weight: .semibold, design: .rounded))
                    Spacer()
                }.padding(.bottom, Spacing.sm)
                Picker("内容类型", selection: $section) {
                    ForEach(WorkspaceKind.allCases) { kind in Text(kind.title).tag(kind) }
                }.pickerStyle(.segmented).labelsHidden()
                Button { showsCreateSheet = true } label: {
                    HStack { Image(systemName: "plus"); Text("新建\(section.title)"); Spacer(); Image(systemName: "square.and.pencil") }
                        .padding(.vertical, 5).frame(maxWidth: .infinity)
                }.buttonStyle(.borderedProminent).controlSize(.large)
                HStack(spacing: Spacing.sm) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("搜索名称和消息", text: $searchText).textFieldStyle(.plain)
                    if !searchText.isEmpty {
                        Button { searchText = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).accessibilityLabel("清除搜索")
                    }
                }.padding(10).background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
                HStack {
                    Text(showsArchived ? "已归档" : "工作记录").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    Spacer()
                    Text("\(visibleEntries.count)").font(.caption.monospacedDigit()).foregroundStyle(.tertiary)
                }
            }.padding(Spacing.lg).padding(.top, Spacing.sm)
            List(selection: $selectedEntryID) {
                if !visibleEntries.filter(\.isPinned).isEmpty {
                    Section("置顶") { entryRows(visibleEntries.filter(\.isPinned)) }
                }
                Section(showsArchived ? "归档记录" : "最近") { entryRows(visibleEntries.filter { !$0.isPinned }) }
            }
            .listStyle(.sidebar)
            .overlay {
                if visibleEntries.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: searchText.isEmpty ? "tray" : "magnifyingglass").font(.title2)
                        Text(searchText.isEmpty ? "这里还没有记录" : "没有匹配的会话")
                        if !searchText.isEmpty { Button("清除搜索") { searchText = "" } }
                    }.font(.callout).foregroundStyle(.secondary)
                }
            }
            Divider()
            VStack(spacing: Spacing.md) {
                Button { showsArchived.toggle() } label: {
                    HStack {
                        Label(showsArchived ? "返回最近会话" : "已归档", systemImage: showsArchived ? "arrow.uturn.backward" : "archivebox")
                        Spacer()
                    }
                }.buttonStyle(.plain)
                Button { showsSettings = true } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "slider.horizontal.3").frame(width: 30, height: 30)
                            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
                        VStack(alignment: .leading, spacing: 3) {
                            Text("模型与连接").font(.callout.weight(.medium))
                            Text(environment.providerSettings.modelID).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                }.buttonStyle(.plain)
                Label(environment.persistenceLabel, systemImage: "internaldrive")
                    .font(.caption2).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            }.font(.callout).padding(Spacing.lg)
        }.navigationTitle("")
    }

    private func entryRows(_ entries: [WorkspaceEntry]) -> some View {
        ForEach(entries) { entry in
            HStack(alignment: .top, spacing: 9) {
                Image(systemName: entry.kind.systemImage).foregroundStyle(.secondary).padding(.top, 2)
                VStack(alignment: .leading, spacing: 5) {
                    Text(entry.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                    Text(entry.draft?.isEmpty == false ? "草稿 · " + (entry.draft ?? "") : environment.messagePreview(for: entry.id))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                if environment.runningSessionIDs.contains(entry.id) { ProgressView().controlSize(.small) }
            }.padding(.vertical, 6).tag(entry.id)
            .contextMenu {
                Button("重命名", systemImage: "pencil") { newTitle = entry.title; entryToRename = entry }
                Button(entry.isPinned ? "取消置顶" : "置顶", systemImage: entry.isPinned ? "pin.slash" : "pin") {
                    environment.togglePin(entryID: entry.id)
                }
                Divider()
                Button(entry.isArchived ? "恢复会话" : "归档会话", systemImage: entry.isArchived ? "arrow.uturn.backward" : "archivebox") {
                    environment.setArchived(!entry.isArchived, entryID: entry.id)
                }.disabled(environment.runningSessionIDs.contains(entry.id))
            }
        }
    }

    private func selectFirstVisibleIfNeeded() {
        // Search must not discard an open conversation or its input focus.
        if let selectedEntry, selectedEntry.kind == section, selectedEntry.isArchived == showsArchived { return }
        selectedEntryID = visibleEntries.first?.id
    }
}

struct NewWorkspaceSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var kind: WorkspaceKind
    @State private var title = ""
    let onCreate: (WorkspaceKind, String) -> Void
    init(initialKind: WorkspaceKind, onCreate: @escaping (WorkspaceKind, String) -> Void) {
        _kind = State(initialValue: initialKind); self.onCreate = onCreate
    }
    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.lg) {
            Text("新的开始").font(.title2.bold())
            Picker("类型", selection: $kind) {
                ForEach(WorkspaceKind.allCases) { Text($0.title).tag($0) }
            }.pickerStyle(.segmented)
            TextField(kind == .project ? "项目名称（可稍后修改）" : "聊天名称（可稍后修改）", text: $title)
                .textFieldStyle(.roundedBorder).onSubmit(create)
            Text(kind == .project ? "围绕一个目标工作，消息和产物保存在独立项目中。" : "提问、讨论或整理思路，保留完整对话。")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("创建", action: create).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        }.padding(Spacing.xl).frame(idealWidth: 420).frame(minWidth: 300)
    }
    private func create() { onCreate(kind, title); dismiss() }
}

extension Notification.Name {
    static let sitationNewProject = Notification.Name("dev.sitation.new-project")
    static let sitationNewChat = Notification.Name("dev.sitation.new-chat")
    static let sitationSettings = Notification.Name("dev.sitation.settings")
}
