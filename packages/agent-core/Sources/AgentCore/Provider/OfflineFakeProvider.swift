import Domain
import Foundation
import SitationFoundation

/// 离线 fake provider。
///
/// 放在 `packages/agent-core/` 而不是 `runtimes/fake/`：后者只允许依赖
/// runtime-contracts，装不下依赖 Domain 的 provider；更根本的是 provider 是模型侧
/// 概念，与 `RuntimePort` 无关，放进 runtimes 目录是分类错误。
///
/// 它按脚本回放，不做任何猜测式生成——测试要断言的是 loop 的事件序列，
/// provider 若有自主判断，失败原因就分不清出在哪一侧。
public struct OfflineFakeProvider: ModelProvider {
    /// 一轮的预设响应。
    public struct ScriptedTurn: Sendable {
        public let textDeltas: [String]
        public let toolCalls: [(toolName: String, argumentsJSON: Data)]
        public let stopReason: ModelCompletion.StopReason
        public let usage: TokenUsage?

        public init(
            textDeltas: [String] = [],
            toolCalls: [(toolName: String, argumentsJSON: Data)] = [],
            stopReason: ModelCompletion.StopReason,
            usage: TokenUsage? = nil
        ) {
            self.textDeltas = textDeltas
            self.toolCalls = toolCalls
            self.stopReason = stopReason
            self.usage = usage
        }

        /// 纯文本收尾的一轮。
        public static func text(_ content: String, usage: TokenUsage? = nil) -> Self {
            .init(textDeltas: [content], stopReason: .endTurn, usage: usage)
        }

        /// 提议一次工具调用的一轮。
        public static func toolUse(
            _ toolName: String,
            argumentsJSON: Data,
            preface: String = "",
            usage: TokenUsage? = nil
        ) -> Self {
            .init(
                textDeltas: preface.isEmpty ? [] : [preface],
                toolCalls: [(toolName, argumentsJSON)],
                stopReason: .toolUse,
                usage: usage
            )
        }
    }

    public let identifier: String
    public let isAvailableOffline = true
    public let contextWindowTokens: Int

    private let turns: TurnCursor

    public init(
        identifier: String = "offline-fake",
        contextWindowTokens: Int = 8192,
        turns: [ScriptedTurn]
    ) {
        self.identifier = identifier
        self.contextWindowTokens = contextWindowTokens
        self.turns = TurnCursor(turns: turns)
    }

    public func send(_ request: ModelRequest) -> AsyncThrowingStream<ModelStreamEvent, any Error> {
        AsyncThrowingStream { continuation in
            Task {
                guard let turn = await turns.next() else {
                    continuation.finish(throwing: ProviderError.scriptExhausted)
                    return
                }
                for delta in turn.textDeltas {
                    continuation.yield(.textDelta(delta))
                }
                for call in turn.toolCalls {
                    continuation.yield(.toolCallProposed(
                        toolName: call.toolName,
                        argumentsJSON: call.argumentsJSON
                    ))
                }
                continuation.yield(.completed(ModelCompletion(
                    stopReason: turn.stopReason,
                    usage: turn.usage
                )))
                continuation.finish()
            }
        }
    }

    /// 游标独立成 actor，因为 `send` 是 `nonmutating` 且 provider 需 `Sendable`。
    private actor TurnCursor {
        private var turns: [ScriptedTurn]
        private var index = 0

        init(turns: [ScriptedTurn]) {
            self.turns = turns
        }

        func next() -> ScriptedTurn? {
            guard index < turns.count else { return nil }
            defer { index += 1 }
            return turns[index]
        }
    }
}

public enum ProviderError: Error, Hashable, Sendable {
    /// 脚本用尽即测试意图与实现不符，不静默返回空轮次掩盖问题。
    case scriptExhausted
    case unavailable(identifier: String)
}
