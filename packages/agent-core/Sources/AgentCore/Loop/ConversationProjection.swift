import Domain
import Foundation
import RuntimeContracts
import SitationFoundation

/// 时间线上的一项。
///
/// 与 `LoopState.transcript` 是两种投影，用途不同，不能互相替代：
/// - `transcript` 服务**模型**，条目只有角色与 digest，compact 后前段真的消失
///   （因为那正是下一轮要发出去的内容）；
/// - 本类型服务**用户**，要显示工具名、权限被拒的理由、命令输出与失败原因，
///   且 compact 只插入一条提示、不抹掉已发生的事——界面上的历史不该因为
///   模型上下文被压缩而凭空少掉几轮。
public enum ConversationItem: Identifiable, Hashable, Sendable {
    case userMessage(UserMessageItem)
    case assistantMessage(AssistantMessageItem)
    case step(StepItem)
    case notice(NoticeItem)

    public var id: String {
        switch self {
        case let .userMessage(item): "user:\(item.id)"
        case let .assistantMessage(item): "assistant:\(item.id)"
        case let .step(item): "step:\(item.id)"
        case let .notice(item): "notice:\(item.id)"
        }
    }

    public var recordedAt: Date {
        switch self {
        case let .userMessage(item): item.recordedAt
        case let .assistantMessage(item): item.recordedAt
        case let .step(item): item.recordedAt
        case let .notice(item): item.recordedAt
        }
    }
}

/// 已解析的文本内容。
///
/// `isResolved == false` 表示对象在本机取不到（未同步、已清理、或存储出错）。
/// 用显式标记而不是空串：空串会被渲染成"模型什么都没说"，而实际是"这段内容取不到"，
/// 这两件事在界面上必须能区分开。
public struct ItemText: Hashable, Sendable {
    public let value: String
    public let isResolved: Bool

    public init(value: String, isResolved: Bool) {
        self.value = value
        self.isResolved = isResolved
    }

    public static let unavailable = ItemText(value: "（内容对象在本机不可用）", isResolved: false)
}

public struct UserMessageItem: Identifiable, Hashable, Sendable {
    public let id: String
    public let text: ItemText
    public let recordedAt: Date
}

public struct AssistantMessageItem: Identifiable, Hashable, Sendable {
    public let id: String
    /// 与产生它的 `modelRequestStarted` 对应。UI 据此判断"流式文本已经变成正式消息"，
    /// 可以停止显示临时的增量文本了。
    public let requestID: String
    public let text: ItemText
    public let usage: TokenUsage?
    public let recordedAt: Date
}

/// 一个 step 的完整生命周期。
public struct StepItem: Identifiable, Hashable, Sendable {
    public enum State: Hashable, Sendable {
        /// 已提议，尚未过 gate。
        case proposed
        case permissionDenied(reason: String)
        case running
        case completed
        case failed(reason: String)
    }

    public let id: String
    public let stepID: StepID
    public let toolName: String
    public let arguments: ItemText
    public var state: State
    /// 工具结果。失败时为 nil，理由在 `state` 里。
    public var result: ItemText?
    /// 该 step 执行命令时的合并输出。stdout/stderr 按事件顺序拼接——
    /// 分成两栏会让交错的因果关系（哪条错误紧跟哪条输出）在界面上丢失。
    public var output: String
    public var exitStatus: String?
    public let recordedAt: Date
}

public struct NoticeItem: Identifiable, Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        /// 提示性的，不代表出错：上下文被压缩、provider 降级。
        case informational
        /// 这一支停在这里了，需要用户看见。
        case blocking
    }

    public let id: String
    public let kind: Kind
    public let text: String
    public let recordedAt: Date
}

/// 会话时间线。
public struct ConversationProjection: Hashable, Sendable {
    public let runID: RunID
    public let items: [ConversationItem]
    /// 与 `LoopState.rebuild` 同源的阶段判定。不在这里重算一遍：
    /// 悬挂 step 的判据只应有一处实现，两处必然漂移。
    public let phase: LoopPhase
    public let usage: TokenUsage?
    public let lastEventID: EventID?

    public init(
        runID: RunID,
        items: [ConversationItem],
        phase: LoopPhase,
        usage: TokenUsage?,
        lastEventID: EventID?
    ) {
        self.runID = runID
        self.items = items
        self.phase = phase
        self.usage = usage
        self.lastEventID = lastEventID
    }

    public static func empty(runID: RunID) -> ConversationProjection {
        ConversationProjection(runID: runID, items: [], phase: .preparing, usage: nil, lastEventID: nil)
    }

    /// 标题取首条用户消息的首行。
    ///
    /// 不落库成 `Session.title`：那需要一次写入决定，而首条消息本就在事件流里，
    /// 派生比存储少一处可能不一致的状态。真正的用户命名日后作为新事件表达。
    public var derivedTitle: String? {
        for item in items {
            guard case let .userMessage(message) = item, message.text.isResolved else { continue }
            let firstLine = message.text.value
                .components(separatedBy: .newlines)
                .first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty })
            guard let firstLine else { continue }
            return String(firstLine.prefix(40))
        }
        return nil
    }
}
