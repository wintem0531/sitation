import Foundation
import RuntimeContracts
import SitationFoundation

/// L3 事件（`execution-sync-and-replay.md` §3.4）。
///
/// 三条不可动摇的性质：append-only、以 eventID 去重、不做 last-write-wins。
/// 修正只能通过追加新事件表达，进入同步层后不原地改写。因此本类型没有任何 var。
public struct ExecutionEvent: Hashable, Sendable, Codable, Identifiable {
    public let eventID: EventID
    public let runID: RunID
    public let recordedAt: Date
    /// 产生该事件的设备，供跨设备分支诊断使用。
    public let deviceID: DeviceID
    public let payload: Payload

    public var id: EventID { eventID }

    public init(eventID: EventID, runID: RunID, recordedAt: Date, deviceID: DeviceID, payload: Payload) {
        self.eventID = eventID
        self.runID = runID
        self.recordedAt = recordedAt
        self.deviceID = deviceID
        self.payload = payload
    }

    /// 事件种类与文档 §3.4 的清单一一对应，另加 ADR 0001 §4.3 要求的
    /// `packageGroupMissing`，使缺包在时间线中可诊断而非静默失败。
    public enum Payload: Hashable, Sendable, Codable {
        case runCreated(sessionID: SessionID, parentCheckpoint: CheckpointID?)
        case environmentResolved(environmentDigest: ContentDigest, runtimeDigest: ContentDigest)
        case packageGroupMissing(id: String, requiredVersion: String)
        case userMessageAdded(messageID: String, contentObject: ContentDigest)
        case modelRequestStarted(requestID: String, promptObject: ContentDigest)
        case modelResponseCompleted(requestID: String, responseObject: ContentDigest, usage: TokenUsage?)
        case toolCallProposed(stepID: StepID, toolName: String, argumentsObject: ContentDigest)
        case permissionGranted(stepID: StepID, grantDigest: ContentDigest)
        case permissionDenied(stepID: StepID, reason: String)
        case toolCallStarted(stepID: StepID)
        case commandStarted(stepID: StepID, commandID: CommandID, manifestDigest: ContentDigest)
        case stdoutChunk(commandID: CommandID, chunkObject: ContentDigest, byteRange: ByteRange)
        case stderrChunk(commandID: CommandID, chunkObject: ContentDigest, byteRange: ByteRange)
        case fileDeltaRecorded(stepID: StepID, changeSetDigest: ContentDigest)
        case fileConflictDetected(path: GuestPath, localDigest: ContentDigest, remoteDigest: ContentDigest)
        case commandExited(commandID: CommandID, outcome: CommandOutcome)
        case checkpointCreated(checkpointID: CheckpointID, treeDigest: ContentDigest)
        case runPaused(reason: String)
        case runResumed(fromCheckpoint: CheckpointID?)
        case runCompleted
        case runFailed(reason: String)
    }
}

public struct ByteRange: Hashable, Sendable, Codable {
    public let offset: UInt64
    public let length: UInt64

    public init(offset: UInt64, length: UInt64) {
        self.offset = offset
        self.length = length
    }
}

public struct TokenUsage: Hashable, Sendable, Codable {
    public let inputTokens: Int
    public let outputTokens: Int
    public let cachedInputTokens: Int?

    public init(inputTokens: Int, outputTokens: Int, cachedInputTokens: Int? = nil) {
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.cachedInputTokens = cachedInputTokens
    }
}
