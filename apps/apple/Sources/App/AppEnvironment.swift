import AgentCore
import Domain
import Foundation
import Observation
import Persistence
import Presentation
import RuntimeContracts
import RuntimeFake
import SitationFoundation

/// UI 层唯一依赖入口：会话目录、持久化、Agent loop、Provider 与 runtime 都在这里装配。
@Observable
@MainActor
final class AppEnvironment {
    let replayLab: ReplayLabModel
    enum BootState: Sendable {
        case notBooted
        case booting
        case ready(RuntimeInfo)
        case failed(reason: String)
    }

    private(set) var bootState: BootState = .notBooted
    private(set) var health: RuntimeHealth?
    private(set) var entries: [WorkspaceEntry]
    private(set) var projections: [String: ConversationProjection] = [:]
    private(set) var filesBySession: [String: [LocalWorkspaceFilesystem.FileEntry]] = [:]
    private(set) var runningSessionIDs: Set<String> = []
    private(set) var streamingTextBySession: [String: String] = [:]
    private(set) var providerSettings: ProviderSettings
    private(set) var hasProviderSecret = false
    private(set) var persistenceLabel = "本地持久化"
    var alertMessage: String?

    /// 兼容 RuntimeStatusView；运行时 boot 使用独立的诊断会话。
    let sessionID: SessionID

    private let runtime: any RuntimePort
    private let filesystem: any FilesystemPort
    private let localFilesystem: LocalWorkspaceFilesystem?
    private let artifacts: any ArtifactStore
    private let events: any EventStore
    private let core: AgentCore
    private let catalogStore: WorkspaceCatalogStore?
    private let providerStore: ProviderSettingsStore
    private let secretStore: any SecretStore
    private let deviceID: DeviceID
    private var activeTasks: [String: Task<Void, Never>] = [:]
    private var streamingRequestIDs: [String: String] = [:]
    private var eventObservationTask: Task<Void, Never>?

    static let suggestedQwenSettings = ProviderSettings(
        kind: .openAICompatible,
        modelID: "qwen3.8-27b-0517-mtp",
        baseURLText: "http://100.122.197.1:58087/v1",
        maxOutputTokens: 4096,
        contextWindowTokens: 200_000
    )

    private init(rootURL: URL) throws {
        self.replayLab = ReplayLabModel(rootURL: rootURL.appendingPathComponent("replay-lab"))
        let artifacts = try FileArtifactStore(rootURL: rootURL.appendingPathComponent("objects", isDirectory: true))
        let events = try FileEventStore(fileURL: rootURL.appendingPathComponent("events.json"))
        let filesystem = try LocalWorkspaceFilesystem(
            rootURL: rootURL.appendingPathComponent("workspace", isDirectory: true),
            artifacts: artifacts
        )
        let runtime = InMemoryRuntime()
        let capabilities = EmptyHostCapabilities()
        let providerStore = ProviderSettingsStore(defaultSettings: Self.suggestedQwenSettings)
        let catalogStore = WorkspaceCatalogStore(fileURL: rootURL.appendingPathComponent("catalog.json"))

        self.runtime = runtime
        self.filesystem = filesystem
        self.localFilesystem = filesystem
        self.artifacts = artifacts
        self.events = events
        self.core = AgentCore(
            runtime: runtime,
            filesystem: filesystem,
            capabilities: capabilities,
            artifacts: artifacts,
            events: events
        )
        self.catalogStore = catalogStore
        self.providerStore = providerStore
        self.secretStore = KeychainSecretStore()
        self.deviceID = DeviceID(DeviceIdentity.current())
        self.sessionID = SessionID.generate()
        self.providerSettings = providerStore.load()
        self.entries = try catalogStore.load()
    }

