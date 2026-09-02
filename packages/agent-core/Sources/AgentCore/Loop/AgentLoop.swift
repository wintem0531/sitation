import Domain
import Foundation
import RuntimeContracts
import SitationFoundation

/// loop 驱动。
///
/// 一轮 = 请求模型 → 消费流 → 若有工具提议则过 gate、执行、把结果回灌 transcript →
/// 再请求模型。收尾条件是模型以 `.endTurn` 停止，或达到 `maxTurns`。
///
/// 状态不存在这里：每一步的结论都先经 `EventJournal` 落成事件，phase 由
/// `LoopState.rebuild(from:)` 从事件流导出。loop 自己只持有本轮的 messages——
/// 崩溃后靠 `rebuild` 恢复，而不是靠这个对象活着。
public struct AgentLoop: Sendable {
    /// 上界存在的理由不是省钱，是防止模型在工具失败后无限重试同一步。
    /// 达到上界发 `runPaused` 而非 `runFailed`：这是可恢复位置，用户可以续跑。
    public static let defaultMaxTurns = 16

    private let provider: any ModelProvider
    private let registry: ToolRegistry
    private let journal: EventJournal
    private let gate: any PermissionGate
    private let context: ToolContext
    private let systemPrompt: String
    private let maxTurns: Int

    public init(
        provider: any ModelProvider,
        registry: ToolRegistry,
        journal: EventJournal,
        gate: any PermissionGate,
        context: ToolContext,
        systemPrompt: String,
        maxTurns: Int = AgentLoop.defaultMaxTurns
    ) {
        self.provider = provider
        self.registry = registry
        self.journal = journal
        self.gate = gate
        self.context = context
        self.systemPrompt = systemPrompt
        self.maxTurns = maxTurns
    }

    /// 跑一整支，直到模型收尾或停在可恢复位置。返回终态 projection。
    ///
    /// `priorMessages` 是同一会话中此前已解析好的消息。之所以由调用方传入而不是由 loop
    /// 自己从 `journal` 重建：transcript 里的条目只有 digest 与角色，无法还原 assistant
    /// 那一轮提议过哪些工具调用（`ModelMessage.toolCalls`），据它重建会产出引用不上
    /// tool_use 的 tool_result。恢复中断的支走 `AgentCore.resume`，那条路径刻意只重建
    /// projection 给用户看，不自动续跑。
    @discardableResult
    public func run(userMessage: String, priorMessages: [ModelMessage] = []) async throws -> LoopState {
        let messageObject = try await journal.store(
            text: userMessage,
            origin: .userAttachment,
            logicalName: "user-message.txt"
        )
        try await journal.append(.userMessageAdded(
            messageID: TypedID<UserMessageScope>.generate().rawValue,
            contentObject: messageObject
        ))

        var messages = priorMessages + [ModelMessage(role: .user, text: userMessage)]
        let budget = ContextBudget(limitTokens: provider.contextWindowTokens)

        for turn in 1...max(1, maxTurns) {
            messages = try await compactIfNeeded(messages, budget: budget)
            if budget.stillExceeds(messages) {
                try await journal.append(.contextBudgetExceeded(
                    requiredTokens: budget.estimateTokens(of: messages),
                    limitTokens: budget.limitTokens
                ))
                return try await journal.currentState()
            }

            let outcome = try await requestModel(messages: messages, attempt: turn)
            // 工具提议随 assistant 消息一并入 transcript：下一轮的 tool 结果要引用它们，
            // 只记文本会让 provider 无法重建 tool_use ↔ tool_result 的对应关系。
            if !outcome.text.isEmpty || !outcome.toolCalls.isEmpty {
                messages.append(ModelMessage(
                    role: .assistant,
                    text: outcome.text,
                    toolCalls: outcome.toolCalls
                ))
            }

            guard !outcome.toolCalls.isEmpty else {
                try await journal.append(.runCompleted)
                return try await journal.currentState()
            }

            for proposal in outcome.toolCalls {
                let settled = try await execute(proposal)
                switch settled {
                case let .text(text):
                    messages.append(ModelMessage(role: .tool, text: text, stepID: proposal.stepID))
                case .halted:
                    return try await journal.currentState()
                }
            }
        }

        try await journal.append(.runPaused(reason: "达到单支最大轮数 \(maxTurns)，未收尾"))
        return try await journal.currentState()
    }

    // MARK: - 模型

    private struct ModelOutcome {
        var text: String
        var toolCalls: [ToolCall]
        var stopReason: ModelCompletion.StopReason
    }

    private func requestModel(messages: [ModelMessage], attempt: Int) async throws -> ModelOutcome {
        let requestID = TypedID<ModelRequestScope>.generate().rawValue
        // prompt 落盘前必经脱敏，这是它进内容寻址存储的唯一路径。
        let promptObject = try await journal.store(
            text: renderPromptForAudit(messages: messages),
            origin: .commandOutput,
            logicalName: "\(requestID).prompt.txt"
        )
        try await journal.append(.modelRequestStarted(requestID: requestID, promptObject: promptObject))

        var text = ""
        var proposals: [(toolName: String, argumentsJSON: Data)] = []
        var completion: ModelCompletion?

        let stream = provider.send(ModelRequest(
            requestID: requestID,
            messages: messages,
            tools: registry.specs,
            systemPrompt: systemPrompt
        ))
        for try await event in stream {
            switch event {
            case let .textDelta(delta):
                text += delta
            case let .toolCallProposed(toolName, argumentsJSON):
                proposals.append((toolName, argumentsJSON))
            case let .completed(value):
                completion = value
            }
        }

        let responseObject = try await journal.store(
            text: text,
            origin: .commandOutput,
            logicalName: "\(requestID).response.txt"
        )
        try await journal.append(.modelResponseCompleted(
            requestID: requestID,
            responseObject: responseObject,
            usage: completion?.usage
        ))

        // stepID 在提议时分配，之后该 step 的全部事件都归属到它。
        var calls: [ToolCall] = []
        for proposal in proposals {
            let stepID = StepID.generate()
            let argumentsObject = try await journal.store(
                data: proposal.argumentsJSON,
                mimeType: "application/json",
                origin: .commandOutput,
                logicalName: "step-\(stepID.rawValue).arguments.json"
            )
            try await journal.append(.toolCallProposed(
                stepID: stepID,
                toolName: proposal.toolName,
                argumentsObject: argumentsObject
            ))
            calls.append(ToolCall(
                stepID: stepID,
                toolName: proposal.toolName,
                argumentsJSON: proposal.argumentsJSON
            ))
        }

        return ModelOutcome(
            text: text,
            toolCalls: calls,
            stopReason: completion?.stopReason ?? .endTurn
        )
    }

