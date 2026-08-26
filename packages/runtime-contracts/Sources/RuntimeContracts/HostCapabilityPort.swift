import Foundation
import SitationFoundation

/// 原生能力入口（`system-architecture.md` §5.3）。
///
/// 关键约束：UI direct tool 与 shell CLI façade 可共用 handler，
/// 但权限决策必须位于 handler 之前，shell 不能自行绕过。本协议因此不暴露
/// 任何"跳过权限检查"的调用形式，`invoke` 一律接收已判定的 grant 快照。
public protocol HostCapabilityPort: Sendable {
    func availableCapabilities() async -> [HostCapabilityManifest]

    func invoke(
        _ invocation: HostCapabilityInvocation,
        grants: PermissionGrantSnapshot
    ) async throws -> HostCapabilityResult
}

/// 版本化 manifest，对应 §5.3 的 YAML 描述。
public struct HostCapabilityManifest: Hashable, Sendable, Codable {
    public let name: String
    public let version: String
    public let platforms: Set<HostPlatform>
    public let permission: PermissionRequirement
    public let inputSchemaDigest: ContentDigest
    public let outputSchemaDigest: ContentDigest
    public let cancellable: Bool
    /// replay 默认不重新执行有副作用的能力（`execution-sync-and-replay.md` §4.3）。
    public let hasExternalSideEffects: Bool

    public init(
        name: String,
        version: String,
        platforms: Set<HostPlatform>,
        permission: PermissionRequirement,
        inputSchemaDigest: ContentDigest,
        outputSchemaDigest: ContentDigest,
        cancellable: Bool,
        hasExternalSideEffects: Bool
    ) {
        self.name = name
        self.version = version
        self.platforms = platforms
        self.permission = permission
        self.inputSchemaDigest = inputSchemaDigest
        self.outputSchemaDigest = outputSchemaDigest
        self.cancellable = cancellable
        self.hasExternalSideEffects = hasExternalSideEffects
    }
}

public enum HostPlatform: String, Hashable, Sendable, Codable {
    case macos, ios, ipados
}

public enum PermissionRequirement: String, Hashable, Sendable, Codable {
    case none
    case userInteractionRequired = "user-interaction-required"
    case grantRequired = "grant-required"
}

public struct HostCapabilityInvocation: Hashable, Sendable, Codable {
    public let capabilityName: String
    public let capabilityVersion: String
    public let sessionID: SessionID
    public let stepID: StepID
    /// 输入按 manifest 的 inputSchema 校验后再交给 handler。
    public let inputObject: ContentDigest
    public let source: InvocationSource

    public init(
        capabilityName: String,
        capabilityVersion: String,
        sessionID: SessionID,
        stepID: StepID,
        inputObject: ContentDigest,
        source: InvocationSource
    ) {
        self.capabilityName = capabilityName
        self.capabilityVersion = capabilityVersion
        self.sessionID = sessionID
        self.stepID = stepID
        self.inputObject = inputObject
        self.source = source
    }

    /// 记录调用来源仅用于审计。两条来源走同一权限判定，不因来源放宽。
    public enum InvocationSource: String, Hashable, Sendable, Codable {
        case uiDirectTool = "ui-direct-tool"
        case shellFacade = "shell-facade"
    }
}

public struct HostCapabilityResult: Hashable, Sendable, Codable {
    public let outputObject: ContentDigest
    public let completedAt: Date

    public init(outputObject: ContentDigest, completedAt: Date) {
        self.outputObject = outputObject
        self.completedAt = completedAt
    }
}
