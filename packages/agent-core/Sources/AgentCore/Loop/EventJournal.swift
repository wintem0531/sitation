import Domain
import Foundation
import Persistence
import RuntimeContracts
import SitationFoundation

/// 事件写入的唯一出口。
///
/// 顺序固定为 **脱敏 → 存对象拿 digest → append 事件**。把这条顺序封在一个类型里
/// 而不是让每个调用点各写一遍，是因为"事件 payload 只放 digest、明文先经
/// `SecretRedactor`"这两条不变式，只要有第二个写入路径就必然被绕过一次。
///
/// 这里不推进 phase：phase 由 `LoopState.rebuild(from:)` 从事件流导出，
/// 若 journal 也维护一份内存 phase，两者就会漂移。
public actor EventJournal {
    private let artifacts: any ArtifactStore
    private let events: any EventStore
    private let redactor: SecretRedactor
    private let runID: RunID
    private let deviceID: DeviceID
    private let now: @Sendable () -> Date
    /// 上一条事件的 ID，用于保证同毫秒内 append 的事件仍严格有序。
    private var lastEventID: EventID?

    public init(
        artifacts: any ArtifactStore,
        events: any EventStore,
        redactor: SecretRedactor,
        runID: RunID,
        deviceID: DeviceID,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.artifacts = artifacts
        self.events = events
        self.redactor = redactor
        self.runID = runID
        self.deviceID = deviceID
        self.now = now
    }

    /// 存入文本 payload。脱敏在进内容寻址存储**之前**发生：对象一旦按 hash 落盘
    /// 就会被复用和同步，事后清理追不回来。
    public func store(
        text: String,
        origin: ArtifactMetadata.Origin,
        logicalName: String? = nil
    ) async throws -> ContentDigest {
        let redacted = redactor.redact(text)
        let data = Data(redacted.utf8)
        return try await artifacts.put(
            data,
            metadata: ArtifactMetadata(
                byteCount: data.count,
                mimeType: "text/plain; charset=utf-8",
                logicalName: logicalName,
                origin: origin,
                sensitivity: redacted == text ? .normal : .containsRedactions,
                syncPolicy: .p2
            )
        )
    }

    public func store(
        data: Data,
        mimeType: String,
        origin: ArtifactMetadata.Origin,
        logicalName: String? = nil
    ) async throws -> ContentDigest {
        let redacted = redactor.redact(data)
        return try await artifacts.put(
            redacted,
            metadata: ArtifactMetadata(
                byteCount: redacted.count,
                mimeType: mimeType,
                logicalName: logicalName,
                origin: origin,
                sensitivity: redacted == data ? .normal : .containsRedactions,
                syncPolicy: .p2
            )
        )
    }

    /// append 一条事件。eventID 严格单调递增，因此按 ID 排序即还原 append 顺序，
    /// 恢复时不必依赖 `recordedAt`（跨设备时钟不可靠）。
    ///
    /// 单调性由本 actor 维持而非全局状态：journal 是本 run 事件写入的唯一出口，
    /// 而跨设备并发写本就是两条独立分支，靠 eventID 去重合并，不靠全序。
    @discardableResult
    public func append(_ payload: ExecutionEvent.Payload) async throws -> ExecutionEvent {
        // ID 分配与 lastEventID 更新之间不得有 await：actor 可重入，
        // 若等到 store 写完再记账，并发的第二次 append 会拿到重复 ID。
        let eventID = EventID.generate(after: lastEventID, now: now())
        lastEventID = eventID
        let event = ExecutionEvent(
            eventID: eventID,
            runID: runID,
            recordedAt: now(),
            deviceID: deviceID,
            payload: payload
        )
        _ = try await events.append([event])
        return event
    }

    /// 取回对象的文本形态。工具结果要回灌进 transcript 给模型看，
    /// 而事件里只有 digest，所以取回这一步必须存在。取回的是**已脱敏**的内容——
    /// 存入时脱敏是不可逆的，模型看到的与事件流里记录的因此完全一致。
    public func text(of digest: ContentDigest) async throws -> String {
        let data = try await artifacts.get(digest)
        return String(data: data, encoding: .utf8) ?? ""
    }

    public func currentState() async throws -> LoopState {
        let all = try await events.events(forRun: runID, after: nil, limit: .max)
        return LoopState.rebuild(from: all, runID: runID)
    }
}
