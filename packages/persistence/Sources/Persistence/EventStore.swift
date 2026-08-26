import Domain
import Foundation
import SitationFoundation

/// 事件仓储。`system-architecture.md` §6.2 规定的写入顺序为
/// 本地事务 -> append event -> 更新 projection -> 入 outbox -> 立即渲染，
/// 同步层绝不位于 UI 写入的同步调用链上。
///
/// 实现（SQLite）在 Phase 1 落地；此处先冻结接口形状，让 AgentCore 与 UI 可以并行开发。
public protocol EventStore: Sendable {
    /// append-only 且按 eventID 幂等。重复 append 同一 eventID 不产生第二条记录，
    /// 这是重复 push/pull 不产生重复事件的前提（Phase 3 Gate）。
    func append(_ events: [ExecutionEvent]) async throws -> AppendResult

    func events(forRun runID: RunID, after cursor: EventID?, limit: Int) async throws -> [ExecutionEvent]

    /// 供 UI 使用的 projection，不让视图层自行折叠事件流。
    func projection(forSession sessionID: SessionID) async throws -> SessionProjection
}

public struct AppendResult: Hashable, Sendable {
    public let appendedEventIDs: [EventID]
    /// 因 eventID 已存在而被忽略的事件，用于诊断同步幂等性。
    public let deduplicatedEventIDs: [EventID]

    public init(appendedEventIDs: [EventID], deduplicatedEventIDs: [EventID]) {
        self.appendedEventIDs = appendedEventIDs
        self.deduplicatedEventIDs = deduplicatedEventIDs
    }
}

public struct SessionProjection: Hashable, Sendable {
    public let session: Session
    public let runs: [Run]
    public let latestCheckpoint: Checkpoint?

    public init(session: Session, runs: [Run], latestCheckpoint: Checkpoint?) {
        self.session = session
        self.runs = runs
        self.latestCheckpoint = latestCheckpoint
    }
}

/// 同步 outbox。UI 写入只负责入队，推送在后台进行。
public protocol SyncOutbox: Sendable {
    func enqueue(_ entries: [OutboxEntry]) async throws
    func pending(limit: Int) async throws -> [OutboxEntry]
    func acknowledge(_ entryIDs: [String]) async throws
}

public struct OutboxEntry: Hashable, Sendable, Codable, Identifiable {
    public let entryID: String
    public let priority: ArtifactMetadataPriority
    public let payload: Payload
    public let enqueuedAt: Date

    public var id: String { entryID }

    public init(entryID: String, priority: ArtifactMetadataPriority, payload: Payload, enqueuedAt: Date) {
        self.entryID = entryID
        self.priority = priority
        self.payload = payload
        self.enqueuedAt = enqueuedAt
    }

    public enum Payload: Hashable, Sendable, Codable {
        /// 高频 stdout chunk 不一条一个云端 record，本地累积成不可变 event page 再上传。
        case eventPage(runID: RunID, pageIndex: Int)
        case sessionHead(SessionID)
        case object(ContentDigest)
        case checkpoint(CheckpointID)
        case tombstone(entityID: String)
    }
}

/// 对应 `execution-sync-and-replay.md` §7.4 的优先级分层。
public enum ArtifactMetadataPriority: String, Hashable, Sendable, Codable, Comparable {
    case p0, p1, p2, p3

    public static func < (lhs: Self, rhs: Self) -> Bool {
        let order: [Self] = [.p0, .p1, .p2, .p3]
        return order.firstIndex(of: lhs)! < order.firstIndex(of: rhs)!
    }
}
