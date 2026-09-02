import Domain
import Foundation
import SitationFoundation

/// Anthropic Messages API 的 wire format 转换。
///
/// 与网络传输分离成独立类型，因为这一层的正确性（工具调用如何配回结果、消息如何交替）
/// 只能靠断言 JSON 结构验证，而不是靠真的发一次请求。
///
/// 对应 `POST /v1/messages`，headers 为 `x-api-key` / `anthropic-version` / `content-type`，
/// 请求体字段 `model` / `max_tokens` / `system` / `messages` / `tools` / `stream`。
public struct AnthropicWireFormat: Sendable {
    /// API 版本头。写死是对的：它是契约版本而非用户配置，
    /// 换版本必然伴随字段变化，须与代码一起改。
    public static let apiVersion = "2023-06-01"

    public let modelID: String
    public let maxOutputTokens: Int

    public init(modelID: String, maxOutputTokens: Int) {
        self.modelID = modelID
        self.maxOutputTokens = maxOutputTokens
    }

    /// 工具调用在 wire 上的 id。
    ///
    /// 由 stepID 派生而非沿用服务端返回的 `toolu_...`：API 只校验同一请求内
    /// tool_use 与 tool_result 的 id 互相对得上，不要求复用它上一轮生成的值。
    /// 由 stepID 派生使这条引用关系在事件流里可直接对照，排查时不必再做一层映射。
    public static func toolUseID(for stepID: StepID) -> String {
        "step_\(stepID.rawValue)"
    }

    public func requestBody(for request: ModelRequest, stream: Bool) throws -> Data {
        var body: [String: Any] = [
            "model": modelID,
            "max_tokens": maxOutputTokens,
            "messages": try encodedMessages(request.messages),
            "stream": stream,
        ]
        if !request.systemPrompt.isEmpty {
            body["system"] = request.systemPrompt
        }
        if !request.tools.isEmpty {
            body["tools"] = try request.tools.map(encodedTool)
        }
        // sortedKeys 使同一请求体逐字节可复现，便于测试断言与差异比对。
        return try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
    }

    private func encodedTool(_ spec: ToolSpec) throws -> [String: Any] {
        // parametersJSON 是已写好的 JSON Schema，此处只解开再嵌入，不做校验：
        // 契约层的 schema 本轮不引入校验引擎，提前解析只会把一个本该由服务端
        // 明确报出的错，变成本地一个含义模糊的失败。
        let schema = try JSONSerialization.jsonObject(with: spec.parametersJSON)
        return [
            "name": spec.name,
            "description": spec.description,
            "input_schema": schema,
        ]
    }

