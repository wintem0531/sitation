import Domain
import Foundation

/// OpenAI Chat Completions SSE 解码器，也兼容 SGLang 返回的额外 reasoning 字段。
/// reasoning_content 不混入最终回答；只有 content 会进入用户可见消息。
struct OpenAIStreamDecoder {
    private struct PendingToolCall {
        var name = ""
        var arguments = ""
    }

    private var pendingTools: [Int: PendingToolCall] = [:]
    private var stopReason: ModelCompletion.StopReason = .endTurn
    private var usage: TokenUsage?
    private var didFinish = false

    mutating func consume(line: String) throws -> [ModelStreamEvent] {
        guard let payload = Self.dataPayload(of: line) else { return [] }
        if payload == "[DONE]" {
            guard !didFinish else { return [] }
            didFinish = true
            return finalEvents()
        }

        guard let object = try JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any] else {
            throw OpenAIProviderError.malformedEvent(String(payload.prefix(200)))
        }
        if let error = object["error"] as? [String: Any] {
            throw OpenAIProviderError.streamError(
                type: error["type"] as? String ?? "unknown",
                message: error["message"] as? String ?? ""
            )
        }

        if let rawUsage = object["usage"] as? [String: Any] {
            usage = Self.decodeUsage(rawUsage)
        }

        var events: [ModelStreamEvent] = []
        for choice in object["choices"] as? [[String: Any]] ?? [] {
            if let reason = choice["finish_reason"] as? String {
                stopReason = Self.decodeStopReason(reason)
            }
            guard let delta = choice["delta"] as? [String: Any] else { continue }
            if let text = delta["content"] as? String, !text.isEmpty {
                events.append(.textDelta(text))
            }
            for tool in delta["tool_calls"] as? [[String: Any]] ?? [] {
                guard let index = tool["index"] as? Int else { continue }
                var pending = pendingTools[index] ?? PendingToolCall()
                if let function = tool["function"] as? [String: Any] {
                    if let name = function["name"] as? String { pending.name += name }
                    if let arguments = function["arguments"] as? String { pending.arguments += arguments }
                }
                pendingTools[index] = pending
            }
        }
        return events
    }

    mutating func finish() throws -> [ModelStreamEvent] {
        guard !didFinish else { return [] }
        throw OpenAIProviderError.malformedEvent("响应流在 data: [DONE] 之前结束")
    }

    private mutating func finalEvents() -> [ModelStreamEvent] {
        var events: [ModelStreamEvent] = pendingTools.keys.sorted().compactMap { index in
            guard let call = pendingTools[index], !call.name.isEmpty else { return nil }
            let json = call.arguments.isEmpty ? "{}" : call.arguments
            return .toolCallProposed(toolName: call.name, argumentsJSON: Data(json.utf8))
        }
        events.append(.completed(ModelCompletion(stopReason: stopReason, usage: usage)))
        pendingTools.removeAll()
        return events
    }

    static func dataPayload(of line: String) -> String? {
        guard line.hasPrefix("data:") else { return nil }
        var payload = line.dropFirst("data:".count)
        if payload.hasPrefix(" ") { payload = payload.dropFirst() }
        return String(payload)
    }

    private static func decodeStopReason(_ raw: String) -> ModelCompletion.StopReason {
        switch raw {
        case "tool_calls", "function_call": .toolUse
        case "length": .maxTokens
        case "content_filter": .refusal
        default: .endTurn
        }
    }

    private static func decodeUsage(_ object: [String: Any]) -> TokenUsage? {
        let input = object["prompt_tokens"] as? Int
        let output = object["completion_tokens"] as? Int
        guard input != nil || output != nil else { return nil }
        let details = object["prompt_tokens_details"] as? [String: Any]
        return TokenUsage(
            inputTokens: input ?? 0,
            outputTokens: output ?? 0,
            cachedInputTokens: details?["cached_tokens"] as? Int
        )
    }
}
