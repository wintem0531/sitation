@testable import AgentCore
import Domain
import Foundation
import Testing

@Suite("OpenAI-compatible SSE 解码")
struct OpenAIStreamDecoderTests {
    private func decode(_ lines: [String]) throws -> [ModelStreamEvent] {
        var decoder = OpenAIStreamDecoder()
        var events: [ModelStreamEvent] = []
        for line in lines { events.append(contentsOf: try decoder.consume(line: line)) }
        events.append(contentsOf: try decoder.finish())
        return events
    }

    @Test("忽略 reasoning_content，只把 content 作为回答")
    func ignoresReasoning() throws {
        let events = try decode([
            #"data: {"choices":[{"delta":{"reasoning_content":"内部推理"},"finish_reason":null}]}"#,
            #"data: {"choices":[{"delta":{"content":"你"},"finish_reason":null}]}"#,
            #"data: {"choices":[{"delta":{"content":"好"},"finish_reason":"stop"}]}"#,
            #"data: {"choices":[],"usage":{"prompt_tokens":12,"completion_tokens":3}}"#,
            "data: [DONE]",
        ])
        let text = events.reduce(into: "") { result, event in
            if case let .textDelta(delta) = event { result += delta }
        }
        #expect(text == "你好")
        let completion = try #require(events.compactMap {
            if case let .completed(value) = $0 { return value }
            return nil
        }.last)
        #expect(completion.stopReason == .endTurn)
        #expect(completion.usage?.inputTokens == 12)
        #expect(completion.usage?.outputTokens == 3)
    }

    @Test("跨多个 chunk 累积工具名和 JSON 参数")
    func accumulatesToolCall() throws {
        let events = try decode([
            #"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"name":"wri","arguments":"{\"path\":"}}]},"finish_reason":null}]}"#,
            #"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"name":"te","arguments":"\"a.txt\"}"}}]},"finish_reason":"tool_calls"}]}"#,
            "data: [DONE]",
        ])
        let proposed = try #require(events.compactMap { event -> (String, Data)? in
            if case let .toolCallProposed(name, arguments) = event { return (name, arguments) }
            return nil
        }.first)
        #expect(proposed.0 == "write")
        #expect(String(decoding: proposed.1, as: UTF8.self) == #"{"path":"a.txt"}"#)
        let completion = try #require(events.compactMap {
            if case let .completed(value) = $0 { return value }
            return nil
        }.last)
        #expect(completion.stopReason == .toolUse)
    }

    @Test("缺少 DONE 时不把截断当成功")
    func rejectsTruncatedStream() throws {
        var decoder = OpenAIStreamDecoder()
        _ = try decoder.consume(line: #"data: {"choices":[{"delta":{"content":"半截"},"finish_reason":null}]}"#)
        #expect(throws: OpenAIProviderError.self) { try decoder.finish() }
    }
}
