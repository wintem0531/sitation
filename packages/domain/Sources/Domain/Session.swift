import Foundation
import RuntimeContracts
import SitationFoundation

/// 会话。projection 结果，由事件流推导而来，不作为独立真相源被随意改写。
public struct Session: Hashable, Sendable, Codable, Identifiable {
    public let sessionID: SessionID
    public let title: String
    public let createdAt: Date
    public let updatedAt: Date
    /// 当前活跃 run。跨设备离线继续会形成多个 branch，head 指向本设备视角的最新一支。
    public let headRunID: RunID?
    public let state: State
    public let tombstone: Tombstone?

    public var id: SessionID { sessionID }

    public init(
        sessionID: SessionID,
        title: String,
        createdAt: Date,
        updatedAt: Date,
        headRunID: RunID? = nil,
        state: State = .active,
        tombstone: Tombstone? = nil
    ) {
        self.sessionID = sessionID
        self.title = title
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.headRunID = headRunID
        self.state = state
        self.tombstone = tombstone
    }

    public enum State: String, Hashable, Sendable, Codable {
        case active, archived
    }
}

/// 删除用 tombstone + 保留期，避免离线设备复活已删除数据
/// （`system-architecture.md` §8、`execution-sync-and-replay.md` §7.5）。
public struct Tombstone: Hashable, Sendable, Codable {
    public let deletedAt: Date
    public let retainUntil: Date
    public let deletedByDevice: DeviceID

    public init(deletedAt: Date, retainUntil: Date, deletedByDevice: DeviceID) {
        self.deletedAt = deletedAt
        self.retainUntil = retainUntil
        self.deletedByDevice = deletedByDevice
    }
}

/// 一次运行。同一 head 被两台设备继续时形成两个 branch，而不是互相覆盖。
public struct Run: Hashable, Sendable, Codable, Identifiable {
    public let runID: RunID
    public let sessionID: SessionID
    public let branchName: String
    public let parentCheckpointID: CheckpointID?
    public let runtimeDigest: ContentDigest?
    public let environmentDigest: ContentDigest?
    public let state: State
    public let createdAt: Date

    public var id: RunID { runID }

    public init(
        runID: RunID,
        sessionID: SessionID,
        branchName: String,
        parentCheckpointID: CheckpointID? = nil,
        runtimeDigest: ContentDigest? = nil,
        environmentDigest: ContentDigest? = nil,
        state: State = .running,
        createdAt: Date
    ) {
        self.runID = runID
        self.sessionID = sessionID
        self.branchName = branchName
        self.parentCheckpointID = parentCheckpointID
        self.runtimeDigest = runtimeDigest
        self.environmentDigest = environmentDigest
        self.state = state
        self.createdAt = createdAt
    }

    public enum State: String, Hashable, Sendable, Codable {
        case running, paused, completed, failed
    }
}
