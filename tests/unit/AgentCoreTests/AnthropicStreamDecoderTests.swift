@testable import AgentCore
import Domain
import Foundation
import Testing

/// SSE 解码：增量 JSON 的拼装、cumulative usage 的取值、未知事件是否会炸、
/// 截断是否被谎报为正常收尾。全部用构造好的字节流验证，不起网络。
@Suite("Anthropic SSE 解码")
struct AnthropicStreamDecoderTests {
    /// 把多行喂进去，收集全部产出事件。
    private func decode(_ lines: [String]) throws -> [ModelStreamEvent] {
        var decoder = AnthropicStreamDecoder()
        var events: [ModelStreamEvent] = []
        for line in lines {
            events.append(contentsOf: try decoder.consume(line: line))
        }
        try decoder.finish()
        return events
    }

    private func text(of events: [ModelStreamEvent]) -> String {
        events.reduce(into: "") { result, event in
            if case let .textDelta(delta) = event { result += delta }
        }
    }

    private func completion(of events: [ModelStreamEvent]) -> ModelCompletion? {
        events.compactMap { if case let .completed(value) = $0 { value } else { nil } }.last
    }

    @Test("文本增量按序拼接，ping 与空行不产生事件")
    func textDeltasConcatenate() throws {
        let events = try decode([
            #"data: {"type":"message_start","message":{"usage":{"input_tokens":12,"output_tokens":1}}}"#,
            "event: ping",
            #"data: {"type":"ping"}"#,
            "",
            #"data: {"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}"#,
            #"data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"你"}}"#,
            #"data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"好"}}"#,
            #"data: {"type":"content_block_stop","index":0}"#,
            #"data: {"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":7}}"#,
            #"data: {"type":"message_stop"}"#,
        ])

        #expect(text(of: events) == "你好")
        let done = try #require(completion(of: events))
        #expect(done.stopReason == .endTurn)
        // input 沿用 message_start 的值，output 取 message_delta 的累计值。
        #expect(done.usage?.inputTokens == 12)
        #expect(done.usage?.outputTokens == 7)
    }

