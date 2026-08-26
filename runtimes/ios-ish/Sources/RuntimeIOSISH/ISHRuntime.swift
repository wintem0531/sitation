import Foundation
import RuntimeContracts
import SitationFoundation

/// iOS runtime adapter 占位（ARM64 iSH fork）。
///
/// ADR 0001 §2.3 明确这是数人月级别、需长期维护的 fork，不是"引入一个依赖"：
/// Meson cross build 产出 `libish.a`/`libish_emu.a`/`libfakefs.a` 与 guest VDSO、
/// ARM64 指令解码与 gadget 执行层、48 位地址空间与 NEON/crypto 支持。
///
/// 本文件是允许出现 iSH 特有假设的**唯一**位置（§3.4）。每条假设都必须显式登记在
/// `ISHSpecificAssumption` 中并附可替换成本，供代码评审核查边界是否被穿透。
public struct ISHRuntime: RuntimePort {
    public init() {}

    public func boot(configuration: RuntimeConfiguration) async throws -> RuntimeInfo {
        throw RuntimeError.bootFailed(reason: "iSH ARM64 fork 尚未接入，等待 Phase 0.b 基线原型")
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

/// iSH 特有假设登记表。
///
/// ADR 0001 §3.4 要求："无法避免的 iSH 特有假设必须显式登记在 runtime adapter 内，
/// 并附可替换成本说明。" 保持此表为空是最好的结果；每新增一条都意味着替换 runtime 的
/// 成本上升，应在评审中被质询是否真的无法避免。
public struct ISHSpecificAssumption: Hashable, Sendable {
    public let identifier: String
    public let description: String
    /// 若更换 runtime，需要重做的工作。
    public let replacementCost: String

    public init(identifier: String, description: String, replacementCost: String) {
        self.identifier = identifier
        self.description = description
        self.replacementCost = replacementCost
    }

    public static let registered: [ISHSpecificAssumption] = []
}
