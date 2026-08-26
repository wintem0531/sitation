import Foundation
import SitationFoundation

/// 一次命令执行的完整描述。`system-architecture.md` §5.1 列出的每个字段都是必填：
/// 契约明确要求"不依赖隐形的长期 shell 状态"，所以 cwd、env、mount、权限都随请求携带，
/// 而不是靠 runtime 内部残留的会话状态推断。
public struct CommandRequest: Hashable, Sendable, Codable {
    public let commandID: CommandID
    public let sessionID: SessionID
    public let runID: RunID
    public let stepID: StepID
    public let payload: Payload
    public let cwd: GuestPath
    public let environment: EnvironmentSnapshot
    /// stdin 以内容寻址引用传递，避免大输入在事件流里重复内联。
    public let stdinObject: ContentDigest?
    public let timeout: Duration
    public let networkPolicy: NetworkPolicy
    public let resourceBudget: ResourceBudget
    public let mounts: [MountSnapshot]
    public let permissionGrants: PermissionGrantSnapshot

    public init(
        commandID: CommandID,
        sessionID: SessionID,
        runID: RunID,
        stepID: StepID,
        payload: Payload,
        cwd: GuestPath,
        environment: EnvironmentSnapshot,
        stdinObject: ContentDigest? = nil,
        timeout: Duration,
        networkPolicy: NetworkPolicy,
        resourceBudget: ResourceBudget,
        mounts: [MountSnapshot],
        permissionGrants: PermissionGrantSnapshot
    ) {
        self.commandID = commandID
        self.sessionID = sessionID
        self.runID = runID
        self.stepID = stepID
        self.payload = payload
        self.cwd = cwd
        self.environment = environment
        self.stdinObject = stdinObject
        self.timeout = timeout
        self.networkPolicy = networkPolicy
        self.resourceBudget = resourceBudget
        self.mounts = mounts
        self.permissionGrants = permissionGrants
    }

    /// executable+argv 或 script body 二选一，用 enum 表达以排除"两者都空"的非法状态。
    public enum Payload: Hashable, Sendable, Codable {
        case executable(path: String, argv: [String])
        case script(interpreter: String, bodyObject: ContentDigest)
    }
}

/// 受控 env 快照。secret 只以 slot 名出现，值在执行前由权限层单独注入
/// （`execution-sync-and-replay.md` §6）。
public struct EnvironmentSnapshot: Hashable, Sendable, Codable {
    public let variables: [String: String]
    public let secretSlots: [String: SecretSlot]

    public init(variables: [String: String], secretSlots: [String: SecretSlot] = [:]) {
        self.variables = variables
        self.secretSlots = secretSlots
    }

    /// 只覆盖明文变量与 slot 名，因此可安全写入轨迹。
    public func digest() throws -> ContentDigest {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let payload = DigestPayload(
            variables: variables,
            secretSlotNames: secretSlots.mapValues(\.name)
        )
        return ContentDigest(hashing: try encoder.encode(payload))
    }

    private struct DigestPayload: Encodable {
        let variables: [String: String]
        let secretSlotNames: [String: String]
    }
}

public enum NetworkPolicy: String, Hashable, Sendable, Codable {
    case denied
    case allowed
    /// 记录响应以支持 R3 受控重放（`execution-sync-and-replay.md` §5）。
    case record
    case replayRecorded = "replay-recorded"
}

public struct ResourceBudget: Hashable, Sendable, Codable {
    public let maxMemoryBytes: UInt64?
    public let maxOutputBytes: UInt64?
    public let maxProcesses: Int?

    public init(maxMemoryBytes: UInt64? = nil, maxOutputBytes: UInt64? = nil, maxProcesses: Int? = nil) {
        self.maxMemoryBytes = maxMemoryBytes
        self.maxOutputBytes = maxOutputBytes
        self.maxProcesses = maxProcesses
    }
}

/// mount 的逻辑描述。宿主绝对路径与 security-scoped bookmark 原始数据都不出现在这里，
/// 它们由 `FilesystemPort` 实现私有持有（`system-architecture.md` §7.2）。
public struct MountSnapshot: Hashable, Sendable, Codable {
    public let mountID: MountID
    public let guestPath: GuestPath
    public let access: MountAccess
    public let displayName: String

    public init(mountID: MountID, guestPath: GuestPath, access: MountAccess, displayName: String) {
        self.mountID = mountID
        self.guestPath = guestPath
        self.access = access
        self.displayName = displayName
    }
}

public enum MountAccess: String, Hashable, Sendable, Codable {
    case readOnly = "read-only"
    case readWrite = "read-write"
}

public struct PermissionGrantSnapshot: Hashable, Sendable, Codable {
    public let grantID: PermissionGrantID
    public let allowedCapabilities: Set<String>
    public let expiresAt: Date?

    public init(grantID: PermissionGrantID, allowedCapabilities: Set<String>, expiresAt: Date? = nil) {
        self.grantID = grantID
        self.allowedCapabilities = allowedCapabilities
        self.expiresAt = expiresAt
    }
}
