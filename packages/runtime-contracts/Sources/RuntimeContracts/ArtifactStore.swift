import Foundation
import SitationFoundation

/// 内容寻址存储。布局固定为 `objects/sha256/ab/cd/<full-digest>`
/// （`execution-sync-and-replay.md` §3.3），相同内容只存/传一次。
public protocol ArtifactStore: Sendable {
    func put(_ data: Data, metadata: ArtifactMetadata) async throws -> ContentDigest
    func get(_ digest: ContentDigest) async throws -> Data
    func contains(_ digest: ContentDigest) async -> Bool
    func metadata(for digest: ContentDigest) async throws -> ArtifactMetadata
    /// 缺失闭包计算：设备 B 打开会话时据此决定要下载哪些对象。
    func missing(from digests: some Sequence<ContentDigest> & Sendable) async -> [ContentDigest]
}

public struct ArtifactMetadata: Hashable, Sendable, Codable {
    public let byteCount: Int
    public let mimeType: String
    public let logicalName: String?
    public let origin: Origin
    public let sensitivity: Sensitivity
    public let syncPolicy: SyncPolicy

    public init(
        byteCount: Int,
        mimeType: String,
        logicalName: String? = nil,
        origin: Origin,
        sensitivity: Sensitivity,
        syncPolicy: SyncPolicy
    ) {
        self.byteCount = byteCount
        self.mimeType = mimeType
        self.logicalName = logicalName
        self.origin = origin
        self.sensitivity = sensitivity
        self.syncPolicy = syncPolicy
    }

    public enum Origin: String, Hashable, Sendable, Codable {
        case userAttachment = "user-attachment"
        case commandOutput = "command-output"
        case workspaceFile = "workspace-file"
        case externalMount = "external-mount"
        case schema
    }

    /// 敏感级影响是否允许进入同步通道与导出包。
    public enum Sensitivity: String, Hashable, Sendable, Codable {
        case normal
        case containsRedactions
        /// 永不离开本机。secret 与 bookmark 原始数据属于此级。
        case localOnly = "local-only"
    }

    /// 对应 `execution-sync-and-replay.md` §7.4 的同步优先级。
    public enum SyncPolicy: String, Hashable, Sendable, Codable {
        case p0, p1, p2, p3
        case never
    }
}
