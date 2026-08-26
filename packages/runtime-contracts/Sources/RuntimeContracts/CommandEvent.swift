import Foundation
import SitationFoundation

/// `execute` 产出的流式事件。stdout/stderr 分流（`system-architecture.md` §4.2），
/// 且必须能捕获 exit、取消与超时（Phase 0 Gate）。
public enum CommandEvent: Hashable, Sendable {
    case started(at: Date)
    case stdout(chunk: Data)
    case stderr(chunk: Data)
    /// 文件变更集由 `FilesystemPort` 计算后随流回传，供上层生成 FileDeltaRecorded。
    case fileDelta(digest: ContentDigest)
    case exited(outcome: CommandOutcome)
}

/// 终止原因必须可区分。`product-requirements.md` §6 把"取消后残留前台任务"
/// 与"运行事件缺少退出状态"都列为指标，因此不能用单一 exitCode 表达全部情况。
public enum CommandOutcome: Hashable, Sendable, Codable {
    case exit(code: Int32)
    case signal(number: Int32)
    case timedOut(after: Duration)
    case cancelled
}

public struct RuntimeHealth: Hashable, Sendable, Codable {
    public enum State: String, Hashable, Sendable, Codable {
        case notBooted = "not-booted"
        case ready
        case degraded
        case failed
    }

    public let state: State
    public let bootedAt: Date?
    public let runningCommandCount: Int
    public let diagnostics: [String]

    public init(state: State, bootedAt: Date?, runningCommandCount: Int, diagnostics: [String] = []) {
        self.state = state
        self.bootedAt = bootedAt
        self.runningCommandCount = runningCommandCount
        self.diagnostics = diagnostics
    }
}

public enum ResetPolicy: String, Hashable, Sendable, Codable {
    /// 结束进程但保留可写工作区。
    case processesOnly = "processes-only"
    /// 丢弃可写 overlay，回到 base + 包组状态。Phase 2 Gate 要求此后仍可从闭包恢复。
    case discardWritableLayer = "discard-writable-layer"
}

public struct ResetOutcome: Hashable, Sendable, Codable {
    public let policy: ResetPolicy
    public let terminatedCommandIDs: [CommandID]
    public let completedAt: Date

    public init(policy: ResetPolicy, terminatedCommandIDs: [CommandID], completedAt: Date) {
        self.policy = policy
        self.terminatedCommandIDs = terminatedCommandIDs
        self.completedAt = completedAt
    }
}

/// runtime 错误必须是结构化的，让 UI 能区分"缺包组"与"启动失败"等状态
/// （ADR 0001 §4.3 要求 `PackageGroupMissing` 在 UI 可诊断）。
public enum RuntimeError: Error, Hashable, Sendable {
    case notBooted
    case bootFailed(reason: String)
    case packageGroupMissing(id: String, requiredVersion: String)
    case packageGroupVersionMismatch(id: String, required: String, available: String)
    case capabilityUnavailable(name: String)
    case permissionDenied(capability: String)
    case pathOutsideGrantedSpace(GuestPath)
    case resourceBudgetExceeded(detail: String)
    case unsupportedPayload(detail: String)
}
