import Domain
import Foundation
import Persistence
import RuntimeContracts
import SitationFoundation

/// Agent 编排入口。
///
/// 注意：Agent loop 状态机、Provider 契约、上下文预算与 compact 策略目前
/// **没有设计文档**（`roadmap-and-open-questions.md` Q8 将其列为缺口）。
/// 因此本文件只固定依赖注入形状与已由文档确定的约束，不预先实现 loop 语义。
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
}

/// Provider 契约占位。签名待 Q8 的设计文档确定后再细化，
/// 此处只登记"必须存在一个离线 fake provider"这一 Phase 1 交付项。
public protocol ModelProvider: Sendable {
    var identifier: String { get }
    func isAvailableOffline() -> Bool
}
