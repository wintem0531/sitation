@testable import AgentCore
import Domain
import Foundation
import RuntimeContracts
import SitationFoundation
import Testing

/// wire format 的正确性只能靠断言 JSON 结构验证，因此这批测试不碰网络。
/// 重点是 tool_use ↔ tool_result 的配对：API 对此严格校验，配错直接 400。
@Suite("Anthropic wire format")
struct AnthropicWireFormatTests {
    private let format = AnthropicWireFormat(modelID: "claude-opus-5", maxOutputTokens: 1024)

    private func toolCall(step: String, name: String = "read", arguments: String = #"{"path":"/a"}"#) -> ToolCall {
        ToolCall(stepID: StepID(step), toolName: name, argumentsJSON: Data(arguments.utf8))
    }

    @Test("请求体带齐 model / max_tokens / stream / system")
    func requestBodyCarriesTopLevelFields() throws {
        let request = ModelRequest(
            requestID: "req1",
            messages: [ModelMessage(role: .user, text: "你好")],
            tools: [],
            systemPrompt: "你是助手"
        )
        let body = try decoded(format.requestBody(for: request, stream: true))

        #expect(body["model"] as? String == "claude-opus-5")
        #expect(body["max_tokens"] as? Int == 1024)
        #expect(body["stream"] as? Bool == true)
        #expect(body["system"] as? String == "你是助手")
        // 无工具时不发 tools 字段，而不是发一个空数组：空数组会被判为
        // "声明了工具能力但一个都没有"，语义上与"本轮不用工具"不同。
        #expect(body["tools"] == nil)
    }

