import Domain
import Foundation
import SitationFoundation

/// 一次模型请求。prompt 以 transcript + 工具声明的结构形式给出，
/// 由 provider 实现翻译成各家 wire format——上层不拼字符串模板。
public struct ModelRequest: Sendable {
    public let requestID: String
    /// 已解析的 transcript。内容以明文出现是因为要发给 provider；
    /// 落盘前必经 `EventJournal.store` 脱敏，两条路径不共用。
    public let messages: [ModelMessage]
    public let tools: [ToolSpec]
    /// skill 的渐进披露：常驻部分只有 name + description。
    public let systemPrompt: String

    public init(requestID: String, messages: [ModelMessage], tools: [ToolSpec], systemPrompt: String) {
        self.requestID = requestID
        self.messages = messages
        self.tools = tools
        self.systemPrompt = systemPrompt
    }
}

public struct ModelMessage: Hashable, Sendable {
    public let role: TranscriptEntry.Role
    public let text: String
    /// 仅 tool 角色有值，用于把结果配回提议它的那次调用。
    public let stepID: StepID?
    /// 仅 assistant 角色有值：本轮提议了哪些工具调用。
    ///
    /// 必须留在消息里，而不是只由 loop 内部临时持有。多数 provider 的 wire format
    /// 要求工具结果显式引用提议它的那次调用（Anthropic 的 `tool_result.tool_use_id`、
    /// OpenAI 的 `tool_call_id`），若 transcript 只记"assistant 说了什么"和"tool 返回了
    /// 什么"，provider 就无法重建这条引用关系，只能靠调用顺序猜——而顺序在有并行调用或
    /// 中途中断时并不可靠。
    public let toolCalls: [ToolCall]

    public init(
        role: TranscriptEntry.Role,
        text: String,
        stepID: StepID? = nil,
        toolCalls: [ToolCall] = []
    ) {
        self.role = role
        self.text = text
        self.stepID = stepID
        self.toolCalls = toolCalls
    }
}

/// 流式事件。形状照抄 `RuntimePort.execute` 的 `AsyncThrowingStream`，
/// 不引入第二套流式风格——两处都是"边到边处理、以终态事件收尾"。
public enum ModelStreamEvent: Sendable {
    case textDelta(String)
    /// 工具提议在流中一次性给全，不做增量拼装：
    /// 参数 JSON 只有完整才有意义，半截 JSON 无法交给工具。
    case toolCallProposed(toolName: String, argumentsJSON: Data)
    case completed(ModelCompletion)
}

public struct ModelCompletion: Hashable, Sendable {
    public let stopReason: StopReason
    /// 复用 `Domain` 里已有的 `TokenUsage`，不另立一套计数类型。
    public let usage: TokenUsage?

    public init(stopReason: StopReason, usage: TokenUsage?) {
        self.stopReason = stopReason
        self.usage = usage
    }

    public enum StopReason: String, Hashable, Sendable, Codable {
        case endTurn = "end-turn"
        case toolUse = "tool-use"
        case maxTokens = "max-tokens"
        case refusal
    }
}

/// 模型侧的唯一出入口。
///
/// `contextWindowTokens` 由实现声明而非上层写死常量：不同 provider 与不同模型
/// 的上限不同，写死会让 compact 阈值在换模型后失准。
public protocol ModelProvider: Sendable {
    var identifier: String { get }
    /// 离线可用性是属性而非方法：它描述实现的固有性质，调用它不该有副作用。
    var isAvailableOffline: Bool { get }
    var contextWindowTokens: Int { get }

    func send(_ request: ModelRequest) -> AsyncThrowingStream<ModelStreamEvent, any Error>
}