    /// 把 transcript 翻成 API 的 messages 数组。
    ///
    /// 四条约束来自 API 本身：首条必须是 user；相邻消息角色不能重复；每个 tool_use
    /// 必须在紧随其后的那条 user 消息里被同 id 的 tool_result 应答；反之 tool_result
    /// 也必须指向前一条 assistant 里真实存在的 tool_use。
    ///
    /// 后两条不是理论问题。`ContextBudget.split` 按条数截断，会切在 assistant 与它的
    /// tool 结果之间，于是 compact 后的 transcript 可能只剩引用不上的 tool_result；
    /// 权限被拒或工具抛错时 loop 停在 `.recoverable`，那条 assistant 的 tool_use
    /// 则永远等不到结果。两种孤儿都会让 API 直接 400，因此在此处补齐：
    /// 缺结果的补一条说明未执行的 tool_result，缺调用的降级为普通文本。
    /// 两种降级都保留原文，不静默丢内容。
    func encodedMessages(_ messages: [ModelMessage]) throws -> [[String: Any]] {
        var wire: [[String: Any]] = []

        /// 当前 assistant 消息提议、尚未收到结果的 tool_use id（保序，用于生成占位结果）。
        var openToolUseIDs: [String] = []
        /// 已就位的 tool_result 块，按 openToolUseIDs 的顺序拼装。
        var toolResults: [String: [String: Any]] = [:]
        /// 引用不上任何 open tool_use 的孤儿结果，降级为文本。
        var orphanTexts: [String] = []

        /// 收束一组「assistant + 它的工具结果」，把 user 侧那条消息写出去。
        func closeGroup() {
            var content: [[String: Any]] = []
            for id in openToolUseIDs {
                if let block = toolResults[id] {
                    content.append(block)
                } else {
                    // 这一步没跑完就停了（权限被拒、工具抛错、进程中断）。
                    // 明说未执行，而不是编一个空结果假装成功。
                    content.append([
                        "type": "tool_result",
                        "tool_use_id": id,
                        "content": "该步骤未执行完成（权限被拒、工具失败或运行中断）。",
                        "is_error": true,
                    ])
                }
            }
            for text in orphanTexts {
                content.append(["type": "text", "text": text])
            }
            openToolUseIDs = []
            toolResults = [:]
            orphanTexts = []
            guard !content.isEmpty else { return }
            // 并进尾部那条 user 而不是新起一条：中间那条 assistant 可能因内容为空
            // 被跳过，此时新起一条会产生相邻 user，同样被 API 拒。
            if wire.last?["role"] as? String == "user",
               var existing = wire.last?["content"] as? [[String: Any]] {
                existing.append(contentsOf: content)
                wire[wire.count - 1]["content"] = existing
                return
            }
            wire.append(["role": "user", "content": content])
        }

        for message in messages {
            switch message.role {
            case .user:
                orphanTexts.append(message.text)
                closeGroup()

            case .assistant:
                closeGroup()
                var content: [[String: Any]] = []
                if !message.text.isEmpty {
                    content.append(["type": "text", "text": message.text])
                }
                for call in message.toolCalls {
                    let id = Self.toolUseID(for: call.stepID)
                    content.append([
                        "type": "tool_use",
                        "id": id,
                        "name": call.toolName,
                        "input": try JSONSerialization.jsonObject(with: call.argumentsJSON),
                    ])
                    openToolUseIDs.append(id)
                }
                // 内容全空的 assistant 消息会被 API 拒绝。它的来源是一轮既无文本
                // 又无工具提议的响应，跳过比补一个占位文本诚实。
                guard !content.isEmpty else { continue }
                wire.append(["role": "assistant", "content": content])

            case .tool:
                guard let stepID = message.stepID else {
                    throw AnthropicProviderError.toolResultMissingStepID
                }
                let id = Self.toolUseID(for: stepID)
                if openToolUseIDs.contains(id) {
                    toolResults[id] = [
                        "type": "tool_result",
                        "tool_use_id": id,
                        "content": message.text,
                    ]
                } else {
                    // 提议那条 assistant 已被 compact 归纳掉，id 无处可指。
                    orphanTexts.append("[此前步骤 \(stepID.rawValue) 的结果]\n\(message.text)")
                }
            }
        }
        closeGroup()

        // 首条必须是 user。compact 之后 transcript 以 summary（assistant 角色）起头，
        // 直接发会被拒。补的这条明说自己是压缩产物，不伪装成用户发言。
        if let first = wire.first, first["role"] as? String != "user" {
            wire.insert([
                "role": "user",
                "content": [["type": "text", "text": "（此前对话已压缩，以下为摘要续接）"]],
            ], at: 0)
        }
        return wire
    }
}

public enum AnthropicProviderError: Error, Hashable, Sendable, LocalizedError {
    case missingAPIKey
    case invalidBaseURL(String)
    /// tool 角色消息缺 stepID，无法生成 tool_use_id。这是装配错误而非用户错误。
    case toolResultMissingStepID
    /// HTTP 非 2xx。message 取自响应体的 `error.message`，
    /// 不含请求头，因此不会把 API key 带进错误文本。
    case httpFailure(status: Int, message: String)
    /// SSE 流中的 `event: error`。
    case streamError(type: String, message: String)
    case malformedEvent(String)

    public var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            "未配置 API key"
        case let .invalidBaseURL(text):
            "端点地址无法解析：\(text)"
        case .toolResultMissingStepID:
            "工具结果缺少 stepID，无法与调用配对"
        case let .httpFailure(status, message):
            message.isEmpty ? "请求失败（HTTP \(status)）" : "请求失败（HTTP \(status)）：\(message)"
        case let .streamError(type, message):
            "流式响应报错（\(type)）：\(message)"
        case let .malformedEvent(detail):
            "响应事件无法解析：\(detail)"
        }
    }
}
