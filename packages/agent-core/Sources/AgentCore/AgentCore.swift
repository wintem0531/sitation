import Domain
import Foundation
import Persistence
import RuntimeContracts
import SitationFoundation

/// Agent 编排入口。
///
/// 职责是**装配**：把四大端口与事件仓储组装成一支可跑的 `AgentLoop`，
/// 并给出 skill 目录。loop 语义本身在 `Loop/AgentLoop.swift`，
/// 状态语义在 `Loop/LoopState.swift`——这里不重复实现任何一条。
public struct AgentCore: Sendable {
    private let runtime: any RuntimePort
    private let filesystem: any FilesystemPort
    private let capabilities: any HostCapabilityPort
    private let artifacts: any ArtifactStore
    private let events: any EventStore

    public init(
        runtime: any RuntimePort,
        filesystem: any FilesystemPort,
        capabilities: any HostCapabilityPort,
        artifacts: any ArtifactStore,
        events: any EventStore
    ) {
        self.runtime = runtime
        self.filesystem = filesystem
        self.capabilities = capabilities
        self.artifacts = artifacts
        self.events = events
    }

    /// boot 并返回协商结果。上层据 capability 选工具，不据设备名分支
    /// （`system-architecture.md` §4.3）。
    public func prepareRuntime(configuration: RuntimeConfiguration) async throws -> RuntimeInfo {
        try await runtime.boot(configuration: configuration)
    }

    public func health() async throws -> RuntimeHealth {
        try await runtime.inspect()
    }

    /// 内置工具集。
    ///
    /// 只有 5 个，且每个都对应一个端口而非一种便利：`bash` 是沙箱唯一入口，
    /// 三个文件工具走 `FilesystemPort`（原子写与三态可用性 shell 拿不到），
    /// `host` 是原生能力门面。其余能力靠 guest 内的 CLI，由 `bash` 调用。
    public func builtinTools(journal: EventJournal) -> ToolRegistry {
        ToolRegistry(tools: [
            BashTool(runtime: runtime, journal: journal),
            ReadFileTool(filesystem: filesystem, artifacts: artifacts),
            WriteFileTool(filesystem: filesystem, journal: journal),
            EditFileTool(filesystem: filesystem, artifacts: artifacts, journal: journal),
            HostTool(capabilities: capabilities, journal: journal),
        ])
    }

    public func skillCatalog() -> SkillCatalog {
        SkillCatalog(filesystem: filesystem, artifacts: artifacts)
    }

    /// 事件写入出口。每支 run 一个 journal，runID 在构造时绑定，
    /// 避免调用点每次 append 都重复传一遍并有传错的可能。
    public func journal(
        runID: RunID,
        deviceID: DeviceID,
        redactor: SecretRedactor
    ) -> EventJournal {
        EventJournal(
            artifacts: artifacts,
            events: events,
            redactor: redactor,
            runID: runID,
            deviceID: deviceID
        )
    }

    /// 装配一支 loop。
    ///
    /// `systemPrompt` 由调用方给出，skill 只以 `summaryLine` 追加——渐进披露：
    /// 常驻部分只有 name 与 description，正文等模型明确要用时再经
    /// `SkillCatalog.body(of:)` 取。装很多 skill 也不会撑爆上下文。
    ///
    /// `registry` 默认为内置工具集。传 `ToolRegistry(tools: [])` 可装配一支不带工具的
    /// loop——纯聊天用。这不是"禁用工具"的开关，而是不把工具声明发出去：只靠 prompt 说
    /// "别用工具"是劝告而非约束，模型仍可能提议，随后被 gate 拒掉并停在可恢复位置。
    public func makeLoop(
        provider: any ModelProvider,
        journal: EventJournal,
        gate: any PermissionGate,
        context: ToolContext,
        systemPrompt: String,
        skills: [Skill] = [],
        registry: ToolRegistry? = nil
    ) -> AgentLoop {
        var prompt = systemPrompt
        if !skills.isEmpty {
            prompt += "\n\n可用 skill（需要时再读取正文）：\n"
            prompt += skills.map(\.summaryLine).joined(separator: "\n")
        }
        return AgentLoop(
            provider: provider,
            registry: registry ?? builtinTools(journal: journal),
            journal: journal,
            gate: gate,
            context: context,
            systemPrompt: prompt
        )
    }

    /// 恢复一支中断的 run。
    ///
    /// 只重建 projection，不自动续跑：`rebuild` 可能得出 `.recoverable`
    /// （悬挂 step、权限被拒、缺包组），那些位置需要用户看见并决定，
    /// 自动续跑会把"可能已产生副作用的命令"再跑一次。
    public func resume(runID: RunID) async throws -> LoopState {
        let all = try await events.events(forRun: runID, after: nil, limit: .max)
        return LoopState.rebuild(from: all, runID: runID)
    }
}
