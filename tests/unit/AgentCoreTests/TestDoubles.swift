import AgentCore
import Domain
import Foundation
import Persistence
import RuntimeContracts
import SitationFoundation

/// 内存 `ArtifactStore`。按 digest 存一次，重复内容自然去重。
actor MemoryArtifactStore: ArtifactStore {
    private var objects: [ContentDigest: Data] = [:]
    private var metadataByDigest: [ContentDigest: ArtifactMetadata] = [:]

    func put(_ data: Data, metadata: ArtifactMetadata) async throws -> ContentDigest {
        let digest = ContentDigest(hashing: data)
        objects[digest] = data
        metadataByDigest[digest] = metadata
        return digest
    }

    func get(_ digest: ContentDigest) async throws -> Data {
        guard let data = objects[digest] else {
            throw ArtifactStoreError.notFound(digest)
        }
        return data
    }

    func contains(_ digest: ContentDigest) async -> Bool {
        objects[digest] != nil
    }

    func metadata(for digest: ContentDigest) async throws -> ArtifactMetadata {
        guard let metadata = metadataByDigest[digest] else {
            throw ArtifactStoreError.notFound(digest)
        }
        return metadata
    }

    func missing(from digests: some Sequence<ContentDigest> & Sendable) async -> [ContentDigest] {
        digests.filter { objects[$0] == nil }
    }

    /// 测试用：断言"事件 payload 只放 digest"时要能反查内容。
    /// 全部对象的文本形态，供"落盘内容不得含 secret 明文"这类全量检查使用。
    func allStoredText() -> [String] {
        objects.values.compactMap { String(data: $0, encoding: .utf8) }
    }

    func storedText(_ digest: ContentDigest) -> String? {
        objects[digest].flatMap { String(data: $0, encoding: .utf8) }
    }
}

enum ArtifactStoreError: Error {
    case notFound(ContentDigest)
}

/// 内存 `EventStore`。append-only 且按 eventID 幂等——
/// 这是"重复 push/pull 不产生重复事件"的前提，测试要能验证它。
actor MemoryEventStore: EventStore {
    private var events: [ExecutionEvent] = []
    private var seen: Set<EventID> = []

    func append(_ incoming: [ExecutionEvent]) async throws -> AppendResult {
        var appended: [EventID] = []
        var deduplicated: [EventID] = []
        for event in incoming {
            if seen.insert(event.eventID).inserted {
                events.append(event)
                appended.append(event.eventID)
            } else {
                deduplicated.append(event.eventID)
            }
        }
        return AppendResult(appendedEventIDs: appended, deduplicatedEventIDs: deduplicated)
    }

    func events(forRun runID: RunID, after cursor: EventID?, limit: Int) async throws -> [ExecutionEvent] {
        let ordered = events
            .filter { $0.runID == runID }
            .sorted { $0.eventID.rawValue < $1.eventID.rawValue }
        let sliced = cursor.map { cursor in
            ordered.drop { $0.eventID.rawValue <= cursor.rawValue }
        } ?? ordered[...]
        return Array(sliced.prefix(limit))
    }

    func projection(forSession sessionID: SessionID) async throws -> SessionProjection {
        throw ArtifactStoreError.notFound(ContentDigest(hashing: Data()))
    }

    func allPayloads() -> [ExecutionEvent.Payload] {
        events
            .sorted { $0.eventID.rawValue < $1.eventID.rawValue }
            .map(\.payload)
    }

    func allEvents() -> [ExecutionEvent] {
        events.sorted { $0.eventID.rawValue < $1.eventID.rawValue }
    }
}

/// 内存 `FilesystemPort`。只实现 skill 与文件工具用到的路径，
/// 其余抛错——假件不该替被测代码猜测语义。
actor MemoryFilesystem: FilesystemPort {
    private var files: [String: Data] = [:]
    private let artifacts: MemoryArtifactStore

    init(artifacts: MemoryArtifactStore) {
        self.artifacts = artifacts
    }

    func seed(_ path: GuestPath, contents: String) {
        files[path.absolutePath] = Data(contents.utf8)
    }

    func resolve(_ path: GuestPath, for access: MountAccess) async throws -> ResolvedResource {
        ResolvedResource(
            guestPath: path,
            availability: files[path.absolutePath] == nil ? .missing : .available,
            access: access,
            isDirectory: false
        )
    }

    func mount(_ request: MountRequest) async throws -> MountSnapshot {
        throw ArtifactStoreError.notFound(ContentDigest(hashing: Data()))
    }

    func unmount(mountID: MountID) async throws {}

    func changeSet(for space: GuestPath.Space, since baseline: ContentDigest?) async throws -> FileChangeSet {
        FileChangeSet(treeDigest: ContentDigest(hashing: Data("tree".utf8)), entries: [])
    }

    func store(contentsOf path: GuestPath) async throws -> ContentDigest {
        guard let data = files[path.absolutePath] else {
            throw ArtifactStoreError.notFound(ContentDigest(hashing: Data()))
        }
        return try await artifacts.put(
            data,
            metadata: ArtifactMetadata(
                byteCount: data.count,
                mimeType: "text/plain; charset=utf-8",
                logicalName: path.absolutePath,
                origin: .workspaceFile,
                sensitivity: .normal,
                syncPolicy: .p2
            )
        )
    }

    func writeAtomically(_ data: Data, to path: GuestPath) async throws -> ContentDigest {
        files[path.absolutePath] = data
        return try await artifacts.put(
            data,
            metadata: ArtifactMetadata(
                byteCount: data.count,
                mimeType: "text/plain; charset=utf-8",
                logicalName: path.absolutePath,
                origin: .workspaceFile,
                sensitivity: .normal,
                syncPolicy: .p2
            )
        )
    }
}

/// 全放行 gate。仅测试用——生产装配用 `DefaultPermissionGate`，
/// 后者对未接入授权界面的调用一律拒绝。
/// 空能力表。装配测试只需要 `AgentCore` 能构造出来，不验原生能力本身。
struct EmptyCapabilities: HostCapabilityPort {
    func availableCapabilities() async -> [HostCapabilityManifest] { [] }

    func invoke(
        _ invocation: HostCapabilityInvocation,
        grants: PermissionGrantSnapshot
    ) async throws -> HostCapabilityResult {
        throw ArtifactStoreError.notFound(ContentDigest(hashing: Data()))
    }
}

struct AllowAllGate: PermissionGate {
    func decide(_ call: ToolCall, spec: ToolSpec, context: ToolContext) async -> PermissionDecision {
        .granted(PermissionGrantSnapshot(
            grantID: PermissionGrantID("grant-test"),
            allowedCapabilities: [spec.name]
        ))
    }
}

struct DenyAllGate: PermissionGate {
    func decide(_ call: ToolCall, spec: ToolSpec, context: ToolContext) async -> PermissionDecision {
        .denied(reason: "测试拒绝")
    }
}
