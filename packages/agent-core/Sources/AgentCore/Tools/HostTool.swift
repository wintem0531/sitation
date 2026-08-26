import Domain
import Foundation
import RuntimeContracts
import SitationFoundation

/// 原生能力门面。
///
/// 一个工具覆盖全部 host capability，而不是每个 capability 生成一个工具：
/// manifest 是版本化且随平台变化的，逐个映射会让工具列表随设备漂移，模型就得
/// 按设备名分支——那正是 capability 协商要消除的东西。这里改为让模型先列举、
/// 再调用，可用集合由 `availableCapabilities()` 在运行时给出。
///
/// `source` 恒为 `.uiDirectTool`：agent 侧调用不是 shell façade。两条来源的权限
/// 判定相同，该字段只用于审计。
public struct HostTool: Tool {
    public static let toolName = "host"

    private let capabilities: any HostCapabilityPort
    private let journal: EventJournal

    public init(capabilities: any HostCapabilityPort, journal: EventJournal) {
        self.capabilities = capabilities
        self.journal = journal
    }

    public var spec: ToolSpec {
        ToolSpec(
            name: Self.toolName,
            description: """
            调用宿主原生能力。action 为 "list" 时列出当前设备可用的能力清单；\
            为 "invoke" 时执行指定能力，需给出 name、version 与 JSON 输入。
            """,
            parametersJSON: Data("""
            {"type":"object","properties":{\
            "action":{"type":"string","enum":["list","invoke"]},\
            "name":{"type":"string","description":"能力名，action 为 invoke 时必填"},\
            "version":{"type":"string","description":"能力版本，action 为 invoke 时必填"},\
            "input":{"type":"object","description":"符合该能力 inputSchema 的输入"}},\
            "required":["action"]}
            """.utf8),
            // 具体能力的权限由其 manifest 声明，这里取最严：调用前必须有 grant。
            permission: .grantRequired,
            hasExternalSideEffects: true
        )
    }

    public func invoke(_ call: ToolCall, context: ToolContext) async throws -> ToolResult {
        let arguments = try JSONDecoder().decode(Arguments.self, from: call.argumentsJSON)

        switch arguments.action {
        case .list:
            let manifests = await capabilities.availableCapabilities()
            let summary = manifests
                .map { "\($0.name)@\($0.version) 权限=\($0.permission.rawValue) 副作用=\($0.hasExternalSideEffects)" }
                .sorted()
                .joined(separator: "\n")
            let object = try await journal.store(
                text: summary.isEmpty ? "（当前设备无可用原生能力）" : summary,
                origin: .commandOutput,
                logicalName: "step-\(call.stepID.rawValue).capabilities"
            )
            return ToolResult(stepID: call.stepID, outcome: .ok(contentObject: object))

        case .invoke:
            guard let name = arguments.name, let version = arguments.version else {
                return ToolResult(stepID: call.stepID, outcome: .failed(reason: "invoke 需要 name 与 version"))
            }
            let available = await capabilities.availableCapabilities()
            guard available.contains(where: { $0.name == name && $0.version == version }) else {
                return ToolResult(
                    stepID: call.stepID,
                    outcome: .failed(reason: "当前设备没有 \(name)@\(version)，先用 action=list 查看可用能力")
                )
            }

            let inputJSON = try JSONEncoder().encode(arguments.input ?? [:])
            let inputObject = try await journal.store(
                data: inputJSON,
                mimeType: "application/json",
                origin: .commandOutput,
                logicalName: "step-\(call.stepID.rawValue).input.json"
            )
            let result = try await capabilities.invoke(
                HostCapabilityInvocation(
                    capabilityName: name,
                    capabilityVersion: version,
                    sessionID: context.sessionID,
                    stepID: call.stepID,
                    inputObject: inputObject,
                    source: .uiDirectTool
                ),
                grants: context.grants
            )
            return ToolResult(stepID: call.stepID, outcome: .ok(contentObject: result.outputObject))
        }
    }

    private struct Arguments: Decodable {
        let action: Action
        let name: String?
        let version: String?
        let input: [String: JSONValue]?

        enum Action: String, Decodable {
            case list, invoke
        }
    }
}

/// 最小 JSON 值表示。只为把模型给的 input 原样转发给 capability handler，
/// 不做 schema 校验——契约层的 schema 只以 digest 出现，本轮不引入 schema 引擎。
enum JSONValue: Hashable, Sendable, Codable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case null
    case array([JSONValue])
    case object([String: JSONValue])

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else {
            self = .object(try container.decode([String: JSONValue].self))
        }
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case let .bool(value): try container.encode(value)
        case let .number(value): try container.encode(value)
        case let .string(value): try container.encode(value)
        case let .array(value): try container.encode(value)
        case let .object(value): try container.encode(value)
        }
    }
}