    private init(ephemeralWarning: String) {
        self.replayLab = ReplayLabModel(rootURL: nil)
        let artifacts = EphemeralArtifactStore()
        let events = EphemeralEventStore()
        let filesystem = InMemoryFilesystem()
        let runtime = InMemoryRuntime()
        let capabilities = EmptyHostCapabilities()
        let providerStore = ProviderSettingsStore(defaultSettings: Self.suggestedQwenSettings)

        self.runtime = runtime
        self.filesystem = filesystem
        self.localFilesystem = nil
        self.artifacts = artifacts
        self.events = events
        self.core = AgentCore(
            runtime: runtime,
            filesystem: filesystem,
            capabilities: capabilities,
            artifacts: artifacts,
            events: events
        )
        self.catalogStore = nil
        self.providerStore = providerStore
        self.secretStore = KeychainSecretStore()
        self.deviceID = DeviceID(DeviceIdentity.current())
        self.sessionID = SessionID.generate()
        self.providerSettings = providerStore.load()
        self.entries = []
        self.persistenceLabel = "仅本次运行"
        self.alertMessage = ephemeralWarning
    }

    static func development() -> AppEnvironment {
        do {
            let applicationSupport = try FileManager.default.url(
                for: .applicationSupportDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: true
            )
            let root = applicationSupport.appendingPathComponent("Sitation", isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            return try AppEnvironment(rootURL: root)
        } catch {
            return AppEnvironment(ephemeralWarning: "本地存储初始化失败，当前改为仅内存模式：\(error.localizedDescription)")
        }
    }

    func boot() async {
        guard case .notBooted = bootState else { return }
        bootState = .booting
        refreshSecretStatus()
        await loadAllProjections()
        observeEvents()
        do {
            let info = try await runtime.boot(configuration: RuntimeConfiguration(sessionID: sessionID))
            bootState = .ready(info)
            health = try await runtime.inspect()
        } catch {
            bootState = .failed(reason: error.localizedDescription)
        }
    }

    func create(_ kind: WorkspaceKind, title rawTitle: String) async -> String? {
        let trimmed = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let now = Date()
        let entry = WorkspaceEntry(
            sessionID: .generate(),
            runID: .generate(),
            kind: kind,
            title: trimmed.isEmpty ? (kind == .project ? "新项目" : "新聊天") : trimmed,
            createdAt: now,
            updatedAt: now
        )
        do {
            try await localFilesystem?.ensureWorkspace(for: entry.sessionID)
            let journal = makeJournal(runID: entry.runID)
            try await journal.append(.runCreated(sessionID: entry.sessionID, parentCheckpoint: nil))
            let updated = [entry] + entries
            try catalogStore?.save(updated)
            entries = updated
            await refresh(entry)
            return entry.id
        } catch {
            alertMessage = "无法创建\(kind.title)：\(error.localizedDescription)"
            return nil
        }
    }

    @discardableResult
    func submit(message: String, to entryID: String) -> Bool {
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, activeTasks[entryID] == nil,
              let entry = entries.first(where: { $0.id == entryID }), !entry.isArchived else { return false }
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performSend(message: text, entryID: entryID)
        }
        activeTasks[entryID] = task
        runningSessionIDs.insert(entryID)
        return true
    }

    func rename(entryID: String, title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        mutateEntry(entryID) { $0.title = trimmed }
    }

    func togglePin(entryID: String) {
        mutateEntry(entryID) { $0.pinnedAt = $0.isPinned ? nil : Date() }
    }

    func setArchived(_ archived: Bool, entryID: String) {
        guard !runningSessionIDs.contains(entryID) else {
            alertMessage = "请先停止当前任务，再归档。"
            return
        }
        mutateEntry(entryID) { $0.archivedAt = archived ? Date() : nil }
    }

    func saveDraft(_ text: String, entryID: String) {
        guard entries.first(where: { $0.id == entryID })?.draft != text else { return }
        mutateEntry(entryID) { $0.draft = text }
    }

