import Domain
import Foundation
import Persistence
import RuntimeContracts
import SitationFoundation

/// 第一阶段的受控文件重放：空工作区起步，只运行 write → edit → read。
/// 独立于模型与 Linux runtime；不代表任意 Agent 轨迹都可重放。
public struct FileReplayArchive: Codable, Hashable, Sendable {
    public let version: Int
    public let executor: String
    public let sourceRunID: RunID
    public let createdAt: Date
    public let steps: [Step]

    public struct Step: Codable, Hashable, Sendable {
        public let toolName: String
        public let argumentsJSON: Data
        public let expectedDigest: ContentDigest
    }

    public func exportData() throws -> Data {
        let payload = try Self.encoder.encode(self)
        return try Self.encoder.encode(Envelope(payload: payload, digest: ContentDigest(hashing: payload)))
    }

    public static func decode(_ data: Data) throws -> Self {
        guard data.count <= 262_144 else { throw FileReplayError.invalidArchive("记录过大") }
        let envelope = try JSONDecoder().decode(Envelope.self, from: data)
        guard ContentDigest(hashing: envelope.payload) == envelope.digest else {
            throw FileReplayError.invalidArchive("记录校验失败，文件可能已损坏")
        }
        let archive = try JSONDecoder().decode(Self.self, from: envelope.payload)
        try archive.validate()
        return archive
    }

    /// 白名单同时约束操作顺序、路径与参数，导入不会获得任意工具执行能力。
    func validate() throws {
        guard version == 1, executor == "sitation.file-tools.v1.empty-workspace",
              steps.map(\.toolName) == ["write", "edit", "read"] else {
            throw FileReplayError.invalidArchive("不支持的记录版本或工具序列")
        }
        let allowedKeys: [Set<String>] = [["path", "content"], ["path", "oldString", "newString"], ["path"]]
        let redactor = SecretRedactor(secrets: [:])
        for (index, step) in steps.enumerated() {
            let arguments = try JSONDecoder().decode([String: String].self, from: step.argumentsJSON)
            guard Set(arguments.keys) == allowedKeys[index], arguments["path"] == "replay.txt",
                  arguments.values.allSatisfy({ $0.utf8.count <= 16_384 && redactor.redact($0) == $0 }),
                  index != 1 || arguments["oldString"]?.isEmpty == false else {
                throw FileReplayError.invalidArchive("仅支持 replay.txt 的受控文本读写，参数无效或含敏感内容")
            }
        }
    }

    private struct Envelope: Codable {
        let payload: Data
        let digest: ContentDigest
    }

    fileprivate static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }
}

public struct FileReplayResult: Codable, Hashable, Sendable {
    public let runID: RunID
    public let sessionID: SessionID
    public let sourceRunID: RunID?
    public let steps: [Step]
    public let output: String

    public var matches: Bool { steps.count == 3 && steps.allSatisfy(\.matches) }

    public struct Step: Codable, Hashable, Sendable {
        public let toolName: String
        public let expectedDigest: ContentDigest
        public let actualDigest: ContentDigest
        public var matches: Bool { expectedDigest == actualDigest }
    }
}

public struct FileReplaySnapshot: Codable, Sendable {
    public let archive: FileReplayArchive
    public let result: FileReplayResult?
}

public enum FileReplayError: LocalizedError {
    case invalidArchive(String)
    case execution(String)
    case busy

    public var errorDescription: String? {
        switch self {
        case let .invalidArchive(reason), let .execution(reason): reason
        case .busy: "正在执行，请稍后再试"
        }
    }
}

