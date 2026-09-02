import Domain
import Foundation
import RuntimeContracts
import SitationFoundation

/// 把事件流折成 `ConversationProjection`。
///
/// 独立于 `LoopState.rebuild` 的理由见 `ConversationItem` 的注释：两者服务的对象不同。
/// 但阶段判定不重复实现——`phase` 直接取 `LoopState.rebuild` 的结论。
///
/// 需要 `ArtifactStore` 是因为事件 payload 里只有 digest，而界面要显示文本。取回的是
/// **已脱敏**的内容：脱敏发生在 `EventJournal.store` 存入之前且不可逆，所以界面上看到的
/// 与事件流里记录的完全一致，不存在"界面显示明文、轨迹里是占位符"这种偏差。
public struct ConversationProjectionBuilder: Sendable {
    private let artifacts: any ArtifactStore

    public init(artifacts: any ArtifactStore) {
        self.artifacts = artifacts
    }

    public func build(from events: [ExecutionEvent], runID: RunID) async -> ConversationProjection {
        let ordered = events.sorted { $0.eventID.rawValue < $1.eventID.rawValue }
        var items: [ConversationItem] = []
        /// stepID -> items 下标。step 的状态要被后续事件就地更新，所以记住位置。
        var stepIndex: [StepID: Int] = [:]
        /// commandID -> stepID。stdout/stderr 事件只带 commandID，要挂回发起它的 step。
        var commandOwner: [CommandID: StepID] = [:]

        for event in ordered {
            switch event.payload {
            case let .userMessageAdded(messageID, contentObject):
                items.append(.userMessage(UserMessageItem(
                    id: messageID,
                    text: await text(of: contentObject),
                    recordedAt: event.recordedAt
                )))

            case .modelRequestStarted:
                // "正在请求模型"是阶段，不是时间线上的一项。它由 `phase` 表达
                // （`LoopState.rebuild` 会给出 `.streaming(requestID:)`），
                // 在这里再插一条"请求已发出"只会让时间线被过程噪音填满。
                continue

            case let .modelResponseCompleted(requestID, responseObject, usage):
                let resolved = await text(of: responseObject)
                // 纯工具轮的 assistant 文本为空。此时不产生气泡：空气泡在界面上是噪音，
                // 模型这一轮想做什么已经由紧随其后的 step 项表达了。
                guard !resolved.value.isEmpty || !resolved.isResolved else { continue }
                items.append(.assistantMessage(AssistantMessageItem(
                    id: event.eventID.rawValue,
                    requestID: requestID,
                    text: resolved,
                    usage: usage,
                    recordedAt: event.recordedAt
                )))

            case let .toolCallProposed(stepID, toolName, argumentsObject):
                stepIndex[stepID] = items.count
                items.append(.step(StepItem(
                    id: stepID.rawValue,
                    stepID: stepID,
                    toolName: toolName,
                    arguments: await text(of: argumentsObject),
                    state: .proposed,
                    result: nil,
                    output: "",
                    recordedAt: event.recordedAt
                )))

            case let .permissionGranted(stepID, _):
                // 已授权但还没 started，仍算 proposed：状态推进由 toolCallStarted 表达，
                // 这里提前置为 running 会让"授权后卡住"看起来像"正在执行"。
                _ = stepID

            case let .permissionDenied(stepID, reason):
                update(&items, stepIndex[stepID]) { $0.state = .permissionDenied(reason: reason) }

            case let .toolCallStarted(stepID):
                update(&items, stepIndex[stepID]) { $0.state = .running }

            case let .toolCallCompleted(stepID, resultObject):
                let resolved = await text(of: resultObject)
                update(&items, stepIndex[stepID]) {
                    $0.state = .completed
                    $0.result = resolved
                }

            case let .toolCallFailed(stepID, reason):
                update(&items, stepIndex[stepID]) { $0.state = .failed(reason: reason) }

            case let .commandStarted(stepID, commandID, _):
                commandOwner[commandID] = stepID

            case let .stdoutChunk(commandID, chunkObject, _):
                guard let stepID = commandOwner[commandID] else { continue }
                let chunk = await text(of: chunkObject)
                update(&items, stepIndex[stepID]) { $0.output += chunk.value }

            case let .stderrChunk(commandID, chunkObject, _):
                guard let stepID = commandOwner[commandID] else { continue }
                let chunk = await text(of: chunkObject)
                update(&items, stepIndex[stepID]) { $0.output += chunk.value }

            case let .commandExited(commandID, outcome):
                guard let stepID = commandOwner[commandID] else { continue }
                let description = Self.describe(outcome)
                update(&items, stepIndex[stepID]) { $0.exitStatus = description }

            case let .fileDeltaRecorded(stepID, changeSetDigest):
                // 变更集本体的解析（改了哪些文件）属于详情栏的能力，本轮不做。
                // 但"这一步动过文件"必须可见，否则界面会显得比实际发生的事更平静。
                update(&items, stepIndex[stepID]) {
                    $0.output += "\n[已记录文件变更集 \(changeSetDigest.hexValue.prefix(12))]"
                }

            case let .fileConflictDetected(path, _, _):
                items.append(.notice(NoticeItem(
                    id: event.eventID.rawValue,
                    kind: .blocking,
                    text: "文件冲突：\(path.absolutePath) 在本机与远端各有一份不同内容，两份都已保留，需要你选择。",
                    recordedAt: event.recordedAt
                )))

            case let .contextCompacted(_, summaryObject):
                let summary = await text(of: summaryObject)
                items.append(.notice(NoticeItem(
                    id: event.eventID.rawValue,
                    kind: .informational,
                    text: "上下文已压缩，此前内容以摘要形式继续参与对话：\n\(summary.value)",
                    recordedAt: event.recordedAt
                )))

            case let .contextBudgetExceeded(required, limit):
                items.append(.notice(NoticeItem(
                    id: event.eventID.rawValue,
                    kind: .blocking,
                    text: "上下文超出上限：需要约 \(required) tokens，上限 \(limit)。压缩后仍超限，这一轮未发出。",
                    recordedAt: event.recordedAt
                )))

            case let .packageGroupMissing(id, requiredVersion):
                items.append(.notice(NoticeItem(
                    id: event.eventID.rawValue,
                    kind: .blocking,
                    text: "缺少包组 \(id)@\(requiredVersion)，需要先下载后才能继续。",
                    recordedAt: event.recordedAt
                )))

            case let .providerFallback(from, to, reason):
                items.append(.notice(NoticeItem(
                    id: event.eventID.rawValue,
                    kind: .informational,
                    text: "模型已从 \(from) 切换到 \(to)：\(reason)",
                    recordedAt: event.recordedAt
                )))

            case let .runPaused(reason):
                items.append(.notice(NoticeItem(
                    id: event.eventID.rawValue,
                    kind: .blocking,
                    text: "已暂停：\(reason)",
                    recordedAt: event.recordedAt
                )))

            case let .runFailed(reason):
                items.append(.notice(NoticeItem(
                    id: event.eventID.rawValue,
                    kind: .blocking,
                    text: "已失败：\(reason)",
                    recordedAt: event.recordedAt
                )))

            case .runCreated, .environmentResolved, .checkpointCreated,
                 .runResumed, .runCompleted:
                // 收尾成功不产生提示项：界面上"最后一条消息之后什么都没有"本身就是收尾。
                continue
            }
        }

        let state = LoopState.rebuild(from: ordered, runID: runID)
        return ConversationProjection(
            runID: runID,
            items: items,
            phase: state.phase,
            usage: state.usage,
            lastEventID: state.lastEventID
        )
    }

