import AgentCore
import Domain
import Foundation
import RuntimeContracts
import RuntimeFake
import SitationFoundation
import Testing

/// 事件流卫生：把一整支跑完后的事件序列化，逐条检查三条硬约束。
///
/// 这是计划里的端到端核查，做成测试而非一次性脚本——这三条约束会被日后每个新
/// 工具、每个新事件重新挑战一次，人工核查一次不构成防线。
@Suite("事件流卫生：digest-only、无宿主路径、secret 只留 slot 名")
struct EventStreamHygieneTests {
    private let sessionID = SessionID("s1")
    private let runID = RunID("r1")

    /// 一次带工具调用的完整往返，返回序列化后的事件流与用到的对象存储。
    private func runFullTurn() async throws -> (json: String, artifacts: MemoryArtifactStore, events: MemoryEventStore) {
        let artifacts = MemoryArtifactStore()
        let events = MemoryEventStore()
        let runtime = InMemoryRuntime()
        _ = try await runtime.boot(configuration: RuntimeConfiguration(sessionID: sessionID))
        await runtime.setDefaultScript(InMemoryRuntime.Script(
            stdout: Data("已写入 /sitation/session/s1/workspace/out.txt\n".utf8),
            outcome: .exit(code: 0)
        ))

        let journal = EventJournal(
            artifacts: artifacts,
            events: events,
            // 登记一个 secret，检查它在轨迹里只以 slot 名出现。
            redactor: SecretRedactor(secrets: [
                SecretSlot(name: "provider.anthropic.api-key"): "sk-ant-secret-value-0123456789"
            ]),
            runID: runID,
            deviceID: DeviceID("d1")
        )

        let loop = AgentLoop(
            provider: OfflineFakeProvider(turns: [
                .toolUse("bash", argumentsJSON: Data(#"{"script":"echo hi"}"#.utf8), preface: "先看一下。"),
                .text("完成。"),
            ]),
            registry: ToolRegistry(tools: [BashTool(runtime: runtime, journal: journal)]),
            journal: journal,
            gate: AllowAllGate(),
            context: ToolContext(
                sessionID: sessionID,
                runID: runID,
                cwd: try GuestPath(space: .sessionWorkspace(sessionID)),
                environment: EnvironmentSnapshot(variables: ["PATH": "/usr/bin:/bin"]),
                grants: PermissionGrantSnapshot(
                    grantID: PermissionGrantID("g0"),
                    allowedCapabilities: ["shell.execute"]
                )
            ),
            systemPrompt: "你是测试用的 agent。"
        )

        // 用户消息里带上 secret 明文，看它会不会漏进对象存储。
        _ = try await loop.run(userMessage: "用 sk-ant-secret-value-0123456789 调一下接口")

        // 先确认这一支真的跑通了。否则工具一失败，下面三条"不含某字符串"的断言
        // 会因为正文从未产生而全部空过——这道防线是被一次空过换来的。
        let names = await events.allPayloads().map(\.caseName)
        #expect(names.contains("toolCallCompleted"), "工具未跑通，卫生检查会空过：\(names)")
        #expect(!names.contains("toolCallFailed"))
        #expect(names.contains("stdoutChunk"))

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        let all = await events.allEvents()
        let json = String(decoding: try encoder.encode(all), as: UTF8.self)
        return (json, artifacts, events)
    }

    @Test("事件 payload 不内联任何正文，正文一律以 sha256 digest 引用")
    func payloadsCarryOnlyDigests() async throws {
        let (json, _, _) = try await runFullTurn()

        // 正文若被内联，这些字符串会出现在事件流里。
        #expect(!json.contains("echo hi"))
        #expect(!json.contains("先看一下"))
        #expect(!json.contains("完成。"))
        #expect(json.contains("sha256:"))
    }

    @Test("事件流不含宿主绝对路径，只含 /sitation/ 下的 guest 路径")
    func noHostAbsolutePaths() async throws {
        let (json, _, _) = try await runFullTurn()

        for prefix in ["/Users/", "/private/var/", "/var/folders/", "/Library/", "file:///"] {
            #expect(!json.contains(prefix), "事件流出现宿主路径前缀 \(prefix)")
        }
    }

    @Test("secret 明文不进事件流、也不进内容寻址存储，只留 slot 名")
    func secretsAppearOnlyAsSlotNames() async throws {
        let (json, artifacts, _) = try await runFullTurn()
        let secret = "sk-ant-secret-value-0123456789"

        #expect(!json.contains(secret))

        // 逐个对象检查：脱敏发生在 put 之前，所以落盘内容里不该有明文。
        let stored = await artifacts.allStoredText()
        for text in stored {
            #expect(!text.contains(secret), "对象存储残留 secret 明文")
        }
        // 且脱敏是替换成 slot 引用，不是整段丢弃。
        #expect(stored.contains { $0.contains("provider.anthropic.api-key") })
    }
}