    func saveInstructions(_ text: String, entryID: String) {
        mutateEntry(entryID) { $0.instructions = text.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    private func mutateEntry(_ id: String, change: (inout WorkspaceEntry) -> Void) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        var updated = entries
        change(&updated[index])
        do {
            try catalogStore?.save(updated)
            entries = updated
        } catch {
            alertMessage = "无法保存更改：\(error.localizedDescription)"
        }
    }

    func refreshFiles(entryID: String) async {
        guard let entry = entries.first(where: { $0.id == entryID }) else { return }
        do { filesBySession[entryID] = try await localFilesystem?.files(for: entry.sessionID) ?? [] }
        catch { alertMessage = "无法刷新文件：\(error.localizedDescription)" }
    }

    func previewFile(entryID: String, relativePath: String) async throws -> LocalWorkspaceFilesystem.TextPreview {
        guard let entry = entries.first(where: { $0.id == entryID }), entry.kind == .project,
              let localFilesystem else { throw RuntimeError.capabilityUnavailable(name: "file-preview") }
        return try await localFilesystem.preview(
            try GuestPath(space: .sessionWorkspace(entry.sessionID), relativePath: relativePath)
        )
    }

    func messagePreview(for entryID: String) -> String {
        for item in (projections[entryID]?.items ?? []).reversed() {
            switch item {
            case let .assistantMessage(message): return String(message.text.value.prefix(100))
            case let .userMessage(message): return String(message.text.value.prefix(100))
            default: continue
            }
        }
        return "开始新的对话"
    }

    func matchesSearch(_ query: String, entry: WorkspaceEntry) -> Bool {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if query.isEmpty || entry.title.localizedCaseInsensitiveContains(query) { return true }
        return (projections[entry.id]?.items ?? []).contains { item in
            switch item {
            case let .userMessage(message): message.text.value.localizedCaseInsensitiveContains(query)
            case let .assistantMessage(message): message.text.value.localizedCaseInsensitiveContains(query)
            default: false
            }
        }
    }

    func stop(entryID: String) {
        activeTasks[entryID]?.cancel()
    }

    func dismissAlert() {
        alertMessage = nil
    }

    func projection(for entryID: String) -> ConversationProjection? {
        projections[entryID]
    }

    func files(for entryID: String) -> [LocalWorkspaceFilesystem.FileEntry] {
        filesBySession[entryID] ?? []
    }

    func workspaceRoot(for entryID: String) -> GuestPath? {
        guard let entry = entries.first(where: { $0.id == entryID }) else { return nil }
        return try? GuestPath(space: .sessionWorkspace(entry.sessionID))
    }

    @discardableResult
    func updateProvider(settings: ProviderSettings, apiKey: String?) -> Bool {
        guard settings.validationMessage == nil else {
            alertMessage = settings.validationMessage
            return false
        }
        do {
            if let slot = settings.kind.secretSlot,
               let key = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines),
               !key.isEmpty {
                try secretStore.store(SecretValue(slot: slot, value: key))
            }
            providerSettings = settings
            providerStore.save(settings)
            refreshSecretStatus()
            return true
        } catch {
            alertMessage = error.localizedDescription
            return false
        }
    }

    func removeProviderSecret(kind: ProviderSettings.Kind) {
        guard let slot = kind.secretSlot else { return }
        do {
            try secretStore.remove(slot)
            refreshSecretStatus()
        } catch {
            alertMessage = error.localizedDescription
        }
    }

    func refreshHealth() async {
        guard case .ready = bootState else { return }
        health = try? await runtime.inspect()
    }

    var workspaceRoot: GuestPath? {
        try? GuestPath(space: .sessionWorkspace(sessionID))
    }

    var capabilities: RuntimeCapabilities? {
        guard case let .ready(info) = bootState else { return nil }
        return info.capabilities
    }

    var providerSummary: String {
        "\(providerSettings.kind.displayName) · \(providerSettings.modelID)"
    }

