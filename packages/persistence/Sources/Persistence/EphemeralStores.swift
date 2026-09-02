import Domain
import Foundation
import RuntimeContracts
import SitationFoundation

/// 进程内事件仓储。**过渡实现**，SQLite 版在 Phase 1 落地。
///
/// 它满足 `EventStore` 的两条硬性语义——append-only、按 eventID 去重——但不落盘，
/// 因此进程结束即丢。这一点必须在 UI 上说清楚，不能让用户以为历史已经保存。
///
/// 换成 SQLite 时替换的只是这个类型：`AgentCore` 与 UI 都只看 `EventStore` 与
/// `EventStoreObserving` 两个协议。
public actor EphemeralEventStore: EventStoreObserving {
    /// 按 eventID 去重的索引。事件本体不可变，因此这里存值而非引用。
    private var byID: [EventID: ExecutionEvent] = [:]
    /// 追加顺序。eventID 由单调 ULID 生成，故排序即时间序；
    /// 但同步进来的事件可能乱序抵达，所以读取时按 eventID 排序而非依赖插入顺序。
    private var order: [EventID] = []
    private var observers: [UUID: AsyncStream<[ExecutionEvent]>.Continuation] = [:]

    public init() {}

    /// 新事件的观察流。UI 据此增量刷新，而不是轮询。
    ///
    /// 产出的是**批**而非单条：`append` 本身以批为单位，拆成单条会让"这一批同时生效"
    /// 这层信息丢失，UI 可能在半个批次上渲染出中间状态。
    public func changes() -> AsyncStream<[ExecutionEvent]> {
        AsyncStream { continuation in
            let id = UUID()
            observers[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeObserver(id) }
            }
        }
    }

    private func removeObserver(_ id: UUID) {
        observers[id] = nil
    }

    public func append(_ events: [ExecutionEvent]) async throws -> AppendResult {
        var appended: [EventID] = []
        var deduplicated: [EventID] = []
        var fresh: [ExecutionEvent] = []

        for event in events {
            if byID[event.eventID] != nil {
                // 重复 append 同一 eventID 不产生第二条记录，也不覆盖已有内容：
                // 不做 last-write-wins 是这一层的硬约束。
                deduplicated.append(event.eventID)
                continue
            }
            byID[event.eventID] = event
            order.append(event.eventID)
            appended.append(event.eventID)
            fresh.append(event)
        }

        if !fresh.isEmpty {
            for continuation in observers.values {
                continuation.yield(fresh)
            }
        }
        return AppendResult(appendedEventIDs: appended, deduplicatedEventIDs: deduplicated)
    }

    public func events(forRun runID: RunID, after cursor: EventID?, limit: Int) async throws -> [ExecutionEvent] {
        var matched = byID.values
            .filter { $0.runID == runID }
            .sorted { $0.eventID.rawValue < $1.eventID.rawValue }
        if let cursor {
            matched = matched.filter { $0.eventID.rawValue > cursor.rawValue }
        }
        return Array(matched.prefix(max(0, limit)))
    }

    /// 由事件流推导 projection。
    ///
    /// 标题不在这里定：事件里只有用户消息的 digest，取正文需要 `ArtifactStore`，
    /// 而事件仓储不该依赖对象存储。因此给一个稳定的占位标题，由上层用它拿到的
    /// 首条用户消息补一个更好的——这一分工与"UI 通过 projection 获得状态"不冲突，
    /// projection 负责结构，标题属于展示。
    public func projection(forSession sessionID: SessionID) async throws -> SessionProjection {
        let all = byID.values.sorted { $0.eventID.rawValue < $1.eventID.rawValue }

        var runs: [RunID: Run] = [:]
        var runOrder: [RunID] = []
        var latestCheckpoint: Checkpoint?
        var createdAt: Date?
        var updatedAt: Date?

        for event in all {
            if case let .runCreated(owner, parentCheckpoint) = event.payload {
                guard owner == sessionID else { continue }
                runOrder.append(event.runID)
                runs[event.runID] = Run(
                    runID: event.runID,
                    sessionID: sessionID,
                    branchName: "main",
                    parentCheckpointID: parentCheckpoint,
                    createdAt: event.recordedAt
                )
                createdAt = createdAt ?? event.recordedAt
                updatedAt = event.recordedAt
                continue
            }

            // 只处理属于本会话的 run。其他会话的事件同在一个 store 里，
            // 但不该影响这个 projection。
            guard let existing = runs[event.runID] else { continue }
            updatedAt = event.recordedAt

            switch event.payload {
            case let .environmentResolved(environmentDigest, runtimeDigest):
                runs[event.runID] = existing.with(
                    runtimeDigest: runtimeDigest,
                    environmentDigest: environmentDigest
                )
            case let .checkpointCreated(checkpointID, treeDigest):
                // `Checkpoint` 要求 environmentDigest，而 checkpointCreated 事件不带。
                // 取此前 environmentResolved 记下的值；没有则不构造——
                // 一个不知道环境的 checkpoint 本就不是可移植 checkpoint，
                // 编一个占位 digest 会让"portable"这个判断从此不可信。
                guard let environmentDigest = runs[event.runID]?.environmentDigest else { continue }
                latestCheckpoint = Checkpoint(
                    checkpointID: checkpointID,
                    runID: event.runID,
                    treeDigest: treeDigest,
                    environmentDigest: environmentDigest,
                    // 该 checkpoint 涵盖到这条事件为止的全部事件。
                    lastEventID: event.eventID,
                    portable: true,
                    createdByDevice: event.deviceID,
                    createdAt: event.recordedAt
                )
            default:
                if let state = Self.runState(for: event.payload) {
                    runs[event.runID] = existing.with(state: state)
                }
            }
        }

        let now = Date()
        let session = Session(
            sessionID: sessionID,
            title: "会话 \(sessionID.rawValue.suffix(6))",
            createdAt: createdAt ?? now,
            updatedAt: updatedAt ?? createdAt ?? now,
            headRunID: runOrder.last
        )
        return SessionProjection(
            session: session,
            runs: runOrder.compactMap { runs[$0] },
            latestCheckpoint: latestCheckpoint
        )
    }

    /// 只有这四类事件改变 run 状态；其余事件不动它。
    /// `runPaused` 映射到 `.paused` 而非 `.failed`：达到轮数上限、权限被拒
    /// 都是可恢复位置，报成失败会让用户以为不能续跑。
    private static func runState(for payload: ExecutionEvent.Payload) -> Run.State? {
        switch payload {
        case .runCompleted: .completed
        case .runFailed: .failed
        case .runPaused: .paused
        case .runResumed: .running
        default: nil
        }
    }
}

