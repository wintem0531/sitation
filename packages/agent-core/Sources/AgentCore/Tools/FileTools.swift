import Domain
import Foundation
import RuntimeContracts
import SitationFoundation

/// 文件工具共用的路径解析。
///
/// 模型给的是相对路径，落到 `GuestPath` 由 `init(space:relativePath:)` 做越界检查——
/// 它对 `..` 逃逸抛错而非静默夹紧，所以这里不再自己拼字符串校验。
private func resolveGuestPath(_ relativePath: String, sessionID: SessionID) throws -> GuestPath {
    try GuestPath(space: .sessionWorkspace(sessionID), relativePath: relativePath)
}

/// 读文件。经 `FilesystemPort` 而不是 `bash cat`：
/// 后者拿不到 `ResourceAvailability`，无法区分"无权限"/"未下载"/"暂不可用"，
/// 只能笼统报错，而 UI 需要这三态来提示用户该做什么。
public struct ReadFileTool: Tool {
    public static let toolName = "read"

    private let filesystem: any FilesystemPort
    private let artifacts: any ArtifactStore

    public init(filesystem: any FilesystemPort, artifacts: any ArtifactStore) {
        self.filesystem = filesystem
        self.artifacts = artifacts
    }

    public var spec: ToolSpec {
        ToolSpec(
            name: Self.toolName,
            description: "读取会话工作区内的文件内容。",
            parametersJSON: Data("""
            {"type":"object","properties":{\
            "path":{"type":"string","description":"相对会话工作区的路径"}},\
            "required":["path"]}
            """.utf8),
            permission: .none,
            hasExternalSideEffects: false
        )
    }

    public func invoke(_ call: ToolCall, context: ToolContext) async throws -> ToolResult {
        let arguments = try JSONDecoder().decode(Arguments.self, from: call.argumentsJSON)
        let path = try resolveGuestPath(arguments.path, sessionID: context.sessionID)
        let resolved = try await filesystem.resolve(path, for: .readOnly)

        guard resolved.availability == .available else {
            return ToolResult(
                stepID: call.stepID,
                outcome: .failed(reason: "文件不可用：\(resolved.availability.rawValue)")
            )
        }
        let digest = try await filesystem.store(contentsOf: path)
        return ToolResult(stepID: call.stepID, outcome: .ok(contentObject: digest))
    }

    private struct Arguments: Decodable {
        let path: String
    }
}

/// 写文件。原子写由 `FilesystemPort.writeAtomically` 保证（临时文件 + replace），
/// 不允许 shell 重定向绕过——那样 read-only mount 上的写就拦不住了。
public struct WriteFileTool: Tool {
    public static let toolName = "write"

    private let filesystem: any FilesystemPort
    private let journal: EventJournal

    public init(filesystem: any FilesystemPort, journal: EventJournal) {
        self.filesystem = filesystem
        self.journal = journal
    }

    public var spec: ToolSpec {
        ToolSpec(
            name: Self.toolName,
            description: "以完整内容覆盖写入会话工作区内的文件。",
            parametersJSON: Data("""
            {"type":"object","properties":{\
            "path":{"type":"string","description":"相对会话工作区的路径"},\
            "content":{"type":"string","description":"文件完整内容"}},\
            "required":["path","content"]}
            """.utf8),
            permission: .grantRequired,
            hasExternalSideEffects: true
        )
    }

    public func invoke(_ call: ToolCall, context: ToolContext) async throws -> ToolResult {
        let arguments = try JSONDecoder().decode(Arguments.self, from: call.argumentsJSON)
        let path = try resolveGuestPath(arguments.path, sessionID: context.sessionID)
        _ = try await filesystem.resolve(path, for: .readWrite)

        let digest = try await filesystem.writeAtomically(Data(arguments.content.utf8), to: path)
        let changeSet = try await filesystem.changeSet(
            for: .sessionWorkspace(context.sessionID),
            since: nil
        )
        try await journal.append(.fileDeltaRecorded(
            stepID: call.stepID,
            changeSetDigest: changeSet.treeDigest
        ))
        return ToolResult(stepID: call.stepID, outcome: .ok(contentObject: digest))
    }

    private struct Arguments: Decodable {
        let path: String
        let content: String
    }
}

/// 改文件。唯一替换语义：`oldString` 必须在文件中出现且仅出现一次，
/// 否则拒绝而不是改第一处——猜哪一处是用户想改的会静默改错地方。
public struct EditFileTool: Tool {
    public static let toolName = "edit"

    private let filesystem: any FilesystemPort
    private let artifacts: any ArtifactStore
    private let journal: EventJournal

    public init(filesystem: any FilesystemPort, artifacts: any ArtifactStore, journal: EventJournal) {
        self.filesystem = filesystem
        self.artifacts = artifacts
        self.journal = journal
    }

    public var spec: ToolSpec {
        ToolSpec(
            name: Self.toolName,
            description: "替换文件中的一段唯一文本。oldString 必须恰好出现一次。",
            parametersJSON: Data("""
            {"type":"object","properties":{\
            "path":{"type":"string","description":"相对会话工作区的路径"},\
            "oldString":{"type":"string","description":"被替换的原文，必须唯一"},\
            "newString":{"type":"string","description":"替换后的文本"}},\
            "required":["path","oldString","newString"]}
            """.utf8),
            permission: .grantRequired,
            hasExternalSideEffects: true
        )
    }

    public func invoke(_ call: ToolCall, context: ToolContext) async throws -> ToolResult {
        let arguments = try JSONDecoder().decode(Arguments.self, from: call.argumentsJSON)
        let path = try resolveGuestPath(arguments.path, sessionID: context.sessionID)
        _ = try await filesystem.resolve(path, for: .readWrite)

        let currentDigest = try await filesystem.store(contentsOf: path)
        let data = try await artifacts.get(currentDigest)
        guard let text = String(data: data, encoding: .utf8) else {
            return ToolResult(stepID: call.stepID, outcome: .failed(reason: "文件不是 UTF-8 文本"))
        }

        let occurrences = text.components(separatedBy: arguments.oldString).count - 1
        guard occurrences == 1 else {
            let reason = occurrences == 0
                ? "未找到 oldString"
                : "oldString 出现 \(occurrences) 次，不唯一"
            return ToolResult(stepID: call.stepID, outcome: .failed(reason: reason))
        }

        let updated = text.replacingOccurrences(of: arguments.oldString, with: arguments.newString)
        let digest = try await filesystem.writeAtomically(Data(updated.utf8), to: path)
        let changeSet = try await filesystem.changeSet(
            for: .sessionWorkspace(context.sessionID),
            since: currentDigest
        )
        try await journal.append(.fileDeltaRecorded(
            stepID: call.stepID,
            changeSetDigest: changeSet.treeDigest
        ))
        return ToolResult(stepID: call.stepID, outcome: .ok(contentObject: digest))
    }

    private struct Arguments: Decodable {
        let path: String
        let oldString: String
        let newString: String
    }
}