    /// 仅供审计对象使用的 prompt 文本渲染。
    ///
    /// 不是发给 provider 的 wire format——那由各家 provider 自己翻译。这里只为
    /// 让事件流里的 `promptObject` 人可读，因此格式可以随时改，不构成契约。
    private func renderPromptForAudit(messages: [ModelMessage]) -> String {
        var lines = ["[system]", systemPrompt]
        for message in messages {
            lines.append("[\(message.role.rawValue)]")
            if !message.text.isEmpty { lines.append(message.text) }
            // 工具提议也要落进审计文本：否则"assistant 这一轮只提议了工具、没说话"
            // 在事件流里会呈现为一段空内容，看不出模型当时想做什么。
            for call in message.toolCalls {
                let arguments = String(decoding: call.argumentsJSON, as: UTF8.self)
                lines.append("[tool-call \(call.toolName) step=\(call.stepID.rawValue)] \(arguments)")
            }
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - 工具

    private enum SettledCall {
        case text(String)
        /// 停在可恢复位置：权限被拒、工具不存在、工具失败。不继续下一轮。
        case halted
    }

    private func execute(_ call: ToolCall) async throws -> SettledCall {
        guard let tool = registry.tool(named: call.toolName) else {
            try await journal.append(.toolCallFailed(
                stepID: call.stepID,
                reason: "没有名为 \(call.toolName) 的工具"
            ))
            return .halted
        }

        // 权限判定严格位于 invoke 之前，中间没有任何可绕过的路径。
        let decision = await gate.decide(call, spec: tool.spec, context: context)
        let grants: PermissionGrantSnapshot
        switch decision {
        case let .granted(snapshot):
            grants = snapshot
            let grantDigest = try await journal.store(
                text: "grant=\(snapshot.grantID.rawValue) 能力=\(snapshot.allowedCapabilities.sorted().joined(separator: ","))",
                origin: .commandOutput,
                logicalName: "step-\(call.stepID.rawValue).grant.txt"
            )
            try await journal.append(.permissionGranted(stepID: call.stepID, grantDigest: grantDigest))
        case let .denied(reason):
            // 被拒时不产生 toolCallStarted，因此也不会有 commandStarted。
            try await journal.append(.permissionDenied(stepID: call.stepID, reason: reason))
            return .halted
        }

        try await journal.append(.toolCallStarted(stepID: call.stepID))

        let granted = ToolContext(
            sessionID: context.sessionID,
            runID: context.runID,
            cwd: context.cwd,
            environment: context.environment,
            grants: grants,
            mounts: context.mounts
        )

        let result: ToolResult
        do {
            result = try await tool.invoke(call, context: granted)
        } catch {
            // 抛错同样要收尾，否则这个 step 在事件流里成为悬挂 step，
            // 恢复时会被判为"可能已产生副作用"而需要人工确认。
            try await journal.append(.toolCallFailed(
                stepID: call.stepID,
                reason: "\(tool.spec.name) 抛错：\(error)"
            ))
            return .halted
        }

        switch result.outcome {
        case let .ok(contentObject):
            try await journal.append(.toolCallCompleted(
                stepID: call.stepID,
                resultObject: contentObject
            ))
            return .text(try await journal.text(of: contentObject))
        case let .failed(reason):
            try await journal.append(.toolCallFailed(stepID: call.stepID, reason: reason))
            return .halted
        }
    }

    // MARK: - compact

    private func compactIfNeeded(_ messages: [ModelMessage], budget: ContextBudget) async throws -> [ModelMessage] {
        guard budget.needsCompaction(messages) else { return messages }
        let (toSummarize, kept) = budget.split(messages)
        guard !toSummarize.isEmpty else { return messages }

        // 本轮的归纳是机械截断式的：保留角色与首行。真正的模型归纳要多一次
        // provider 往返，而 compact 触发时上下文已经紧张，再塞一次请求会加剧问题。
        // 换成模型归纳是后续可替换点，事件形状不变。
        let summary = toSummarize
            .map { "[\($0.role.rawValue)] \($0.text.prefix(200))" }
            .joined(separator: "\n")
        let summaryObject = try await journal.store(
            text: summary,
            origin: .commandOutput,
            logicalName: "compact-summary.txt"
        )
        let state = try await journal.currentState()
        guard let through = state.lastEventID else { return messages }
        try await journal.append(.contextCompacted(
            throughEventID: through,
            summaryObject: summaryObject
        ))

        return [ModelMessage(role: .assistant, text: summary)] + kept
    }
}

/// ID 域标签，命名沿用 `Identifiers.swift` 里既有的 `...Scope` 约定。
public enum UserMessageScope: Sendable {}
public enum ModelRequestScope: Sendable {}
