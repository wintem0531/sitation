@testable import AgentCore
import Domain
import Foundation
import RuntimeContracts
import SitationFoundation
import Testing

@Suite("OpenAI-compatible wire format")
struct OpenAIWireFormatTests {
    private let format = OpenAIWireFormat(modelID: "qwen3.8-27b-0517-mtp", maxOutputTokens: 2048)

    @Test("请求体包含 system、流式 usage 与模型参数")
    func topLevelFields() throws {
        let data = try format.requestBody(
            for: ModelRequest(
                requestID: "req",
                messages: [ModelMessage(role: .user, text: "你好")],
                tools: [],
                systemPrompt: "你是助手"
            ),
            stream: true
        )
        let body = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(body["model"] as? String == "qwen3.8-27b-0517-mtp")
        #expect(body["max_tokens"] as? Int == 2048)
        #expect(body["stream"] as? Bool == true)
        let options = try #require(body["stream_options"] as? [String: Any])
        #expect(options["include_usage"] as? Bool == true)
        let messages = try #require(body["messages"] as? [[String: Any]])
        #expect(messages.first?["role"] as? String == "system")
        #expect(messages.last?["content"] as? String == "你好")
    }

    @Test("工具调用与结果用 stepID 配对")
    func toolCallsPairByStepID() throws {
        let stepID = StepID("step-one")
        let call = ToolCall(
            stepID: stepID,
            toolName: "write",
            argumentsJSON: Data(#"{"path":"a.txt","content":"ok"}"#.utf8)
        )
        let encoded = try format.encodedMessages([
            ModelMessage(role: .user, text: "写文件"),
            ModelMessage(role: .assistant, text: "", toolCalls: [call]),
            ModelMessage(role: .tool, text: "ok", stepID: stepID),
        ])
        let toolCalls = try #require(encoded[1]["tool_calls"] as? [[String: Any]])
        #expect(toolCalls[0]["id"] as? String == "step_step-one")
        #expect(encoded[2]["tool_call_id"] as? String == "step_step-one")
        let function = try #require(toolCalls[0]["function"] as? [String: Any])
        #expect(function["name"] as? String == "write")
    }

    @Test("工具声明使用 function parameters 对象")
    func toolSchema() throws {
        let spec = ToolSpec(
            name: "read",
            description: "读取文件",
            parametersJSON: Data(#"{"type":"object","properties":{"path":{"type":"string"}}}"#.utf8),
            permission: .none,
            hasExternalSideEffects: false
        )
        let data = try format.requestBody(
            for: ModelRequest(
                requestID: "req",
                messages: [ModelMessage(role: .user, text: "读")],
                tools: [spec],
                systemPrompt: ""
            ),
            stream: true
        )
        let body = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let tools = try #require(body["tools"] as? [[String: Any]])
        #expect(tools[0]["type"] as? String == "function")
        let function = try #require(tools[0]["function"] as? [String: Any])
        #expect(function["name"] as? String == "read")
        let parameters = try #require(function["parameters"] as? [String: Any])
        #expect(parameters["type"] as? String == "object")
    }
}
