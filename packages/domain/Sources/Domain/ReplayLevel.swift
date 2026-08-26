import Foundation

/// 可重放等级（`execution-sync-and-replay.md` §5）。
/// 文档明确"可恢复优先于绝对确定性重放"，R4 必须实测验证，不能因用了 lockfile 就宣称成立。
public enum ReplayLevel: String, Hashable, Sendable, Codable, CaseIterable {
    /// 仅审计：可查看输入、动作、输出。
    case r0
    /// 可恢复：能从文件 checkpoint 分支继续。大多数 Agent 工作处于此级。
    case r1
    /// 尽力重放：固定环境重新执行，允许输出差异。
    case r2
    /// 受控重放：固定输入、时钟/随机源与网络策略，验证输出 hash。
    case r3
    /// 可复现构建：纯化 derivation，多机输出应一致。
    case r4
}

/// 三种继续语义（§4）。UI 必须明确区分，不能只放一个含糊的"重放"按钮。
public enum ContinuationMode: String, Hashable, Sendable, Codable, CaseIterable {
    /// 不执行命令，只恢复消息、事件、日志与已同步产物。
    case inspect
    /// 物化最近可用 checkpoint 并创建新 branch。跨设备继续的默认方式。
    case resume
    /// 按原事件顺序重新执行。默认禁用有副作用的 host capability。
    case replay
}

/// replay 的执行策略。默认值刻意保守：禁网、不重复外部副作用。
public struct ReplayPolicy: Hashable, Sendable, Codable {
    public let networkMode: NetworkMode
    public let clockMode: SourceMode
    public let randomMode: SourceMode
    /// 为 false 时跳过 `hasExternalSideEffects` 的能力，只记录跳过原因。
    public let allowExternalSideEffects: Bool

    public init(
        networkMode: NetworkMode = .denied,
        clockMode: SourceMode = .real,
        randomMode: SourceMode = .real,
        allowExternalSideEffects: Bool = false
    ) {
        self.networkMode = networkMode
        self.clockMode = clockMode
        self.randomMode = randomMode
        self.allowExternalSideEffects = allowExternalSideEffects
    }

    public enum NetworkMode: String, Hashable, Sendable, Codable {
        case denied
        case replayRecorded = "replay-recorded"
        case live
    }

    public enum SourceMode: String, Hashable, Sendable, Codable {
        case real
        case pinned
    }
}
