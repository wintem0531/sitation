import AgentCore
import DesignSystem
import SwiftUI
import UniformTypeIdentifiers

struct ReplayLabView: View {
    @Environment(AppEnvironment.self) private var environment
    @State private var showsImporter = false
    @State private var showsExporter = false
    @State private var exportDocument: ReplayArchiveDocument?

    var body: some View {
        @Bindable var model = environment.replayLab
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("一次执行，再次验证").font(.title2.bold())
                        Text("先记录三步文件操作，再在全新工作区重新执行，比较每一步的内容。记录保存在本机，退出后仍可重放。")
                            .foregroundStyle(.secondary)
                    }
                    GroupBox {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("示例文本").font(.headline)
                            TextField("输入一段文字", text: $model.input, axis: .vertical)
                                .lineLimit(2...5).textFieldStyle(.roundedBorder)
                                .accessibilityIdentifier("replay.input")
                            Text("写入 replay.txt → 将状态改为已完成 → 读取文件")
                                .font(.caption).foregroundStyle(.secondary)
                            Button {
                                Task { await model.record() }
                            } label: {
                                Text(model.snapshot == nil ? "执行并记录" : "执行并记录新示例").frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .accessibilityIdentifier("replay.record")
                            .disabled(model.isBusy || !model.isAvailable || model.input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(4)
                    }
                    if model.isBusy {
                        ProgressView("正在保存与执行…").frame(maxWidth: .infinity)
                    }
                    if let snapshot = model.snapshot {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                Text("已保存的记录").font(.headline)
                                Spacer()
                                Text("3 个步骤 · 离线").font(.caption).foregroundStyle(.secondary)
                            }
                            Text(snapshot.archive.createdAt, format: .dateTime.year().month().day().hour().minute())
                                .font(.caption).foregroundStyle(.secondary)
                            Text("源运行 \(snapshot.archive.sourceRunID.rawValue)")
                                .font(.caption2.monospaced()).textSelection(.enabled)
                            Button {
                                Task { await model.replay() }
                            } label: {
                                Label("在新工作区重放", systemImage: "arrow.clockwise").frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(model.isBusy)
                            .accessibilityIdentifier("replay.run")
                            if let result = snapshot.result {
                                resultView(result)
                            } else {
                                Text("记录已导入，尚未执行。点击重放将在本机创建独立工作区。")
                                    .font(.callout).foregroundStyle(.secondary)
                            }
                        }
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text("第一阶段 · 文件重放").font(.subheadline.weight(.semibold))
                        Text("仅验证本地 write / edit / read。无需网络或模型；尚不包含 Linux 命令、任意 Agent 会话、云同步或跨设备接力。导出记录包含示例文本，可在另一台设备导入后重放。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(20).frame(maxWidth: 680).frame(maxWidth: .infinity)
            }
            .navigationTitle("重放实验")
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    Button("导入", systemImage: "square.and.arrow.down") { showsImporter = true }
                        .disabled(model.isBusy || !model.isAvailable)
                    Button("导出", systemImage: "square.and.arrow.up") {
                        do {
                            if let archive = model.snapshot?.archive {
                                exportDocument = ReplayArchiveDocument(data: try archive.exportData())
                                showsExporter = true
                            }
                        } catch { model.errorMessage = error.localizedDescription }
                    }.disabled(model.snapshot == nil || model.isBusy)
                }
            }
            .task { await model.load() }
            .fileImporter(isPresented: $showsImporter, allowedContentTypes: [.json]) { result in
                switch result {
                case let .success(url): Task { await model.importArchive(from: url) }
                case let .failure(error): model.errorMessage = error.localizedDescription
                }
            }
            .fileExporter(isPresented: $showsExporter, document: exportDocument, contentType: .json,
                          defaultFilename: "sitation-replay") { result in
                if case let .failure(error) = result { model.errorMessage = error.localizedDescription }
            }
            .alert("重放实验", isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
                Button("好") { model.errorMessage = nil }
            } message: { Text(model.errorMessage ?? "") }
        }
    }

    private func resultView(_ result: FileReplayResult) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(result.sourceRunID == nil ? "执行完成，已记录" : (result.matches ? "重放一致 · 3/3" : "发现差异，重放已停止"),
                  systemImage: result.matches ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .font(.headline).foregroundStyle(result.matches ? Color.green : Color.orange)
                .accessibilityIdentifier("replay.result")
            if result.sourceRunID != nil {
                Text("本次运行 \(result.runID.rawValue)")
                    .font(.caption2.monospaced()).textSelection(.enabled)
                    .accessibilityIdentifier("replay.runID")
            }
            ForEach(Array(result.steps.enumerated()), id: \.offset) { index, step in
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text("\(index + 1). \(step.toolName)").font(.callout.monospaced().weight(.medium))
                        Spacer()
                        Text(result.sourceRunID == nil ? "已记录" : (step.matches ? "一致" : "不同"))
                            .font(.caption).foregroundStyle(step.matches ? Color.secondary : Color.orange)
                    }
                    Text("SHA-256 \(step.actualDigest.hexValue)")
                        .font(.caption2.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                    if !step.matches {
                        Text("预期 \(step.expectedDigest.hexValue)").font(.caption2.monospaced()).foregroundStyle(.orange)
                    }
                }
            }
            Text(result.matches ? "实际文件内容" : "停止时的文件内容").font(.subheadline.weight(.semibold))
            Text(result.output).font(.callout.monospaced()).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10))
                .accessibilityIdentifier("replay.output")
        }.padding(16).background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: 14))
    }
}

struct ReplayArchiveDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    let data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        self.data = data
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}
