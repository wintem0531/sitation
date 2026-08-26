import Domain
import Foundation
import SitationFoundation

/// loop 所处阶段。
///
/// `.recoverable` 不是失败：它表示"这一支停在一个可诊断的位置"，例如缺包组、
/// 权限被拒、provider 不可用、或恢复时发现悬挂 step。文档口径是"可恢复优先于
/// 绝对确定性重放"，所以停下来让用户看见缺什么，比自动重试或静默失败都更正确。
public enum LoopPhase: Hashable, Sendable {
    case preparing
    case requestingModel(attempt: Int)
    case streaming(requestID: String)
    case awaitingPermission(stepID: StepID)
    case executingTools(pending: [StepID])
    case compacting(through: EventID)
    case completed
    case recoverable(reason: String)
    case cancelled
}

/// transcript 条目。内容一律以 digest 引用，不内联文本——
/// 这样 `LoopState` 本身可以安全落盘或进日志。
public struct TranscriptEntry: Hashable, Sendable {
    public let role: Role
    public let contentObject: ContentDigest
    /// 仅 tool 角色有值，用于把结果配回提议它的那次调用。
    public let stepID: StepID?

    public init(role: Role, contentObject: ContentDigest, stepID: StepID? = nil) {
        self.role = role
        self.contentObject = contentObject
        self.stepID = stepID
    }

    public enum Role: String, Hashable, Sendable, Codable {
        case user, assistant, tool
    }
}

/// loop 状态是 **projection**，不是可变对象。
///
/// step boundary 协议要求 macOS 与 iOS 共用同一套崩溃恢复，因此状态不能只活在
/// 内存里：任何时刻都必须能只凭事件流重建。`rebuild(from:)` 是这条性质的实现，
/// 也是恢复路径的唯一入口。
public struct LoopState: Hashable, Sendable {
    public let runID: RunID
    public let phase: LoopPhase
    public let lastEventID: EventID?
    public let transcript: [TranscriptEntry]
    public let usage: TokenUsage?

    public init(
        runID: RunID,
        phase: LoopPhase,
        lastEventID: EventID? = nil,
        transcript: [TranscriptEntry] = [],
        usage: TokenUsage? = nil
    ) {
        self.runID = runID
        self.phase = phase
        self.lastEventID = lastEventID
        self.transcript = transcript
        self.usage = usage
    }

    /// 从事件流重建。事件按 eventID（ULID，可排序）天然有序，所以这里先排序再折叠，
    /// 不假设调用方给的顺序。
    ///
    /// 悬挂判定：`toolCallStarted` 出现而 `toolCallCompleted`/`toolCallFailed` 未出现的
    /// step，一律进 `.recoverable` 而**不是**重跑。重跑等于重复一次已经产生过副作用的
    /// 命令——事件流无法证明它没跑完，只能证明没记录收尾。
    public static func rebuild(from events: [ExecutionEvent], runID: RunID) -> LoopState {
        let ordered = events.sorted { $0.eventID.rawValue < $1.eventID.rawValue }
        var transcript: [TranscriptEntry] = []
        var startedSteps: [StepID] = []
        var settledSteps: Set<StepID> = []
        var usage: TokenUsage?
        var terminal: LoopPhase?
        var awaitingPermission: StepID?
        var streamingRequest: String?

        for event in ordered {
            switch event.payload {
            case let .userMessageAdded(_, contentObject):
                transcript.append(.init(role: .user, contentObject: contentObject))

            case let .modelRequestStarted(requestID, _):
                streamingRequest = requestID

            case let .modelResponseCompleted(_, responseObject, responseUsage):
                transcript.append(.init(role: .assistant, contentObject: responseObject))
                streamingRequest = nil
                if let responseUsage { usage = responseUsage }

            case let .toolCallProposed(stepID, _, _):
                awaitingPermission = stepID

            case let .permissionGranted(stepID, _):
                if awaitingPermission == stepID { awaitingPermission = nil }

            case let .permissionDenied(stepID, reason):
                if awaitingPermission == stepID { awaitingPermission = nil }
                settledSteps.insert(stepID)
                terminal = .recoverable(reason: "权限被拒：\(reason)")

            case let .toolCallStarted(stepID):
                startedSteps.append(stepID)

            case let .toolCallCompleted(stepID, resultObject):
                settledSteps.insert(stepID)
                transcript.append(.init(role: .tool, contentObject: resultObject, stepID: stepID))

            case let .toolCallFailed(stepID, reason):
                settledSteps.insert(stepID)
                terminal = .recoverable(reason: "工具失败：\(reason)")

            case let .contextCompacted(_, summaryObject):
                // 压缩后的 transcript 以 summary 起头；被压缩的原事件仍留在流里可审计。
                transcript = [.init(role: .assistant, contentObject: summaryObject)]

            case let .contextBudgetExceeded(required, limit):
                terminal = .recoverable(reason: "上下文超限：需要 \(required) 超过 \(limit)")

            case let .packageGroupMissing(id, requiredVersion):
                terminal = .recoverable(reason: "缺少包组 \(id)@\(requiredVersion)")

            case let .runFailed(reason):
                terminal = .recoverable(reason: reason)

            case let .runPaused(reason):
                terminal = .recoverable(reason: reason)

            case .runCompleted:
                terminal = .completed

            case .runCreated, .environmentResolved, .providerFallback,
                 .commandStarted, .stdoutChunk, .stderrChunk,
                 .fileDeltaRecorded, .fileConflictDetected, .commandExited,
                 .checkpointCreated, .runResumed:
                continue
            }
        }

        let dangling = startedSteps.filter { !settledSteps.contains($0) }
        let phase: LoopPhase = if let terminal, dangling.isEmpty {
            terminal
        } else if let first = dangling.first {
            .recoverable(reason: "step \(first.rawValue) 已开始但无收尾事件，需人工确认是否已产生副作用")
        } else if let stepID = awaitingPermission {
            .awaitingPermission(stepID: stepID)
        } else if let requestID = streamingRequest {
            .streaming(requestID: requestID)
        } else if ordered.isEmpty {
            .preparing
        } else {
            .requestingModel(attempt: 1)
        }

        return LoopState(
            runID: runID,
            phase: phase,
            lastEventID: ordered.last?.eventID,
            transcript: transcript,
            usage: usage
        )
    }
}
