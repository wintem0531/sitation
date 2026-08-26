import Foundation
import RuntimeContracts
import SitationFoundation

/// L1 环境闭包（ADR 0001 §4.4、`execution-sync-and-replay.md` §3.2）。
///
/// 以包组为单位记录，不逐包记录：设备 B 只比对包组 digest 得到三态结论，
/// 不做逐包依赖求解。guest 架构已统一 aarch64，故不含 platform section。
public struct EnvironmentManifest: Hashable, Sendable, Codable {
    public let baseline: Baseline
    public let packageGroups: [PackageGroupReference]
    /// 语言级锁文件的 digest，例如 requirements.txt。
    public let languageLocks: [String: ContentDigest]
    public let configHashes: [String: ContentDigest]
    /// 只记录 slot 名，绝不记录 secret 值。
    public let envSlots: [SecretSlot]

    public init(
        baseline: Baseline,
        packageGroups: [PackageGroupReference] = [],
        languageLocks: [String: ContentDigest] = [:],
        configHashes: [String: ContentDigest] = [:],
        envSlots: [SecretSlot] = []
    ) {
        self.baseline = baseline
        self.packageGroups = packageGroups
        self.languageLocks = languageLocks
        self.configHashes = configHashes
        self.envSlots = envSlots
    }

    public struct Baseline: Hashable, Sendable, Codable {
        public let rootfsDigest: ContentDigest
        public let version: String

        public init(rootfsDigest: ContentDigest, version: String) {
            self.rootfsDigest = rootfsDigest
            self.version = version
        }
    }

    /// 解析闭包，得到每个包组的三态结论。缺失必须变成显式事件，
    /// 而不是让 Resume 静默失败（ADR 0001 §4.3）。
    public func resolve(against available: [PackageGroupReference]) -> ClosureResolution {
        let index = Dictionary(available.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var satisfied: [PackageGroupReference] = []
        var missing: [PackageGroupReference] = []
        var mismatched: [ClosureResolution.VersionMismatch] = []

        for required in packageGroups {
            guard let local = index[required.id] else {
                missing.append(required)
                continue
            }
            if local.digest == required.digest {
                satisfied.append(required)
            } else {
                mismatched.append(.init(id: required.id, required: required, available: local))
            }
        }
        return ClosureResolution(satisfied: satisfied, missing: missing, mismatched: mismatched)
    }
}

public struct ClosureResolution: Hashable, Sendable {
    public let satisfied: [PackageGroupReference]
    public let missing: [PackageGroupReference]
    public let mismatched: [VersionMismatch]

    public var canResume: Bool { missing.isEmpty && mismatched.isEmpty }

    public init(
        satisfied: [PackageGroupReference],
        missing: [PackageGroupReference],
        mismatched: [VersionMismatch]
    ) {
        self.satisfied = satisfied
        self.missing = missing
        self.mismatched = mismatched
    }

    public struct VersionMismatch: Hashable, Sendable {
        public let id: String
        public let required: PackageGroupReference
        public let available: PackageGroupReference

        public init(id: String, required: PackageGroupReference, available: PackageGroupReference) {
            self.id = id
            self.required = required
            self.available = available
        }
    }
}

/// L0 Runtime Descriptor（`execution-sync-and-replay.md` §3.1）。
/// 事件只引用 digest，基础 runtime 本体不经用户会话同步。
public struct RuntimeDescriptor: Hashable, Sendable, Codable {
    public let runtimeKind: String
    public let runtimeVersion: String
    public let guestPlatform: GuestPlatform
    public let baseImageDigest: ContentDigest
    public let filesystemSchema: Int
    public let capabilityManifestDigest: ContentDigest

    public init(
        runtimeKind: String,
        runtimeVersion: String,
        guestPlatform: GuestPlatform,
        baseImageDigest: ContentDigest,
        filesystemSchema: Int,
        capabilityManifestDigest: ContentDigest
    ) {
        self.runtimeKind = runtimeKind
        self.runtimeVersion = runtimeVersion
        self.guestPlatform = guestPlatform
        self.baseImageDigest = baseImageDigest
        self.filesystemSchema = filesystemSchema
        self.capabilityManifestDigest = capabilityManifestDigest
    }
}

/// L4 Checkpoint：workspace 文件树的 Merkle root，不是进程内存快照。
public struct Checkpoint: Hashable, Sendable, Codable, Identifiable {
    public let checkpointID: CheckpointID
    public let parentID: CheckpointID?
    public let runID: RunID
    public let treeDigest: ContentDigest
    public let environmentDigest: ContentDigest
    public let lastEventID: EventID
    /// 是否可在其他设备物化。VM overlay、page cache、PID、socket 不进入可移植 checkpoint。
    public let portable: Bool
    public let createdByDevice: DeviceID
    public let createdAt: Date

    public var id: CheckpointID { checkpointID }

    public init(
        checkpointID: CheckpointID,
        parentID: CheckpointID? = nil,
        runID: RunID,
        treeDigest: ContentDigest,
        environmentDigest: ContentDigest,
        lastEventID: EventID,
        portable: Bool,
        createdByDevice: DeviceID,
        createdAt: Date
    ) {
        self.checkpointID = checkpointID
        self.parentID = parentID
        self.runID = runID
        self.treeDigest = treeDigest
        self.environmentDigest = environmentDigest
        self.lastEventID = lastEventID
        self.portable = portable
        self.createdByDevice = createdByDevice
        self.createdAt = createdAt
    }
}
