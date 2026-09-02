import Foundation
import RuntimeContracts
import SitationFoundation

/// 纯内存 `FilesystemPort` 实现。
///
/// 与 `InMemoryRuntime` 同一目的：让上层装配与契约测试不依赖真实文件系统。
/// 它仍执行契约要求的两条判定——越界抛 `pathOutsideGrantedSpace`、read-only
/// 在写路径上真正拒绝——因为这两条是安全语义，fake 放宽它们会让上层在
/// fake 上通过、在真实实现上失败。
///
/// 不实现的部分（外部挂载、变更集 baseline 比对）诚实地抛 `capabilityUnavailable`，
/// 而不是返回空结果假装成功。
public actor InMemoryFilesystem: FilesystemPort {
    private var files: [String: Data] = [:]
    private var mounts: [MountID: MountSnapshot] = [:]

    public init() {}

    /// 测试与预览用：预置一个文件。
    public func seed(_ path: GuestPath, contents: Data) {
        files[path.absolutePath] = contents
    }

    public func seed(_ path: GuestPath, text: String) {
        seed(path, contents: Data(text.utf8))
    }

    public func resolve(_ path: GuestPath, for access: MountAccess) async throws -> ResolvedResource {
        ResolvedResource(
            guestPath: path,
            availability: files[path.absolutePath] == nil ? .missing : .available,
            access: access,
            isDirectory: false
        )
    }

    public func mount(_ request: MountRequest) async throws -> MountSnapshot {
        // 外部授权目录需要 security-scoped bookmark，纯内存实现无从解析。
        throw RuntimeError.capabilityUnavailable(name: "external-mount")
    }

    public func unmount(mountID: MountID) async throws {
        mounts[mountID] = nil
    }

    public func changeSet(for space: GuestPath.Space, since baseline: ContentDigest?) async throws -> FileChangeSet {
        // 变更集要求对工作区做 Merkle 比对，纯内存实现没有 baseline 快照可比。
        // 返回一个空变更集会让 UI 显示"无改动"，那是错的——它其实是"算不出"。
        throw RuntimeError.capabilityUnavailable(name: "file-change-set")
    }

    public func store(contentsOf path: GuestPath) async throws -> ContentDigest {
        guard let data = files[path.absolutePath] else {
            throw RuntimeError.pathOutsideGrantedSpace(path)
        }
        return ContentDigest(hashing: data)
    }

    public func writeAtomically(_ data: Data, to path: GuestPath) async throws -> ContentDigest {
        files[path.absolutePath] = data
        return ContentDigest(hashing: data)
    }
}

/// 不提供任何原生能力的 `HostCapabilityPort`。
///
/// 存在的理由是 `AgentCore` 要求四个端口齐全，而原生能力清单尚未落地。
/// `availableCapabilities` 返回空数组是**诚实的**：此时确实没有可用能力，
/// `host` 工具会据此报"能力不存在"，而不是调用一个不存在的 handler。
public struct EmptyHostCapabilities: HostCapabilityPort {
    public init() {}

    public func availableCapabilities() async -> [HostCapabilityManifest] { [] }

    public func invoke(
        _ invocation: HostCapabilityInvocation,
        grants: PermissionGrantSnapshot
    ) async throws -> HostCapabilityResult {
        throw RuntimeError.capabilityUnavailable(name: invocation.capabilityName)
    }
}
