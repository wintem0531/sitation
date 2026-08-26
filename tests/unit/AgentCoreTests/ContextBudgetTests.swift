import AgentCore
import Domain
import Foundation
import RuntimeContracts
import SitationFoundation
import Testing

/// 上下文预算的两个边界：该 compact 时发 `contextCompacted`，
/// compact 后仍超限时发 `contextBudgetExceeded` 并停在可恢复位置——不静默丢消息。
@Suite("上下文预算与压缩")
struct ContextBudgetTests {
    private let sessionID = SessionID("s1")
    private let runID = RunID("r1")

    @Test("阈值以下不压缩，越过阈值才压缩")
    func thresholdDecidesCompaction() {
        let budget = ContextBudget(limitTokens: 100)
        // estimateTokens = utf8 字节数 / 4，阈值为 limit 的 80%。
        let small = [ModelMessage(role: .user, text: String(repeating: "a", count: 40))] // 10 token
        let large = [ModelMessage(role: .user, text: String(repeating: "a", count: 400))] // 100 token

        #expect(budget.estimateTokens(of: small) == 10)
        #expect(!budget.needsCompaction(small))
        #expect(budget.needsCompaction(large))
        #expect(budget.stillExceeds(large) == false || budget.estimateTokens(of: large) > 100)
    }

    @Test("split 保留最近若干条，把最早那段交出去归纳")
    func splitKeepsRecent() {
        let budget = ContextBudget(limitTokens: 100)
        let messages = (1...10).map { ModelMessage(role: .user, text: "第 \($0) 条") }

        let (toSummarize, kept) = budget.split(messages, keepingRecent: 3)

        #expect(toSummarize.count == 7)
        #expect(kept.count == 3)
        #expect(kept.first?.text == "第 8 条")
        #expect(toSummarize.last?.text == "第 7 条")
    }

    @Test("消息数不足 keepingRecent 时原样返回，不产生空归纳")
    func splitIsNoopWhenShort() {
        let budget = ContextBudget(limitTokens: 100)
        let messages = [ModelMessage(role: .user, text: "只有一条")]

        let (toSummarize, kept) = budget.split(messages, keepingRecent: 4)

        #expect(toSummarize.isEmpty)
        #expect(kept.count == 1)
    }

    @Test("compact 后仍超限：发 contextBudgetExceeded 并停下，不静默截断")
    func exceedingBudgetHaltsExplicitly() async throws {
        let artifacts = MemoryArtifactStore()
        let events = MemoryEventStore()
        let journal = EventJournal(
            artifacts: artifacts,
            events: events,
            redactor: SecretRedactor(secrets: [:]),
            runID: runID,
            deviceID: DeviceID("d1")
        )
        // 上下文窗口设成 1 token，首条用户消息即超限，compact 也救不回来。
        let loop = AgentLoop(
            provider: OfflineFakeProvider(
                contextWindowTokens: 1,
                turns: [.text("不应该走到这里")]
            ),
            registry: ToolRegistry(tools: []),
            journal: journal,
            gate: AllowAllGate(),
            context: ToolContext(
                sessionID: sessionID,
                runID: runID,
                cwd: try GuestPath(space: .sessionWorkspace(sessionID)),
                environment: EnvironmentSnapshot(variables: [:]),
                grants: PermissionGrantSnapshot(grantID: PermissionGrantID("g0"), allowedCapabilities: [])
            ),
            systemPrompt: "测试"
        )

        let state = try await loop.run(userMessage: String(repeating: "很长的输入", count: 50))
        let names = await events.allPayloads().map(\.caseName)

        #expect(names.contains("contextBudgetExceeded"))
        // 关键：没有发出模型请求就停了，而不是硬着头皮把超限上下文发出去。
        #expect(!names.contains("modelRequestStarted"))
        #expect(state.phase != .completed)
    }
}
