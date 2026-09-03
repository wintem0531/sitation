import Foundation
import SitationFoundation

/// OpenAI Chat Completions 兼容协议的请求编码。
///
/// 这一层与网络传输分开，便于用纯 JSON 测试锁定消息、工具调用与工具结果的配对。
public struct OpenAIWireFormat: Sendable {
    public let modelID: String
    public let maxOutputTokens: Int

    public init(modelID: String, maxOutputTokens: Int) {
        self.modelID = modelID
        self.maxOutputTokens = maxOutputTokens
    }

    public static func toolCallID(for stepID: StepID) -> String {
        "step_\(stepID.rawValue)"
    }

    public func requestBody(for request: ModelRequest, stream: Bool) throws -> Data {
        var messages: [[String: Any]] = []
        if !request.systemPrompt.isEmpty {
            messages.append(["role": "system", "content": request.systemPrompt])
        }
        messages.append(contentsOf: try encodedMessages(request.messages))

        var body: [String: Any] = [
            "model": modelID,
            "messages": messages,
            "stream": stream,
            "max_tokens": maxOutputTokens,
        ]
        if stream {
            body["stream_options"] = ["include_usage": true]
        }
        if !request.tools.isEmpty {
            body["tools"] = try request.tools.map(encodedTool)
        }
        return try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
    }

    func encodedMessages(_ source: [ModelMessage]) throws -> [[String: Any]] {
        var messages: [[String: Any]] = []
        for message in source {
            switch message.role {
            case .user:
                messages.append(["role": "user", "content": message.text])
            case .assistant:
                var encoded: [String: Any] = [
                    "role": "assistant",
                    "content": message.text.isEmpty ? NSNull() : message.text,
                ]
                if !message.toolCalls.isEmpty {
                    encoded["tool_calls"] = message.toolCalls.map { call in
                        [
                            "id": Self.toolCallID(for: call.stepID),
                            "type": "function",
                            "function": [
                                "name": call.toolName,
                                "arguments": String(decoding: call.argumentsJSON, as: UTF8.self),
                            ],
                        ]
                    }
                }
                if message.text.isEmpty && message.toolCalls.isEmpty { continue }
                messages.append(encoded)
            case .tool:
                guard let stepID = message.stepID else {
                    throw OpenAIProviderError.toolResultMissingStepID
                }
                messages.append([
                    "role": "tool",
                    "tool_call_id": Self.toolCallID(for: stepID),
                    "content": message.text,
                ])
            }
        }
        return messages
    }

    private func encodedTool(_ spec: ToolSpec) throws -> [String: Any] {
        [
            "type": "function",
            "function": [
                "name": spec.name,
                "description": spec.description,
                "parameters": try JSONSerialization.jsonObject(with: spec.parametersJSON),
            ],
        ]
    }
}
