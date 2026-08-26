import AgentCore
import Domain
import Foundation
import RuntimeContracts
import RuntimeFake
import SitationFoundation
import Testing

/// `AgentCore` 的装配职责。
///
/// 渐进披露的实际效果要在**装配后的 prompt** 上验：`Skill.summaryLine` 自己短，
/// 不等于 `makeLoop` 没把正文一起塞进 system prompt。审计 prompt 对象里可直接看到。
@Suite("AgentCore 装配与 prompt 渐进披露")
struct AssemblyTests {
    private let sessionID = SessionID("s1")
    private let runID = RunID("r1")

    private func makeCore(
        artifacts: MemoryArtifactStore,
        events: MemoryEventStore,
        filesystem: MemoryFilesystem,
        runtime: InMemoryRuntime
    ) -> AgentCore {
        AgentCore(
            runtime: runtime,
            filesystem: filesystem,
            capabilities: EmptyCapabilities(),
            artifacts: artifacts,
            events: events
        )
    }

    @Test("内置工具集恰好 5 个，每个对应一个端口而非一种便利")
    func builtinToolsAreFive() async throws {
        let artifacts = MemoryArtifactStore()
        let events = MemoryEventStore()
        let core = makeCore(
            artifacts: artifacts,
            events: events,
            filesystem: MemoryFilesystem(artifacts: artifacts),
            runtime: InMemoryRuntime()
        )
        let journal = core.journal(
            runID: runID,
            deviceID: DeviceID("d1"),
            redactor: SecretRedactor(secrets: [:])
        )

        let names = core.builtinTools(journal: journal).specs.map(\.name)

        #expect(names == ["bash", "edit", "host", "read", "write"])
    }

    @Test("装配后的 system prompt 含 skill 摘要行，但不含 SKILL.md 正文")
    func assembledPromptOmitsSkillBody() async throws {
        let artifacts = MemoryArtifactStore()
        let events = MemoryEventStore()
        let filesystem = MemoryFilesystem(artifacts: artifacts)
        let runtime = InMemoryRuntime()
        _ = try await runtime.boot(configuration: RuntimeConfiguration(sessionID: sessionID))

        await filesystem.seed(
            try GuestPath(space: .globalSkills, relativePath: "pdf-extract/SKILL.md"),
            contents: """
            ---
            name: pdf-extract
            description: 从 PDF 抽取文本并转 markdown
            ---

            用 pdftotext-layout-详细步骤 转纯文本
            """
        )

        let core = makeCore(artifacts: artifacts, events: events, filesystem: filesystem, runtime: runtime)
        let journal = core.journal(
            runID: runID,
            deviceID: DeviceID("d1"),
            redactor: SecretRedactor(secrets: [:])
        )
        let skill = try #require(try await core.skillCatalog().load(name: "pdf-extract"))

        let loop = core.makeLoop(
            provider: OfflineFakeProvider(turns: [.text("好。")]),
            journal: journal,
            gate: AllowAllGate(),
            context: ToolContext(
                sessionID: sessionID,
                runID: runID,
                cwd: try GuestPath(space: .sessionWorkspace(sessionID)),
                environment: EnvironmentSnapshot(variables: [:]),
                grants: PermissionGrantSnapshot(grantID: PermissionGrantID("g0"), allowedCapabilities: [])
            ),
            systemPrompt: "你是测试用的 agent。",
            skills: [skill]
        )

        _ = try await loop.run(userMessage: "帮我转个 PDF")

        // 审计 prompt 对象是常驻 prompt 的可观测形态。
        let prompts = await artifacts.allStoredText().filter { $0.contains("[system]") }
        #expect(!prompts.isEmpty)
        for prompt in prompts {
            #expect(prompt.contains("从 PDF 抽取文本并转 markdown"), "摘要行应进常驻 prompt")
            #expect(!prompt.contains("pdftotext-layout-详细步骤"), "SKILL.md 正文不应进常驻 prompt")
        }
    }

    @Test("resume 只重建 projection，不自动续跑")
    func resumeRebuildsWithoutRunning() async throws {
        let artifacts = MemoryArtifactStore()
        let events = MemoryEventStore()
        let runtime = InMemoryRuntime()
        let core = makeCore(
            artifacts: artifacts,
            events: events,
            filesystem: MemoryFilesystem(artifacts: artifacts),
            runtime: runtime
        )
        let journal = core.journal(
            runID: runID,
            deviceID: DeviceID("d1"),
            redactor: SecretRedactor(secrets: [:])
        )

        // 造一个悬挂 step：只有 toolCallStarted，没有任何收尾事件。
        let stepID = StepID.generate()
        try await journal.append(.runCreated(sessionID: sessionID, parentCheckpoint: nil))
        try await journal.append(.toolCallStarted(stepID: stepID))

        let state = try await core.resume(runID: runID)

        guard case let .recoverable(reason) = state.phase else {
            Issue.record("悬挂 step 应判为 .recoverable，实际为 \(state.phase)")
            return
        }
        #expect(reason.contains("已开始但无收尾事件"))
        // 关键：resume 没有产生任何新事件，尤其没有重跑那个 step。
        let names = await events.allPayloads().map(\.caseName)
        #expect(names == ["runCreated", "toolCallStarted"])
    }
}