    /// 就地更新一个 step 项。下标缺失（例如只同步到一半的事件流）时静默跳过：
    /// 为一个还没见到 `toolCallProposed` 的 stepID 造一个空 step 项，会让界面显示
    /// 一个工具名未知的步骤，那比暂时不显示更容易误导。
    private func update(
        _ items: inout [ConversationItem],
        _ index: Int?,
        _ mutate: (inout StepItem) -> Void
    ) {
        guard let index, index < items.count, case var .step(step) = items[index] else { return }
        mutate(&step)
        items[index] = .step(step)
    }

    private func text(of digest: ContentDigest) async -> ItemText {
        do {
            let data = try await artifacts.get(digest)
            guard let string = String(data: data, encoding: .utf8) else {
                // 二进制对象不在这里猜编码：显示"不是文本"比显示一段乱码更有用。
                return ItemText(value: "（\(data.count) 字节二进制内容）", isResolved: false)
            }
            return ItemText(value: string, isResolved: true)
        } catch {
            return .unavailable
        }
    }

    private static func describe(_ outcome: CommandOutcome) -> String {
        switch outcome {
        case let .exit(code): "退出码 \(code)"
        case let .signal(number): "被信号 \(number) 终止"
        case let .timedOut(after): "超时（\(after)）"
        case .cancelled: "已取消"
        }
    }
}