    @Test("工具参数攒到 content_block_stop 才产出一次完整 JSON")
    func toolInputAccumulatesUntilBlockStop() throws {
        let events = try decode([
            #"data: {"type":"message_start","message":{"usage":{"input_tokens":30,"output_tokens":1}}}"#,
            #"data: {"type":"content_block_start","index":0,"content_block":{"type":"tool_use","id":"toolu_1","name":"read","input":{}}}"#,
            #"data: {"type":"content_block_delta","index":0,"delta":{"type":"input_json_delta","partial_json":"{\"pa"}}"#,
            #"data: {"type":"content_block_delta","index":0,"delta":{"type":"input_json_delta","partial_json":"th\":\"/a\"}"}}"#,
            #"data: {"type":"content_block_stop","index":0}"#,
            #"data: {"type":"message_delta","delta":{"stop_reason":"tool_use"},"usage":{"output_tokens":20}}"#,
            #"data: {"type":"message_stop"}"#,
        ])

        let proposals = events.compactMap { event -> (String, Data)? in
            if case let .toolCallProposed(name, json) = event { (name, json) } else { nil }
        }
        // 两片增量只产出一次提议，不产出半截 JSON。
        #expect(proposals.count == 1)
        #expect(proposals[0].0 == "read")
        let arguments = try #require(
            JSONSerialization.jsonObject(with: proposals[0].1) as? [String: Any]
        )
        #expect(arguments["path"] as? String == "/a")
        #expect(completion(of: events)?.stopReason == .toolUse)
    }

    @Test("无参工具补 {} 而不是留空串")
    func toolWithoutInputDeltasYieldsEmptyObject() throws {
        let events = try decode([
            #"data: {"type":"content_block_start","index":0,"content_block":{"type":"tool_use","id":"toolu_1","name":"host","input":{}}}"#,
            #"data: {"type":"content_block_stop","index":0}"#,
            #"data: {"type":"message_stop"}"#,
        ])

        let json = try #require(events.compactMap { event -> Data? in
            if case let .toolCallProposed(_, json) = event { json } else { nil }
        }.first)
        #expect(String(decoding: json, as: UTF8.self) == "{}")
        // 空串不是合法 JSON，这里必须能解析。
        let parsed = try JSONSerialization.jsonObject(with: json) as? [String: Any]
        #expect(parsed?.isEmpty == true)
    }

    @Test("多个工具块按块索引各自累积，不互相串味")
    func parallelToolBlocksAccumulateIndependently() throws {
        let events = try decode([
            #"data: {"type":"content_block_start","index":0,"content_block":{"type":"tool_use","id":"t0","name":"read","input":{}}}"#,
            #"data: {"type":"content_block_start","index":1,"content_block":{"type":"tool_use","id":"t1","name":"write","input":{}}}"#,
            #"data: {"type":"content_block_delta","index":1,"delta":{"type":"input_json_delta","partial_json":"{\"b\":2}"}}"#,
            #"data: {"type":"content_block_delta","index":0,"delta":{"type":"input_json_delta","partial_json":"{\"a\":1}"}}"#,
            #"data: {"type":"content_block_stop","index":0}"#,
            #"data: {"type":"content_block_stop","index":1}"#,
            #"data: {"type":"message_stop"}"#,
        ])

        let proposals = events.compactMap { event -> (String, String)? in
            if case let .toolCallProposed(name, json) = event {
                (name, String(decoding: json, as: UTF8.self))
            } else { nil }
        }
        #expect(proposals.count == 2)
        #expect(proposals[0] == ("read", #"{"a":1}"#))
        #expect(proposals[1] == ("write", #"{"b":2}"#))
    }

    @Test("未知事件类型与未知 delta 类型都被忽略，不中断流")
    func unknownTypesAreIgnored() throws {
        // 官方文档明确要求客户端优雅处理未来新增的事件类型。
        let events = try decode([
            #"data: {"type":"some_future_event","payload":{"anything":true}}"#,
            #"data: {"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":""}}"#,
            #"data: {"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"想"}}"#,
            #"data: {"type":"content_block_delta","index":0,"delta":{"type":"signature_delta","signature":"abc"}}"#,
            #"data: {"type":"content_block_stop","index":0}"#,
            #"data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"答案"}}"#,
            #"data: {"type":"message_stop"}"#,
        ])

        // thinking 内容不混进正文，本轮未启用 extended thinking。
        #expect(text(of: events) == "答案")
        #expect(completion(of: events) != nil)
    }

    @Test("error 事件抛错并带上类型与消息")
    func errorEventThrows() throws {
        var decoder = AnthropicStreamDecoder()
        #expect(throws: AnthropicProviderError.streamError(type: "overloaded_error", message: "Overloaded")) {
            _ = try decoder.consume(
                line: #"data: {"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}"#
            )
        }
    }

    @Test("收到 message_stop 之前流结束时抛错，不把截断谎报成正常收尾")
    func truncatedStreamThrows() throws {
        var decoder = AnthropicStreamDecoder()
        _ = try decoder.consume(line: #"data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"半"}}"#)
        #expect(throws: (any Error).self) {
            try decoder.finish()
        }
    }

    @Test("代理追加的 [DONE] 不被当成 JSON 解析")
    func doneSentinelIsIgnored() throws {
        let events = try decode([
            #"data: {"type":"message_stop"}"#,
            "data: [DONE]",
        ])
        #expect(events.count == 1)
    }

    @Test("载荷不是 JSON 对象时抛错，不静默跳过")
    func malformedPayloadThrows() throws {
        var decoder = AnthropicStreamDecoder()
        #expect(throws: (any Error).self) {
            _ = try decoder.consume(line: "data: 这不是 JSON")
        }
    }

    @Test("stop_sequence 归为 endTurn，refusal 与 max_tokens 各自保留")
    func stopReasonMapping() throws {
        #expect(try stopReason(raw: "stop_sequence") == .endTurn)
        #expect(try stopReason(raw: "max_tokens") == .maxTokens)
        #expect(try stopReason(raw: "refusal") == .refusal)
        // 未知 stop_reason 不覆盖已有值，退化为 endTurn。
        #expect(try stopReason(raw: "something_new") == .endTurn)
    }

    private func stopReason(raw: String) throws -> ModelCompletion.StopReason? {
        let events = try decode([
            #"data: {"type":"message_delta","delta":{"stop_reason":"\#(raw)"},"usage":{"output_tokens":3}}"#,
            #"data: {"type":"message_stop"}"#,
        ])
        return completion(of: events)?.stopReason
    }

    @Test("cache 读写两类 token 合并计入 cachedInputTokens")
    func cacheTokensAreSummed() throws {
        let events = try decode([
            #"data: {"type":"message_start","message":{"usage":{"input_tokens":5,"output_tokens":1,"cache_read_input_tokens":100,"cache_creation_input_tokens":20}}}"#,
            #"data: {"type":"message_stop"}"#,
        ])
        #expect(completion(of: events)?.usage?.cachedInputTokens == 120)
    }
}