    private func performSend(message: String, entryID: String) async {
        defer {
            activeTasks[entryID] = nil
            runningSessionIDs.remove(entryID)
            streamingTextBySession[entryID] = nil
            streamingRequestIDs[entryID] = nil
        }
        guard let entry = entries.first(where: { $0.id == entryID }) else { return }
        let journal = makeJournal(runID: entry.runID)

        do {
            let priorEvents = try await events.events(forRun: entry.runID, after: nil, limit: .max)
            if !priorEvents.contains(where: {
                if case .runCreated = $0.payload { return true }
                return false
            }) {
                try await journal.append(.runCreated(sessionID: entry.sessionID, parentCheckpoint: nil))
            }
            let priorMessages = await ConversationTranscriptBuilder(artifacts: artifacts).build(from: priorEvents)

            let (signals, signalSink) = AsyncStream<StreamObservingProvider.Signal>.makeStream()
            let provider = try makeProvider(signalSink: signalSink)
            let signalTask = Task { @MainActor [weak self] in
                for await signal in signals {
                    guard let self else { return }
                    switch signal {
                    case let .textDelta(requestID, delta):
                        if self.streamingRequestIDs[entryID] != requestID {
                            self.streamingTextBySession[entryID] = ""
                            self.streamingRequestIDs[entryID] = requestID
                        }
                        if self.projections[entryID]?.items.contains(where: {
                            if case let .assistantMessage(message) = $0 { return message.requestID == requestID }
                            return false
                        }) != true {
                            self.streamingTextBySession[entryID, default: ""] += delta
                        }
                    case let .finished(_, error):
                        if let error, !(error is CancellationError), !Task.isCancelled { self.alertMessage = "模型响应失败：\(error.localizedDescription)" }
                    }
                }
            }
            defer {
                signalSink.finish()
                signalTask.cancel()
            }

            let workspace = try GuestPath(space: .sessionWorkspace(entry.sessionID))
            let context = ToolContext(
                sessionID: entry.sessionID,
                runID: entry.runID,
                cwd: workspace,
                environment: EnvironmentSnapshot(variables: [:]),
                grants: PermissionGrantSnapshot(grantID: .generate(), allowedCapabilities: [])
            )
            let registry: ToolRegistry
            if entry.kind == .project {
                registry = ToolRegistry(tools: [
                    ReadFileTool(filesystem: filesystem, artifacts: artifacts),
                    WriteFileTool(filesystem: filesystem, journal: journal),
                    EditFileTool(filesystem: filesystem, artifacts: artifacts, journal: journal),
                ])
            } else {
                registry = ToolRegistry(tools: [])
            }
            let gate = DefaultPermissionGate(
                grantID: .generate(),
                autoGrantedTools: entry.kind == .project ? ["read", "write", "edit"] : []
            )
            let loop = core.makeLoop(
                provider: provider,
                journal: journal,
                gate: gate,
                context: context,
                systemPrompt: systemPrompt(for: entry.kind) + (
                    entry.instructions?.isEmpty == false ? "\n\n用户为本会话设置的指令：\n" + (entry.instructions ?? "") : ""
                ),
                registry: registry
            )
            _ = try await loop.run(userMessage: message, priorMessages: priorMessages)
        } catch is CancellationError {
            _ = try? await journal.append(.runPaused(reason: "用户已停止本轮"))
        } catch {
            if Task.isCancelled {
                _ = try? await journal.append(.runPaused(reason: "用户已停止本轮"))
            } else {
                _ = try? await journal.append(.runFailed(reason: error.localizedDescription))
                alertMessage = "发送失败：\(error.localizedDescription)"
            }
        }

        await refresh(entry)
        updateEntryAfterConversation(entryID: entryID)
    }

