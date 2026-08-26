import Domain
import Foundation
import SitationFoundation

/// 上下文预算。
///
/// 上限来自 `ModelProvider.contextWindowTokens`，不写死常量——换模型后阈值会失准。
/// 估算用「字节数 / 4」这条粗略换算：真实分词器随 provider 不同，而把 tokenizer
/// 引进本层会让 AgentCore 依赖某一家的实现细节。预算的用途是决定何时 compact，
/// 偏保守地高估比精确更重要，所以粗估是够的。
public struct ContextBudget: Sendable {
    /// 触发 compact 的占用比例。留出余量给本轮的输出与工具结果。
    public static let compactThreshold = 0.8

    public let limitTokens: Int

    public init(limitTokens: Int) {
        self.limitTokens = limitTokens
    }

    public func estimateTokens(_ text: String) -> Int {
        max(1, text.utf8.count / 4)
    }

    public func estimateTokens(of messages: [ModelMessage]) -> Int {
        messages.reduce(0) { $0 + estimateTokens($1.text) }
    }

    public func needsCompaction(_ messages: [ModelMessage]) -> Bool {
        Double(estimateTokens(of: messages)) > Double(limitTokens) * Self.compactThreshold
    }

    /// compact 的取舍：保留最近 `keepingRecent` 条，最早那段交出去归纳成 summary。
    ///
    /// 保留最近而非最早，是因为工具结果与刚发生的对话对下一步决策的价值最高；
    /// 而最早那段通常是已经完成的子任务，归纳后信息损失最小。
    public func split(_ messages: [ModelMessage], keepingRecent: Int = 4) -> (toSummarize: [ModelMessage], kept: [ModelMessage]) {
        guard messages.count > keepingRecent else { return ([], messages) }
        let boundary = messages.count - keepingRecent
        return (Array(messages[..<boundary]), Array(messages[boundary...]))
    }

    /// compact 之后仍超限即为真超限。此时不允许静默丢消息，
    /// 由调用方发 `contextBudgetExceeded` 并进 `.recoverable`。
    public func stillExceeds(_ messages: [ModelMessage]) -> Bool {
        estimateTokens(of: messages) > limitTokens
    }
}
