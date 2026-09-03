import Domain
import Foundation
import RuntimeContracts
import SitationFoundation

/// 从 durable 事件与对象重建下一轮模型所需的完整 transcript。
///
/// 与 `LoopState.transcript` 不同，这里会还原 assistant 工具提议及 tool result 的配对，
/// 因而可在 App 重启后继续同一会话，而不依赖存活的内存数组。
public struct ConversationTranscriptBuilder: Sendable {
    private let artifacts: any ArtifactStore

    public init(artifacts: any ArtifactStore) {
        self.artifacts = artifacts
    }

    public func build(from events: [ExecutionEvent]) async -> [ModelMessage] {
        let ordered = events.sorted { $0.eventID.rawValue < $1.eventID.rawValue }
        var messages: [ModelMessage] = []
        var proposed: [StepID: ToolCall] = [:]

        for event in ordered {
            switch event.payload {
            case let .userMessageAdded(_, object):
                messages.append(ModelMessage(role: .user, text: await text(of: object)))

            case let .modelResponseCompleted(_, object, _):
                messages.append(ModelMessage(role: .assistant, text: await text(of: object)))

            case let .toolCallProposed(stepID, toolName, argumentsObject):
                let call = ToolCall(
                    stepID: stepID,
                    toolName: toolName,
                    argumentsJSON: await data(of: argumentsObject, fallback: Data("{}".utf8))
                )
                proposed[stepID] = call
                if let index = messages.indices.last, messages[index].role == .assistant {
                    let current = messages[index]
                    messages[index] = ModelMessage(
                        role: .assistant,
                        text: current.text,
                        toolCalls: current.toolCalls + [call]
                    )
                } else {
                    messages.append(ModelMessage(role: .assistant, text: "", toolCalls: [call]))
                }

            case let .toolCallCompleted(stepID, object):
                messages.append(ModelMessage(role: .tool, text: await text(of: object), stepID: stepID))
                proposed[stepID] = nil

            case let .permissionDenied(stepID, reason):
                guard proposed[stepID] != nil else { continue }
                messages.append(ModelMessage(role: .tool, text: "权限被拒：\(reason)", stepID: stepID))
                proposed[stepID] = nil

            case let .toolCallFailed(stepID, reason):
                guard proposed[stepID] != nil else { continue }
                messages.append(ModelMessage(role: .tool, text: "工具失败：\(reason)", stepID: stepID))
                proposed[stepID] = nil

            default:
                continue
            }
        }
        return messages
    }

    private func text(of digest: ContentDigest) async -> String {
        String(data: await data(of: digest, fallback: Data()), encoding: .utf8) ?? ""
    }

    private func data(of digest: ContentDigest, fallback: Data) async -> Data {
        (try? await artifacts.get(digest)) ?? fallback
    }
}
