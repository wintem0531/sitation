import AgentCore
import Domain
import Foundation
import RuntimeContracts
import RuntimeFake
import SitationFoundation
import Testing

/// loop 的事件纪律：payload 只放 digest、权限在 invoke 之前、悬挂步骤不重跑。
@Suite("Agent loop 事件序列与恢复语义")
struct AgentLoopTests {
    private let sessionID = SessionID("s1")
    private let runID = RunID("r1")

    /// 组装一套内存装配。每个测试独立一套，避免相互看见对方的事件。
    private func makeFixture(
        turns: [OfflineFakeProvider.ScriptedTurn],
        gate: any PermissionGate = AllowAllGate(),
        contextWindowTokens: Int = 8192
    ) async throws -> (
        loop: AgentLoop,
        events: MemoryEventStore,
        artifacts: MemoryArtifactStore,
        runtime: InMemoryRuntime
    ) {
        let artifacts = MemoryArtifactStore()
        let events = MemoryEventStore()
        let runtime = InMemoryRuntime()
        let journal = EventJournal(
            artifacts: artifacts,
            events: events,
            redactor: SecretRedactor(secrets: [:]),
            runID: runID,
            deviceID: DeviceID("d1")
        )
        let registry = ToolRegistry(tools: [BashTool(runtime: runtime, journal: journal)])

        let context = ToolContext(
            sessionID: sessionID,
            runID: runID,
            cwd: try GuestPath(space: .sessionWorkspace(sessionID)),
            environment: EnvironmentSnapshot(variables: [:]),
            grants: PermissionGrantSnapshot(grantID: PermissionGrantID("g0"), allowedCapabilities: []),
            mounts: []
        )
        let loop = AgentLoop(
            provider: OfflineFakeProvider(contextWindowTokens: contextWindowTokens, turns: turns),
            registry: registry,
            journal: journal,
            gate: gate,
            context: context,
            systemPrompt: "你是测试用的 agent。"
        )
        return (loop, events, artifacts, runtime)
    }

    // MARK: - 单轮

    @Test("纯文本单轮：事件序列完整，且没有任何 payload 内联正文")
    func singleTurnEmitsDigestOnlyPayloads() async throws {
        let fixture = try await makeFixture(turns: [.text("已了解，无需动用工具。")])
        let state = try await fixture.loop.run(userMessage: "帮我看一眼")

        #expect(state.phase == .completed)

        let payloads = await fixture.events.allPayloads()
        #expect(payloads.count == 4)
        guard case .userMessageAdded = payloads[0] else {
            Issue.record("第 1 个事件应为 userMessageAdded，实际为 \(payloads[0])")
            return
        }
        guard case .modelRequestStarted = payloads[1] else {
            Issue.record("第 2 个事件应为 modelRequestStarted，实际为 \(payloads[1])")
            return
        }
        guard case let .modelResponseCompleted(_, responseObject, _) = payloads[2] else {
            Issue.record("第 3 个事件应为 modelResponseCompleted，实际为 \(payloads[2])")
            return
        }
        guard case .runCompleted = payloads[3] else {
            Issue.record("第 4 个事件应为 runCompleted，实际为 \(payloads[3])")
            return
        }

        // 正文必须只经 digest 引用：事件里拿到的是 digest，内容得回 store 才取到。
        let text = await fixture.artifacts.storedText(responseObject)
        #expect(text == "已了解，无需动用工具。")
    }

    // MARK: - 工具闭环

    @Test("工具调用闭环：提议 → 授权 → 开始 → 命令 → 收尾，顺序固定")
    func toolCallRoundTripEmitsOrderedEvents() async throws {
        let arguments = Data(#"{"script":"echo hi"}"#.utf8)
        let fixture = try await makeFixture(turns: [
            .toolUse(BashTool.toolName, argumentsJSON: arguments, preface: "我先跑一条命令。"),
            .text("命令已执行完毕。"),
        ])
        await fixture.runtime.setDefaultScript(
            InMemoryRuntime.Script(stdout: Data("hi\n".utf8), outcome: .exit(code: 0))
        )
        _ = try await fixture.runtime.boot(configuration: RuntimeConfiguration(sessionID: sessionID))

        let state = try await fixture.loop.run(userMessage: "跑个 echo")
        #expect(state.phase == .completed)

        let names = await fixture.events.allPayloads().map(\.caseName)
        #expect(names == [
            "userMessageAdded",
            "modelRequestStarted",
            "modelResponseCompleted",
            "toolCallProposed",
            "permissionGranted",
            "toolCallStarted",
            "commandStarted",
            "stdoutChunk",
            "commandExited",
            "toolCallCompleted",
            "modelRequestStarted",
            "modelResponseCompleted",
            "runCompleted",
        ])
    }

    @Test("权限被拒时不产生 commandStarted，工具 handler 根本没被调用")
    func deniedPermissionNeverReachesHandler() async throws {
        let arguments = Data(#"{"script":"rm -rf /"}"#.utf8)
        let fixture = try await makeFixture(
            turns: [.toolUse(BashTool.toolName, argumentsJSON: arguments)],
            gate: DenyAllGate()
        )
        _ = try await fixture.runtime.boot(configuration: RuntimeConfiguration(sessionID: sessionID))

        let state = try await fixture.loop.run(userMessage: "清空磁盘")

        let names = await fixture.events.allPayloads().map(\.caseName)
        #expect(names.contains("permissionDenied"))
        #expect(!names.contains("commandStarted"))
        #expect(!names.contains("toolCallStarted"))
        if case .recoverable = state.phase {} else {
            Issue.record("被拒后应停在 .recoverable，实际为 \(state.phase)")
        }
    }

    // MARK: - 恢复

    @Test("事件流截断在 toolCallStarted 之后：判为悬挂而非重跑")
    func danglingStepBecomesRecoverable() async throws {
        let arguments = Data(#"{"script":"echo hi"}"#.utf8)
        let fixture = try await makeFixture(turns: [
            .toolUse(BashTool.toolName, argumentsJSON: arguments),
            .text("完成。"),
        ])
        await fixture.runtime.setDefaultScript(InMemoryRuntime.Script(outcome: .exit(code: 0)))
        _ = try await fixture.runtime.boot(configuration: RuntimeConfiguration(sessionID: sessionID))
        _ = try await fixture.loop.run(userMessage: "跑个 echo")

        let all = await fixture.events.allEvents()
        guard let startedAt = all.firstIndex(where: { $0.payload.caseName == "toolCallStarted" }) else {
            Issue.record("装配未产生 toolCallStarted")
            return
        }
        let truncated = Array(all[...startedAt])
        let state = LoopState.rebuild(from: truncated, runID: runID)

        if case let .recoverable(reason) = state.phase {
            #expect(reason.contains("已开始但无收尾事件"))
        } else {
            Issue.record("截断在 toolCallStarted 后应为 .recoverable，实际为 \(state.phase)")
        }

        // 完整事件流则不应判悬挂——同一条规则不能把正常收尾也误判。
        #expect(LoopState.rebuild(from: all, runID: runID).phase == .completed)
    }

    @Test("同一批事件 append 两次，第二批全部落进去重集合")
    func repeatedAppendIsIdempotent() async throws {
        let fixture = try await makeFixture(turns: [.text("好。")])
        _ = try await fixture.loop.run(userMessage: "问一句")

        let all = await fixture.events.allEvents()
        let again = try await fixture.events.append(all)
        #expect(again.appendedEventIDs.isEmpty)
        #expect(Set(again.deduplicatedEventIDs) == Set(all.map(\.eventID)))
    }
}
