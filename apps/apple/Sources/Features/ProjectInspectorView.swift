import AgentCore
import DesignSystem
import Persistence
import Presentation
import SwiftUI

struct ProjectInspectorView: View {
    @Environment(AppEnvironment.self) private var environment
    let entry: WorkspaceEntry
    @State private var selection = 0
    @State private var selectedFile: LocalWorkspaceFilesystem.FileEntry?
    @State private var filter = ""
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("项目详情").font(.headline)
                Spacer()
                Button { Task { await environment.refreshFiles(entryID: entry.id) } } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless).accessibilityLabel("刷新项目文件")
            }.padding(.horizontal, 18).frame(height: 66)
            Divider()
            Picker("详情内容", selection: $selection) {
                Text("文件").tag(0); Text("信息").tag(1)
            }.pickerStyle(.segmented).padding(16)
            if selection == 0 { fileList } else { information }
        }.background(Color.primary.opacity(0.018))
            .sheet(item: $selectedFile) { file in FilePreviewSheet(entryID: entry.id, file: file) }
    }
    private var fileList: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField("筛选文件", text: $filter).textFieldStyle(.roundedBorder).padding(.horizontal, 16)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    let files = environment.files(for: entry.id).filter { filter.isEmpty || $0.relativePath.localizedCaseInsensitiveContains(filter) }
                    if files.isEmpty {
                        VStack(spacing: 12) {
                            Image(systemName: "doc.text.magnifyingglass").font(.system(size: 28, weight: .light))
                            Text(filter.isEmpty ? "作品会出现在这里" : "没有匹配的文件").font(.callout.weight(.medium))
                            Text(filter.isEmpty ? "让 Agent 创建文件后，点击文件即可查看内容。" : "试试其他文件名。")
                                .font(.caption).multilineTextAlignment(.center)
                        }.foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.vertical, 36).padding(.horizontal, 14)
                    }
                    ForEach(files) { file in
                        Button { selectedFile = file } label: {
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: file.relativePath.hasSuffix(".md") ? "doc.richtext" : "doc.text")
                                    .foregroundStyle(Color.accentColor).padding(.top, 2)
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(file.relativePath).font(.callout).lineLimit(2).multilineTextAlignment(.leading)
                                    Text(ByteCountFormatter.string(fromByteCount: Int64(file.byteCount), countStyle: .file))
                                        .font(.caption2).foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                            }.padding(12).contentShape(Rectangle())
                        }.buttonStyle(.plain).help("预览 \(file.relativePath)")
                    }
                }.padding(.horizontal, 6)
            }
            Text("\(environment.files(for: entry.id).count) 个文件 · 当前项目")
                .font(.caption2).foregroundStyle(.secondary).padding(16)
        }
    }
    private var information: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                infoSection("工作区") {
                    Text(entry.title).font(.callout.weight(.medium))
                    Text("每个项目拥有独立的文件空间。").font(.caption).foregroundStyle(.secondary)
                }
                infoSection("可用能力") {
                    Label("读取、创建与编辑文件", systemImage: "checkmark.circle").foregroundStyle(.green)
                    Text("Shell 和 Linux 运行环境尚未接入。").font(.caption).foregroundStyle(.secondary)
                }
                infoSection("存储与同步") {
                    Label(environment.persistenceLabel, systemImage: "internaldrive")
                    Text("仅本机保存，CloudKit 与跨设备接力尚未启用。").font(.caption).foregroundStyle(.secondary)
                }
                infoSection("记录") {
                    LabeledContent("创建日期", value: entry.createdAt.formatted(date: .abbreviated, time: .omitted))
                    LabeledContent("最近更新", value: entry.updatedAt.formatted(date: .abbreviated, time: .shortened))
                }
            }.font(.callout).padding(18)
        }
    }
    private func infoSection<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            content()
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct FilePreviewSheet: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss
    let entryID: String
    let file: LocalWorkspaceFilesystem.FileEntry
    @State private var preview: LocalWorkspaceFilesystem.TextPreview?
    @State private var errorMessage: String?
    @State private var showRaw = false
    @State private var refreshID = 0
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "doc.text").foregroundStyle(Color.accentColor)
                Text(file.relativePath).font(.headline).lineLimit(2)
                Spacer()
                Button { refreshID += 1 } label: { Image(systemName: "arrow.clockwise") }.accessibilityLabel("刷新预览")
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding(18)
            Divider()
            if let preview {
                HStack {
                    Text(ByteCountFormatter.string(fromByteCount: Int64(preview.byteCount), countStyle: .file)).foregroundStyle(.secondary)
                    if preview.isTruncated { Text("仅显示前 256 KiB").foregroundStyle(.orange) }
                    Spacer()
                    if let text = preview.text {
                        if file.relativePath.lowercased().hasSuffix(".md") { Toggle("源文本", isOn: $showRaw).toggleStyle(.switch) }
                        CopyTextButton(text: text, label: "复制内容")
                    }
                }.font(.caption).padding(16)
                if let text = preview.text {
                    ScrollView {
                        if file.relativePath.lowercased().hasSuffix(".md"), !showRaw {
                            MarkdownMessageView(text: text).padding(24)
                        } else {
                            Text(text).font(.system(size: 13, design: .monospaced)).textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading).padding(20)
                        }
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ContentUnavailableView("暂不支持此文件的预览", systemImage: "doc", description: Text("当前支持 UTF-8 文本、Markdown 和代码文件。"))
                }
            } else if let errorMessage {
                ContentUnavailableView("无法读取文件", systemImage: "exclamationmark.triangle", description: Text(errorMessage))
            } else { ProgressView("正在读取文件…").frame(maxWidth: .infinity, maxHeight: .infinity) }
        }
        .frame(minWidth: 300, idealWidth: 760, minHeight: 460, idealHeight: 620)
        .task(id: refreshID) {
            preview = nil; errorMessage = nil
            do {
                let value = try await environment.previewFile(entryID: entryID, relativePath: file.relativePath)
                try Task.checkCancellation()
                preview = value
            } catch is CancellationError { }
            catch { errorMessage = error.localizedDescription }
        }
    }
}