    @Test("工具声明把 parametersJSON 作为 input_schema 嵌入而非字符串化")
    func toolSchemaIsEmbeddedAsObject() throws {
        let spec = ToolSpec(
            name: "read",
            description: "读文件",
            parametersJSON: Data(#"{"type":"object","properties":{"path":{"type":"string"}}}"#.utf8),
            permission: .none,
            hasExternalSideEffects: false
        )
        let request = ModelRequest(
            requestID: "req1",
            messages: [ModelMessage(role: .user, text: "读一下")],
            tools: [spec],
            systemPrompt: ""
        )
        let body = try decoded(format.requestBody(for: request, stream: true))
        let tools = try #require(body["tools"] as? [[String: Any]])

        #expect(tools.count == 1)
        #expect(tools[0]["name"] as? String == "read")
        let schema = try #require(tools[0]["input_schema"] as? [String: Any])
        #expect(schema["type"] as? String == "object")
        // systemPrompt 为空时不发该字段。
        #expect(body["system"] == nil)
    }

    @Test("tool_result 用 stepID 派生的 id 指回同一请求里的 tool_use")
    func toolResultReferencesToolUse() throws {
        let call = toolCall(step: "step-a")
        let wire = try format.encodedMessages([
            ModelMessage(role: .user, text: "读文件"),
            ModelMessage(role: .assistant, text: "我来读", toolCalls: [call]),
            ModelMessage(role: .tool, text: "文件内容", stepID: call.stepID),
        ])

        #expect(wire.map { $0["role"] as? String } == ["user", "assistant", "user"])

        let assistant = try #require(wire[1]["content"] as? [[String: Any]])
        let toolUse = try #require(assistant.first { $0["type"] as? String == "tool_use" })
        let useID = try #require(toolUse["id"] as? String)
        #expect(useID == AnthropicWireFormat.toolUseID(for: call.stepID))
        // input 必须是对象，字符串化的 JSON 会被 API 判为类型错误。
        #expect(toolUse["input"] as? [String: Any] != nil)

        let results = try #require(wire[2]["content"] as? [[String: Any]])
        #expect(results.count == 1)
        #expect(results[0]["type"] as? String == "tool_result")
        #expect(results[0]["tool_use_id"] as? String == useID)
        #expect(results[0]["content"] as? String == "文件内容")
    }

    @Test("多个并行工具结果合并进同一条 user 消息，不产生连续 user")
    func parallelToolResultsMergeIntoOneMessage() throws {
        let first = toolCall(step: "step-a")
        let second = toolCall(step: "step-b", name: "write")
        let wire = try format.encodedMessages([
            ModelMessage(role: .user, text: "做两件事"),
            ModelMessage(role: .assistant, text: "", toolCalls: [first, second]),
            ModelMessage(role: .tool, text: "结果一", stepID: first.stepID),
            ModelMessage(role: .tool, text: "结果二", stepID: second.stepID),
        ])

        #expect(wire.map { $0["role"] as? String } == ["user", "assistant", "user"])
        let results = try #require(wire[2]["content"] as? [[String: Any]])
        #expect(results.count == 2)
        // 顺序须与 tool_use 的提议顺序一致。
        #expect(results[0]["tool_use_id"] as? String == AnthropicWireFormat.toolUseID(for: first.stepID))
        #expect(results[1]["tool_use_id"] as? String == AnthropicWireFormat.toolUseID(for: second.stepID))
    }

    @Test("工具没跑完时补一条 is_error 的占位结果，而不是留下无人应答的 tool_use")
    func unansweredToolUseGetsErrorPlaceholder() throws {
        // 这是权限被拒或工具抛错后的真实形状：loop 停在可恢复位置，
        // 用户接着又发了一句话，于是那条 tool_use 永远等不到结果。
        let call = toolCall(step: "step-a")
        let wire = try format.encodedMessages([
            ModelMessage(role: .user, text: "跑一下"),
            ModelMessage(role: .assistant, text: "我来跑", toolCalls: [call]),
            ModelMessage(role: .user, text: "算了，换个做法"),
        ])

        #expect(wire.map { $0["role"] as? String } == ["user", "assistant", "user"])
        let content = try #require(wire[2]["content"] as? [[String: Any]])
        let placeholder = try #require(content.first { $0["type"] as? String == "tool_result" })
        #expect(placeholder["tool_use_id"] as? String == AnthropicWireFormat.toolUseID(for: call.stepID))
        #expect(placeholder["is_error"] as? Bool == true)
        // 用户后来那句话仍在同一条消息里，没被占位结果挤掉。
        #expect(content.contains { $0["text"] as? String == "算了，换个做法" })
    }

    @Test("提议已被 compact 归纳掉的孤儿结果降级为文本，仍保留原文")
    func orphanToolResultDegradesToText() throws {
        // ContextBudget.split 按条数截断，会切在 assistant 与它的结果之间。
        let wire = try format.encodedMessages([
            ModelMessage(role: .assistant, text: "[归纳] 之前读过文件"),
            ModelMessage(role: .tool, text: "文件内容", stepID: StepID("step-gone")),
            ModelMessage(role: .user, text: "继续"),
        ])

        // 首条补成 user：API 要求首条必须是 user。
        #expect(wire.first?["role"] as? String == "user")
        #expect(wire.map { $0["role"] as? String } == ["user", "assistant", "user"])

        let content = try #require(wire[2]["content"] as? [[String: Any]])
        // 全部降级为 text，没有任何指不上的 tool_result。
        #expect(content.allSatisfy { $0["type"] as? String == "text" })
        let joined = content.compactMap { $0["text"] as? String }.joined(separator: "\n")
        #expect(joined.contains("文件内容"))
        #expect(joined.contains("step-gone"))
        #expect(joined.contains("继续"))
    }

    @Test("既无文本又无工具提议的 assistant 消息被跳过，不发空内容")
    func emptyAssistantMessageIsSkipped() throws {
        let wire = try format.encodedMessages([
            ModelMessage(role: .user, text: "你好"),
            ModelMessage(role: .assistant, text: ""),
            ModelMessage(role: .user, text: "还在吗"),
        ])

        #expect(wire.count == 1)
        // 两条 user 合并成一条，否则相邻同角色会被 API 拒绝。
        let content = try #require(wire[0]["content"] as? [[String: Any]])
        #expect(content.compactMap { $0["text"] as? String } == ["你好", "还在吗"])
    }

    @Test("tool 消息缺 stepID 直接抛错，不生成指不上的 tool_result")
    func toolMessageWithoutStepIDThrows() throws {
        #expect(throws: AnthropicProviderError.toolResultMissingStepID) {
            try format.encodedMessages([
                ModelMessage(role: .user, text: "跑"),
                ModelMessage(role: .tool, text: "结果"),
            ])
        }
    }

    private func decoded(_ data: Data) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
}
