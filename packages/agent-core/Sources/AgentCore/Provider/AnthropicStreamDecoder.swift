import Domain
import Foundation

/// Anthropic SSE 流解码器。
///
/// 逐行喂入、逐行产出 `ModelStreamEvent`，与网络传输分离：这一层的正确性
/// （增量 JSON 如何拼、cumulative usage 如何取、未知事件是否会炸）只能靠喂
/// 构造好的字节流验证。
///
/// 只读 `data:` 行、不读 `event:` 行——因为 data 载荷自带 `type` 字段，两处重复
/// 且以载荷为准；官方文档亦要求客户端优雅处理未知事件类型，因此凡不认识的
/// type 一律忽略而不是抛错。
///
/// 事件顺序：`message_start` → 每个块 `content_block_start` /
/// `content_block_delta`* / `content_block_stop` → `message_delta` → `message_stop`，
/// 其间可插入任意数量 `ping`。
struct AnthropicStreamDecoder {
    /// 正在累积的 tool_use 块。参数 JSON 以 `input_json_delta` 分片到达，
    /// 半截 JSON 不可解析，因此攒到 `content_block_stop` 再一次性产出，
    /// 与 `ModelStreamEvent.toolCallProposed`「一次性给全」的约定一致。
    private struct PendingToolUse {
        let name: String
        var partialJSON: String
    }

    private var pendingToolUses: [Int: PendingToolUse] = [:]
    /// `message_delta.usage` 是累计值而非增量，直接覆盖即为最新值。
    private var usage: TokenUsage?
    private var stopReason: ModelCompletion.StopReason?
    /// 已产出 `.completed`。`message_delta` 与 `message_stop` 都可能触达收尾，
    /// 用它保证只发一次终态事件。
    private var didComplete = false

    /// 消费一行。返回该行产生的事件（多数行不产生事件）。
    mutating func consume(line: String) throws -> [ModelStreamEvent] {
        guard let payload = Self.dataPayload(of: line) else { return [] }
        // `data: [DONE]` 不属于 Anthropic 的协议，但代理与网关常自行追加。
        guard payload != "[DONE]" else { return [] }

        guard
            let object = try JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any],
            let type = object["type"] as? String
        else {
            throw AnthropicProviderError.malformedEvent(String(payload.prefix(200)))
        }

        switch type {
        case "message_start":
            // 首个 usage 快照在此，input tokens 只在这里出现一次。
            if let message = object["message"] as? [String: Any] {
                usage = Self.decodeUsage(message["usage"] as? [String: Any]) ?? usage
            }
            return []

        case "content_block_start":
            guard
                let index = object["index"] as? Int,
                let block = object["content_block"] as? [String: Any]
            else { return [] }
            if block["type"] as? String == "tool_use", let name = block["name"] as? String {
                pendingToolUses[index] = PendingToolUse(name: name, partialJSON: "")
            }
            return []

        case "content_block_delta":
            guard
                let index = object["index"] as? Int,
                let delta = object["delta"] as? [String: Any]
            else { return [] }
            switch delta["type"] as? String {
            case "text_delta":
                guard let text = delta["text"] as? String, !text.isEmpty else { return [] }
                return [.textDelta(text)]
            case "input_json_delta":
                guard let fragment = delta["partial_json"] as? String else { return [] }
                pendingToolUses[index]?.partialJSON += fragment
                return []
            default:
                // thinking_delta / signature_delta 等：本轮未启用 extended thinking，
                // 忽略而不是抛错——上游随时可能加新 delta 类型。
                return []
            }

        case "content_block_stop":
            guard
                let index = object["index"] as? Int,
                let pending = pendingToolUses.removeValue(forKey: index)
            else { return [] }
            // 无参工具不会产生任何 input_json_delta，此时补 `{}`：
            // 空串不是合法 JSON，会让下游工具解析失败。
            let json = pending.partialJSON.isEmpty ? "{}" : pending.partialJSON
            return [.toolCallProposed(toolName: pending.name, argumentsJSON: Data(json.utf8))]

        case "message_delta":
            if let delta = object["delta"] as? [String: Any] {
                stopReason = Self.decodeStopReason(delta["stop_reason"] as? String) ?? stopReason
            }
            usage = Self.mergeUsage(usage, with: Self.decodeUsage(object["usage"] as? [String: Any]))
            return []

        case "message_stop":
            guard !didComplete else { return [] }
            didComplete = true
            return [.completed(ModelCompletion(stopReason: stopReason ?? .endTurn, usage: usage))]

        case "error":
            let error = object["error"] as? [String: Any]
            throw AnthropicProviderError.streamError(
                type: error?["type"] as? String ?? "unknown",
                message: error?["message"] as? String ?? ""
            )

        default:
            // ping 与任何未来新增类型。
            return []
        }
    }

    /// 字节流结束时调用，校验是否收到过终态。
    ///
    /// 没收到 `message_stop` 就结束即为截断，此处抛错而不是补一个 `.completed`：
    /// 补上等于把截断谎报成正常收尾，loop 会据此认为模型已表达完毕并结束这一支。
    /// 抛错则让 `modelRequestStarted` 保持悬挂，`LoopState` 判为可恢复位置，
    /// 用户看到的是"这一步没跑完"而不是一个内容残缺的回答。
    mutating func finish() throws {
        guard !didComplete else { return }
        throw AnthropicProviderError.malformedEvent("响应流在收到 message_stop 之前结束")
    }

    // MARK: - 解析辅助

    /// 取 `data:` 行的载荷。SSE 允许冒号后有一个可选空格。
    static func dataPayload(of line: String) -> String? {
        guard line.hasPrefix("data:") else { return nil }
        var payload = line.dropFirst("data:".count)
        if payload.hasPrefix(" ") { payload = payload.dropFirst() }
        return String(payload)
    }

    private static func decodeStopReason(_ raw: String?) -> ModelCompletion.StopReason? {
        switch raw {
        case "end_turn", "stop_sequence": .endTurn
        case "tool_use": .toolUse
        case "max_tokens": .maxTokens
        case "refusal": .refusal
        default: nil
        }
    }

    private static func decodeUsage(_ object: [String: Any]?) -> TokenUsage? {
        guard let object else { return nil }
        let input = object["input_tokens"] as? Int
        let output = object["output_tokens"] as? Int
        guard input != nil || output != nil else { return nil }
        // 两个 cache 字段都计入缓存命中数：它们都表示"这部分 input 没有全价重算"。
        let cacheRead = object["cache_read_input_tokens"] as? Int
        let cacheWrite = object["cache_creation_input_tokens"] as? Int
        let cached: Int? = (cacheRead == nil && cacheWrite == nil)
            ? nil
            : (cacheRead ?? 0) + (cacheWrite ?? 0)
        return TokenUsage(inputTokens: input ?? 0, outputTokens: output ?? 0, cachedInputTokens: cached)
    }

    /// `message_delta.usage` 只带 output_tokens，input 侧要沿用 `message_start` 的值，
    /// 否则最终 usage 的 inputTokens 会退回 0。
    private static func mergeUsage(_ base: TokenUsage?, with update: TokenUsage?) -> TokenUsage? {
        guard let update else { return base }
        guard let base else { return update }
        return TokenUsage(
            inputTokens: update.inputTokens > 0 ? update.inputTokens : base.inputTokens,
            outputTokens: update.outputTokens > 0 ? update.outputTokens : base.outputTokens,
            cachedInputTokens: update.cachedInputTokens ?? base.cachedInputTokens
        )
    }
}