    func testProvider(settings: ProviderSettings, apiKey: String) async throws -> String {
        let base = try configuredProvider(settings: settings, apiKey: apiKey)
        var response = ""
        var didComplete = false
        for try await event in base.send(ModelRequest(
            requestID: UUID().uuidString,
            messages: [ModelMessage(role: .user, text: "请只回复：连接成功")],
            tools: [], systemPrompt: "这是一次连接测试，请简短回答。"
        )) {
            try Task.checkCancellation()
            switch event {
            case let .textDelta(delta): response += delta
            case .completed: didComplete = true
            default: break
            }
        }
        guard didComplete, !response.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ProviderProbeError.emptyResponse
        }
        return String(response.prefix(160))
    }

    func hasSecret(for kind: ProviderSettings.Kind) -> Bool {
        guard let slot = kind.secretSlot else { return false }
        return (try? secretStore.contains(slot)) ?? false
    }

    private func configuredProvider(settings: ProviderSettings, apiKey: String? = nil) throws -> any ModelProvider {
        let suppliedKey = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolver: @Sendable () throws -> String? = { [secretStore] in
            if let suppliedKey, !suppliedKey.isEmpty { return suppliedKey }
            guard let slot = settings.kind.secretSlot else { return nil }
            return try secretStore.load(slot)?.reveal()
        }
        switch settings.kind {
        case .anthropic: return try AnthropicProvider(settings: settings, apiKey: resolver)
        case .openAICompatible: return try OpenAICompatibleProvider(settings: settings, apiKey: resolver)
        case .offlineFake:
            return OfflineFakeProvider(turns: [.text("离线示例 Provider 已收到消息。配置在线模型后可获得真实回答。")])
        }
    }

    private func makeProvider(
        signalSink: AsyncStream<StreamObservingProvider.Signal>.Continuation
    ) throws -> any ModelProvider {
        let base = try configuredProvider(settings: providerSettings)
        return StreamObservingProvider(wrapping: base, sink: signalSink)
    }

    private func systemPrompt(for kind: WorkspaceKind) -> String {
        switch kind {
        case .chat:
            "你是 Sitation 中的对话助手。直接、准确地回答用户。当前会话不提供任何工具。"
        case .project:
            """
            你是 Sitation 项目 Agent。你可以读取、完整写入或精确编辑当前项目的应用沙箱工作区。
            只在确有必要时调用工具；修改后说明改了哪些文件。当前没有 shell 工具，不得声称执行过命令。
            """
        }
    }

    private func makeJournal(runID: RunID) -> EventJournal {
        var knownSecrets: [SecretSlot: String] = [:]
        for slot in [SecretSlot.anthropicAPIKey, .openAIAPIKey] {
            if let secret = try? secretStore.load(slot) { knownSecrets[slot] = secret.reveal() }
        }
        return core.journal(
            runID: runID,
            deviceID: deviceID,
            redactor: SecretRedactor(secrets: knownSecrets)
        )
    }

    private func observeEvents() {
        guard eventObservationTask == nil, let observable = events as? any EventStoreObserving else { return }
        eventObservationTask = Task { @MainActor [weak self] in
            let changes = await observable.changes()
            for await batch in changes {
                guard let self else { return }
                let runIDs = Set(batch.map(\.runID))
                for entry in self.entries where runIDs.contains(entry.runID) {
                    await self.refresh(entry)
                }
            }
        }
    }

    private func loadAllProjections() async {
        for entry in entries { await refresh(entry) }
    }

    private func refresh(_ entry: WorkspaceEntry) async {
        let all = (try? await events.events(forRun: entry.runID, after: nil, limit: .max)) ?? []
        projections[entry.id] = await ConversationProjectionBuilder(artifacts: artifacts)
            .build(from: all, runID: entry.runID)
        if let requestID = streamingRequestIDs[entry.id],
           projections[entry.id]?.items.contains(where: {
               if case let .assistantMessage(message) = $0 { return message.requestID == requestID }
               return false
           }) == true {
            streamingTextBySession[entry.id] = nil
        }
        if let localFilesystem {
            filesBySession[entry.id] = (try? await localFilesystem.files(for: entry.sessionID)) ?? []
        }
    }

    private func updateEntryAfterConversation(entryID: String) {
        guard let index = entries.firstIndex(where: { $0.id == entryID }) else { return }
        entries[index].updatedAt = Date()
        if let derived = projections[entryID]?.derivedTitle,
           entries[index].title == "新项目" || entries[index].title == "新聊天" {
            entries[index].title = derived
        }
        entries.sort { $0.updatedAt > $1.updatedAt }
        try? saveCatalog()
    }

    private func saveCatalog() throws {
        try catalogStore?.save(entries)
    }

    private func refreshSecretStatus() {
        do {
            hasProviderSecret = try providerSettings.kind.secretSlot.map(secretStore.contains) ?? false
        } catch {
            hasProviderSecret = false
            alertMessage = error.localizedDescription
        }
    }
}

private enum ProviderProbeError: LocalizedError {
    case emptyResponse
    var errorDescription: String? { "服务已返回，但没有完整的文本回答。请检查模型与输出 token 配置。" }
}
