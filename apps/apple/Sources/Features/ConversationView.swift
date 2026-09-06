import AgentCore
import DesignSystem
import Presentation
import SwiftUI

struct ConversationView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let entry: WorkspaceEntry
    let onShowSettings: () -> Void
    @State private var followsLatest = true
    @State private var showsInstructions = false
    @FocusState private var composerFocused: Bool
    private var projection: ConversationProjection? { environment.projection(for: entry.id) }
    private var isRunning: Bool { environment.runningSessionIDs.contains(entry.id) }
    private var draft: Binding<String> {
        Binding(get: { environment.entries.first(where: { $0.id == entry.id })?.draft ?? "" },
                set: { environment.saveDraft($0, entryID: entry.id) })
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: entry.kind.systemImage).foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 3) {
                    Text(entry.title).font(.headline).lineLimit(1)
                    Text(entry.isArchived ? "已归档 · 历史可随时查看" : (isRunning ? "正在处理你的请求" : entry.kind == .project ? "项目工作区" : "聊天"))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Button { showsInstructions = true } label: { Label("会话指令", systemImage: "text.badge.checkmark") }
                    .labelStyle(.iconOnly).buttonStyle(.borderless).help("会话指令")
            }.padding(.horizontal, Spacing.xl).frame(height: 66)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 26) {
                        if let projection, !projection.items.isEmpty {
                            ForEach(projection.items) { item in ConversationItemView(item: item) }
                        } else {
                            welcome
                        }
                        if let streaming = environment.streamingTextBySession[entry.id], !streaming.isEmpty {
                            AssistantBubble(text: streaming, isStreaming: true)
                        } else if isRunning {
                            HStack(spacing: 10) {
                                ProgressView().controlSize(.small)
                                Text("正在处理…").font(.callout).foregroundStyle(.secondary)
                            }
                        }
                        Color.clear.frame(height: 1).id("bottom")
                    }
                    .frame(maxWidth: 760, alignment: .leading)
                    .padding(Spacing.xl).frame(maxWidth: .infinity)
                }
                .simultaneousGesture(DragGesture(minimumDistance: 12).onChanged { _ in followsLatest = false })
                .onAppear { proxy.scrollTo("bottom", anchor: .bottom) }
                .onChange(of: projection?.lastEventID?.rawValue) { _, _ in
                    if followsLatest {
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) { proxy.scrollTo("bottom", anchor: .bottom) }
                    }
                }
                .onChange(of: environment.streamingTextBySession[entry.id]) { _, _ in
                    if followsLatest { proxy.scrollTo("bottom", anchor: .bottom) }
                }
                .overlay(alignment: .bottomTrailing) {
                    if !followsLatest {
                        Button { followsLatest = true; proxy.scrollTo("bottom", anchor: .bottom) } label: {
                            Label("回到最新", systemImage: "arrow.down")
                        }.buttonStyle(.bordered).background(.regularMaterial, in: Capsule()).padding()
                    }
                }
            }
            if entry.isArchived {
                HStack {
                    Label("恢复后可以继续对话", systemImage: "archivebox").foregroundStyle(.secondary)
                    Spacer()
                    Button("恢复会话") { environment.setArchived(false, entryID: entry.id) }.buttonStyle(.borderedProminent)
                }.padding(Spacing.xl)
            } else {
                composer.frame(maxWidth: 820).padding(.horizontal, Spacing.xl).padding(.bottom, Spacing.lg)
            }
        }
        .background(Color.primary.opacity(0.012))
        .sheet(isPresented: $showsInstructions) { ConversationInstructionsSheet(entry: entry) }
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 20) {
            Image(systemName: entry.kind == .project ? "square.stack.3d.up" : "bubble.left.and.bubble.right")
                .font(.system(size: 32, weight: .light)).foregroundStyle(Color.accentColor)
                .padding(14).background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 18))
            VStack(alignment: .leading, spacing: 8) {
                Text(entry.kind == .project ? "把想法变成作品" : "今天，想聊些什么？")
                    .font(.system(size: 28, weight: .semibold, design: .rounded))
                Text(entry.kind == .project ? "描述你的目标，一起整理思路、编写内容，留下可继续使用的文件。" : "从一个问题开始，探索、解释，或一起打磨一个想法。")
                    .font(.callout).foregroundStyle(.secondary).lineSpacing(4)
            }
            ForEach(suggestions, id: \.self) { suggestion in
                Button {
                    draft.wrappedValue = suggestion
                    composerFocused = true
                } label: {
                    HStack {
                        Text(suggestion).multilineTextAlignment(.leading)
                        Spacer(minLength: 12)
                        Image(systemName: "arrow.up.left").foregroundStyle(.secondary)
                    }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10))
                }.buttonStyle(.plain).font(.callout).disabled(entry.isArchived)
            }
        }.padding(.vertical, 28).frame(maxWidth: .infinity, alignment: .leading)
    }
    private var suggestions: [String] {
        entry.kind == .project
        ? ["帮我梳理这个项目的目标，并写成一份计划文件。", "创建一份 Markdown 周报模板，方便我每周填写。", "帮我设计一份清晰的会议纪要模板并保存到文件。"]
        : ["用一个具体例子，解释一个复杂概念。", "帮我把一段文字写得更清晰、自然。", "和我一起比较两个方案的优缺点。"]
    }
    private var composer: some View {
        VStack(alignment: .leading, spacing: 10) {
            ZStack(alignment: .topLeading) {
                if draft.wrappedValue.isEmpty {
                    Text(entry.kind == .project ? "描述目标，让我们开始工作…" : "输入消息，开始对话…")
                        .foregroundStyle(.tertiary).padding(.top, 8).padding(.leading, 5).allowsHitTesting(false)
                }
                TextEditor(text: draft).scrollContentBackground(.hidden)
                    .font(Typography.messageBody).frame(minHeight: 60, maxHeight: 112)
                    .focused($composerFocused).accessibilityLabel("消息输入")
            }
            HStack(spacing: 10) {
                Button(action: onShowSettings) {
                    Label(environment.providerSettings.modelID, systemImage: "cpu").lineLimit(1)
                }.buttonStyle(.plain).font(.caption).foregroundStyle(.secondary).help("选择模型与连接")
                Spacer(minLength: 0)
                if isRunning {
                    Button { environment.stop(entryID: entry.id) } label: { Label("停止", systemImage: "stop.fill") }
                        .buttonStyle(.bordered)
                } else {
                    Button(action: send) { Image(systemName: "arrow.up").font(.system(size: 16, weight: .semibold)).frame(width: 22, height: 26) }
                        .buttonStyle(.borderedProminent).clipShape(RoundedRectangle(cornerRadius: 10))
                        .keyboardShortcut(.return, modifiers: .command).accessibilityLabel("发送消息")
                        .disabled(draft.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            HStack {
                Text(entry.kind == .project ? "文件工作区" : "纯对话")
                Spacer()
                Text("↵ 换行 · ⌘↵ 发送")
            }.font(.caption2).foregroundStyle(.tertiary)
        }.padding(14).background(.background, in: RoundedRectangle(cornerRadius: 18))
            .overlay { RoundedRectangle(cornerRadius: 18).stroke(composerFocused ? Color.accentColor.opacity(0.6) : SemanticColor.separator, lineWidth: 1) }
            .shadow(color: .black.opacity(0.035), radius: 12, y: 4)
    }
    private func send() {
        if environment.submit(message: draft.wrappedValue, to: entry.id) {
            draft.wrappedValue = ""; followsLatest = true
        }
    }
}

struct ConversationInstructionsSheet: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss
    let entry: WorkspaceEntry
    @State private var text = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("会话指令", systemImage: "text.badge.checkmark").font(.title2.bold())
            Text("设置此会话的目标、写作风格或工作约定。从下一次发送开始生效，不会改变已发生的记录。")
                .font(.callout).foregroundStyle(.secondary)
            TextEditor(text: $text).font(.body).frame(minHeight: 180).accessibilityLabel("会话指令内容")
                .padding(8).overlay { RoundedRectangle(cornerRadius: 10).stroke(SemanticColor.separator) }
            HStack {
                Text("仅应用于「\(entry.title)」").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") { environment.saveInstructions(text, entryID: entry.id); dismiss() }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        }.padding(24).frame(idealWidth: 520).frame(minWidth: 300)
            .onAppear { text = environment.entries.first(where: { $0.id == entry.id })?.instructions ?? "" }
    }
}
