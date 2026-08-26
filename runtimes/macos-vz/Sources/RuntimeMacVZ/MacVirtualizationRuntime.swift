import Foundation
import RuntimeContracts
import SitationFoundation

/// macOS runtime adapter 占位。
///
/// `system-architecture.md` §4.1 给出两条候选路线（直接 Virtualization.framework
/// 与 Apple Containerization），唯一剩余差异是**最低 macOS 版本能否设为 26**。
/// 该决策需要一份独立 ADR（Spike B2），在它落地前 `RuntimePort` 同时容纳二者，
/// 因此这里不预先绑定任何一条实现路径。
///
/// Phase 0.b 交付物：hello Linux（aarch64 guest）+ Containerization 最小进程原型 + 成本对比。
public struct MacVirtualizationRuntime: RuntimePort {
    public enum Backend: String, Sendable {
        /// 运行时和磁盘模型完全可控，不绑定 macOS 26。
        case virtualizationFramework = "virtualization-framework"
        /// OCI 与轻量 VM 抽象现成，要求 macOS 26 / Xcode 26。
        case containerization
    }

    public let backend: Backend

    public init(backend: Backend) {
        self.backend = backend
    }

    public func boot(configuration: RuntimeConfiguration) async throws -> RuntimeInfo {
        throw RuntimeError.bootFailed(reason: "macOS runtime 尚未实现，等待 Spike B2 的最低版本 ADR")
    }

    public func execute(_ request: CommandRequest) -> AsyncThrowingStream<CommandEvent, any Error> {
        AsyncThrowingStream { $0.finish(throwing: RuntimeError.notBooted) }
    }

    public func cancel(commandID: CommandID) async {}

    public func inspect() async throws -> RuntimeHealth {
        RuntimeHealth(state: .notBooted, bootedAt: nil, runningCommandCount: 0, diagnostics: ["未实现"])
    }

    public func reset(policy: ResetPolicy) async throws -> ResetOutcome {
        ResetOutcome(policy: policy, terminatedCommandIDs: [], completedAt: Date())
    }
}