/// `Run` 全字段 `let`，projection 每次推进都要整体重建。
/// 这个 copy-with 只服务于本文件的重建循环，因此不放进 Domain 的公开 API。
private extension Run {
    func with(
        runtimeDigest: ContentDigest? = nil,
        environmentDigest: ContentDigest? = nil,
        state: State? = nil
    ) -> Run {
        Run(
            runID: runID,
            sessionID: sessionID,
            branchName: branchName,
            parentCheckpointID: parentCheckpointID,
            runtimeDigest: runtimeDigest ?? self.runtimeDigest,
            environmentDigest: environmentDigest ?? self.environmentDigest,
            state: state ?? self.state,
            createdAt: createdAt
        )
    }
}

/// 进程内内容寻址存储。**过渡实现**，与 `EphemeralEventStore` 同期被落盘版替换。
///
/// 内容寻址这一点不是过渡的：digest 由内容算出，相同内容只存一次，
/// 这与最终实现的语义完全一致。过渡的只是"存在内存里"。
public actor EphemeralArtifactStore: ArtifactStore {
    private var objects: [ContentDigest: Data] = [:]
    private var metadataByDigest: [ContentDigest: ArtifactMetadata] = [:]

    public init() {}

    public func put(_ data: Data, metadata: ArtifactMetadata) async throws -> ContentDigest {
        let digest = ContentDigest(hashing: data)
        // 相同内容重复 put 不覆盖已有元数据：先写的那份记录了它最初的来源，
        // 后写的往往是同一内容在别处被再次引用。
        if objects[digest] == nil {
            objects[digest] = data
            metadataByDigest[digest] = metadata
        }
        return digest
    }

    public func get(_ digest: ContentDigest) async throws -> Data {
        guard let data = objects[digest] else {
            throw ArtifactStoreError.objectMissing(digest)
        }
        return data
    }

    public func contains(_ digest: ContentDigest) async -> Bool {
        objects[digest] != nil
    }

    public func metadata(for digest: ContentDigest) async throws -> ArtifactMetadata {
        guard let metadata = metadataByDigest[digest] else {
            throw ArtifactStoreError.objectMissing(digest)
        }
        return metadata
    }

    public func missing(from digests: some Sequence<ContentDigest> & Sendable) async -> [ContentDigest] {
        digests.filter { objects[$0] == nil }
    }
}

public enum ArtifactStoreError: Error, Hashable, Sendable, LocalizedError {
    case objectMissing(ContentDigest)

    public var errorDescription: String? {
        switch self {
        case let .objectMissing(digest):
            "对象不在本机存储中：\(digest)"
        }
    }
}
