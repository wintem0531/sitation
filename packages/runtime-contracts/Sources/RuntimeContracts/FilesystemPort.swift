import Foundation
import SitationFoundation

/// guest 路径与宿主资源之间的唯一桥梁（`system-architecture.md` §5.2）。
///
/// 宿主绝对路径与 security-scoped bookmark 原始数据只能停留在实现内部，
/// 不得经由返回值向上层泄漏。
public protocol FilesystemPort: Sendable {
    /// 校验路径处于已授权空间内。越界一律抛 `pathOutsideGrantedSpace`。
    func resolve(_ path: GuestPath, for access: MountAccess) async throws -> ResolvedResource

    /// 挂载外部授权目录，返回逻辑描述。宿主路径不出现在返回值中。
    func mount(_ request: MountRequest) async throws -> MountSnapshot
    func unmount(mountID: MountID) async throws

    /// 计算工作区变更集，用于生成 FileDeltaRecorded 事件。
    func changeSet(for space: GuestPath.Space, since baseline: ContentDigest?) async throws -> FileChangeSet

    /// 按内容 hash 写入 ArtifactStore，返回 digest。相同内容只存一次。
    func store(contentsOf path: GuestPath) async throws -> ContentDigest

    /// 原子写入：临时文件 + replace（`system-architecture.md` §7.2）。
    func writeAtomically(_ data: Data, to path: GuestPath) async throws -> ContentDigest
}

/// 解析结果只暴露上层需要的判定信息。`availability` 让 UI 能区分
/// "无权限" / "未下载" / "暂不可用" 三种状态，而不是笼统地报失败。
public struct ResolvedResource: Hashable, Sendable {
    public let guestPath: GuestPath
    public let availability: ResourceAvailability
    public let access: MountAccess
    public let isDirectory: Bool

    public init(guestPath: GuestPath, availability: ResourceAvailability, access: MountAccess, isDirectory: Bool) {
        self.guestPath = guestPath
        self.availability = availability
        self.access = access
        self.isDirectory = isDirectory
    }
}

public enum ResourceAvailability: String, Hashable, Sendable, Codable {
    case available
    /// File Provider 对象存在但尚未下载，需异步物化。
    case notDownloaded = "not-downloaded"
    /// bookmark 已 stale 或授权被撤销。
    case permissionRevoked = "permission-revoked"
    /// provider 离线等临时不可用。
    case temporarilyUnavailable = "temporarily-unavailable"
    case missing
}

public struct MountRequest: Sendable {
    public let mountID: MountID
    public let access: MountAccess
    public let displayName: String
    /// 由平台层解析的不透明授权句柄（bookmark 数据等）。上层不解释其内容。
    public let authorizationHandle: Data
    public let expiresAt: Date?

    public init(
        mountID: MountID,
        access: MountAccess,
        displayName: String,
        authorizationHandle: Data,
        expiresAt: Date? = nil
    ) {
        self.mountID = mountID
        self.access = access
        self.displayName = displayName
        self.authorizationHandle = authorizationHandle
        self.expiresAt = expiresAt
    }
}

/// workspace Merkle 变更集。冲突以"同路径不同 base hash"判定，
/// 保留两份并产生冲突事件，不做静默覆盖（`execution-sync-and-replay.md` §7.5）。
public struct FileChangeSet: Hashable, Sendable, Codable {
    public struct Entry: Hashable, Sendable, Codable {
        public enum Kind: String, Hashable, Sendable, Codable {
            case added, modified, removed
        }

        public let path: GuestPath
        public let kind: Kind
        public let digest: ContentDigest?
        public let baseDigest: ContentDigest?

        public init(path: GuestPath, kind: Kind, digest: ContentDigest?, baseDigest: ContentDigest?) {
            self.path = path
            self.kind = kind
            self.digest = digest
            self.baseDigest = baseDigest
        }
    }

    public let treeDigest: ContentDigest
    public let entries: [Entry]

    public init(treeDigest: ContentDigest, entries: [Entry]) {
        self.treeDigest = treeDigest
        self.entries = entries
    }
}