/// 每次执行创建独立 session/run。对象与事件先落盘，完整记录最后原子发布。
public actor FileReplayLab {
    private let rootURL: URL
    private let filesystem: LocalWorkspaceFilesystem
    private let artifacts: FileArtifactStore
    private let events: FileEventStore
    private let deviceID: DeviceID
    private var isRunning = false

    public init(rootURL: URL, deviceID: DeviceID) throws {
        self.rootURL = rootURL
        self.deviceID = deviceID
        let artifacts = try FileArtifactStore(rootURL: rootURL.appendingPathComponent("objects"))
        self.artifacts = artifacts
        filesystem = try LocalWorkspaceFilesystem(rootURL: rootURL.appendingPathComponent("workspace"), artifacts: artifacts)
        events = try FileEventStore(fileURL: rootURL.appendingPathComponent("events.json"))
    }

    public func load() throws -> FileReplaySnapshot? {
        let url = rootURL.appendingPathComponent("latest.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let snapshot = try JSONDecoder().decode(FileReplaySnapshot.self, from: Data(contentsOf: url))
        try snapshot.archive.validate()
        return snapshot
    }

    /// 导入只验证并保存；用户显式点击重放才会执行。
    public func importArchive(_ data: Data) throws -> FileReplaySnapshot {
        guard !isRunning else { throw FileReplayError.busy }
        let snapshot = FileReplaySnapshot(archive: try FileReplayArchive.decode(data), result: nil)
        try publish(snapshot)
        return snapshot
    }

    public func record(text: String) async throws -> FileReplaySnapshot {
        guard !isRunning else { throw FileReplayError.busy }
        isRunning = true
        defer { isRunning = false }
        let input = SecretRedactor(secrets: [:]).redact(text.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !input.isEmpty, input.utf8.count <= 8_192 else {
            throw FileReplayError.execution("请输入 1～8192 字节的示例文本")
        }
        // 替换整个初始文件，输入里即使出现状态文本也不会造成多次匹配。
        let initial = "状态：待完成\n\(input)\n"
        let finished = "状态：已完成\n\(input)\n"
        let arguments: [[String: String]] = [
            ["path": "replay.txt", "content": initial],
            ["path": "replay.txt", "oldString": initial, "newString": finished],
            ["path": "replay.txt"]
        ]
        let names = ["write", "edit", "read"]
        let recipe = try arguments.enumerated().map { index, values in
            FileReplayArchive.Step(toolName: names[index], argumentsJSON: try FileReplayArchive.encoder.encode(values),
                                   expectedDigest: ContentDigest(hashing: Data()))
        }
        let result = try await execute(steps: recipe, sourceRunID: nil)
        let archive = FileReplayArchive(
            version: 1, executor: "sitation.file-tools.v1.empty-workspace", sourceRunID: result.runID,
            createdAt: Date(), steps: zip(recipe, result.steps).map { input, output in
                .init(toolName: input.toolName, argumentsJSON: input.argumentsJSON, expectedDigest: output.actualDigest)
            }
        )
        let snapshot = FileReplaySnapshot(archive: archive, result: result)
        try publish(snapshot)
        return snapshot
    }

    public func replay(_ archive: FileReplayArchive) async throws -> FileReplaySnapshot {
        guard !isRunning else { throw FileReplayError.busy }
        try archive.validate()
        isRunning = true
        defer { isRunning = false }
        let result = try await execute(steps: archive.steps, sourceRunID: archive.sourceRunID)
        let snapshot = FileReplaySnapshot(archive: archive, result: result)
        try publish(snapshot)
        return snapshot
    }

    private func publish(_ snapshot: FileReplaySnapshot) throws {
        let data = try FileReplayArchive.encoder.encode(snapshot)
        if let result = snapshot.result {
            let history = rootURL.appendingPathComponent("runs", isDirectory: true)
            try FileManager.default.createDirectory(at: history, withIntermediateDirectories: true)
            try data.write(to: history.appendingPathComponent("\(result.runID.rawValue).json"), options: .atomic)
        }
        try data.write(to: rootURL.appendingPathComponent("latest.json"), options: .atomic)
    }

    private func execute(steps: [FileReplayArchive.Step], sourceRunID: RunID?) async throws -> FileReplayResult {
        let runID = RunID.generate()
        let sessionID = SessionID.generate()
        try await filesystem.ensureWorkspace(for: sessionID)
        let journal = EventJournal(artifacts: artifacts, events: events, redactor: SecretRedactor(secrets: [:]),
                                   runID: runID, deviceID: deviceID)
        let registry = ToolRegistry(tools: [WriteFileTool(filesystem: filesystem, journal: journal),
                                           EditFileTool(filesystem: filesystem, artifacts: artifacts, journal: journal),
                                           ReadFileTool(filesystem: filesystem, artifacts: artifacts)])
        // 只有通过上面的固定路径/序列校验后，才授予新工作区的文件操作权限。
        let grantID = PermissionGrantID.generate()
        let gate = DefaultPermissionGate(grantID: grantID, autoGrantedTools: ["write", "edit"])
        let context = ToolContext(sessionID: sessionID, runID: runID,
                                  cwd: try GuestPath(space: .sessionWorkspace(sessionID), relativePath: ""),
                                  environment: EnvironmentSnapshot(variables: [:]),
                                  grants: PermissionGrantSnapshot(grantID: grantID, allowedCapabilities: []))
        try await journal.append(.runCreated(sessionID: sessionID, parentCheckpoint: nil))
        var results: [FileReplayResult.Step] = []
        var output = ""
        do {
            for step in steps {
                try Task.checkCancellation()
                let call = ToolCall(stepID: .generate(), toolName: step.toolName, argumentsJSON: step.argumentsJSON)
                guard let tool = registry.tool(named: step.toolName) else { throw FileReplayError.execution("工具不可用") }
                let arguments = try await journal.store(data: step.argumentsJSON, mimeType: "application/json", origin: .schema)
                try await journal.append(.toolCallProposed(stepID: call.stepID, toolName: call.toolName, argumentsObject: arguments))
                guard case let .granted(grants) = await gate.decide(call, spec: tool.spec, context: context) else {
                    try await journal.append(.permissionDenied(stepID: call.stepID, reason: "文件操作未获授权"))
                    throw FileReplayError.execution("文件操作未获授权")
                }
                let grantDigest = try await journal.store(data: JSONEncoder().encode(grants), mimeType: "application/json", origin: .schema)
                try await journal.append(.permissionGranted(stepID: call.stepID, grantDigest: grantDigest))
                try await journal.append(.toolCallStarted(stepID: call.stepID))
                let digest: ContentDigest
                do {
                    let grantedContext = ToolContext(sessionID: sessionID, runID: runID, cwd: context.cwd,
                                                     environment: context.environment, grants: grants)
                    let result = try await tool.invoke(call, context: grantedContext)
                    guard case let .ok(contentObject) = result.outcome else {
                        if case let .failed(reason) = result.outcome { throw FileReplayError.execution(reason) }
                        throw FileReplayError.execution("工具未返回内容")
                    }
                    digest = contentObject
                    let data = try await artifacts.get(digest)
                    guard ContentDigest(hashing: data) == digest else { throw FileReplayError.execution("产物校验失败") }
                    output = String(decoding: data, as: UTF8.self)
                } catch {
                    try await journal.append(.toolCallFailed(stepID: call.stepID, reason: "文件步骤执行失败"))
                    throw error
                }
                try await journal.append(.toolCallCompleted(stepID: call.stepID, resultObject: digest))
                results.append(.init(toolName: step.toolName,
                                     expectedDigest: sourceRunID == nil ? digest : step.expectedDigest, actualDigest: digest))
                // 偏离时停止，避免继续执行依赖错误状态的步骤。
                if sourceRunID != nil, digest != step.expectedDigest {
                    try await journal.append(.runPaused(reason: "重放内容哈希不一致，已停止后续步骤"))
                    return FileReplayResult(runID: runID, sessionID: sessionID, sourceRunID: sourceRunID, steps: results, output: output)
                }
            }
            try await journal.append(.runCompleted)
            return FileReplayResult(runID: runID, sessionID: sessionID, sourceRunID: sourceRunID, steps: results, output: output)
        } catch {
            _ = try? await journal.append(.runFailed(reason: "文件重放未完成；可从头创建新的重放"))
            throw error
        }
    }
}
