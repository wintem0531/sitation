import Foundation
import SitationFoundation

/// boot 返回的能力协商结果，对应 `system-architecture.md` §4.3。
///
/// 上层必须依据本结构选工具和恢复策略。ADR 0001 §3.4 明确禁止
/// `if runtimeKind == "ios-ish"` 式分支：任何平台差异都要先在这里表达为 capability，
/// 上层才能消费。`runtimeID` 仅用于诊断展示与日志关联，不得参与行为判断。
public struct RuntimeInfo: Hashable, Sendable, Codable {
    public let runtimeID: String
    public let runtimeVersion: String
    public let guestPlatform: GuestPlatform
    public let baseImageDigest: ContentDigest
    public let capabilities: RuntimeCapabilities
    public let packageGroups: [PackageGroupReference]
    public let limits: RuntimeLimits

    public init(
        runtimeID: String,
        runtimeVersion: String,
        guestPlatform: GuestPlatform,
        baseImageDigest: ContentDigest,
        capabilities: RuntimeCapabilities,
        packageGroups: [PackageGroupReference],
        limits: RuntimeLimits
    ) {
        self.runtimeID = runtimeID
        self.runtimeVersion = runtimeVersion
        self.guestPlatform = guestPlatform
        self.baseImageDigest = baseImageDigest
        self.capabilities = capabilities
        self.packageGroups = packageGroups
        self.limits = limits
    }
}

/// ADR 0001 §2.1：所有 Apple 平台统一取 `aarch64-linux`。保留 enum 而非固定常量，
/// 是为了让未来新增 guest 架构时编译器强制各处补齐分支。
public enum GuestPlatform: String, Hashable, Sendable, Codable {
    case aarch64Linux = "aarch64-linux"
}

public struct RuntimeCapabilities: Hashable, Sendable, Codable {
    public let pty: Bool
    public let parallelExec: Bool
    public let network: Bool
    /// 进程级 checkpoint。iSH 路线为 false；L4 checkpoint 只覆盖文件树
    /// （`execution-sync-and-replay.md` §3.5），不依赖此能力。
    public let processCheckpoint: Bool
    public let packageInstall: PackageInstallCapability
    public let hostMounts: Bool

    public init(
        pty: Bool,
        parallelExec: Bool,
        network: Bool,
        processCheckpoint: Bool,
        packageInstall: PackageInstallCapability,
        hostMounts: Bool
    ) {
        self.pty = pty
        self.parallelExec = parallelExec
        self.network = network
        self.processCheckpoint = processCheckpoint
        self.packageInstall = packageInstall
        self.hostMounts = hostMounts
    }
}

/// ADR 0001 §4.2：App Review 2.5.2 下不提供开放 apk 仓库，
/// 只能获取已审核的包组。`openRepository` 保留为非 App Store 分发渠道的可能取值。
public enum PackageInstallCapability: String, Hashable, Sendable, Codable {
    case none
    case packageGroupsOnly = "package-groups-only"
    case openRepository = "open-repository"
}

public struct RuntimeLimits: Hashable, Sendable, Codable {
    public let maxMemoryBytes: UInt64
    public let backgroundExecution: BackgroundExecutionPolicy

    public init(maxMemoryBytes: UInt64, backgroundExecution: BackgroundExecutionPolicy) {
        self.maxMemoryBytes = maxMemoryBytes
        self.backgroundExecution = backgroundExecution
    }
}

/// `product-requirements.md` §7.2：iOS 后台预算由系统决定，不能作为正确性前提。
public enum BackgroundExecutionPolicy: String, Hashable, Sendable, Codable {
    case foregroundOnly = "foreground-only"
    case systemBudgeted = "system-budgeted"
    case unrestricted
}

/// ADR 0001 §4.4：环境闭包以包组为单位记录，设备 B 只比对 digest 得到三态结论。
public struct PackageGroupReference: Hashable, Sendable, Codable {
    public let id: String
    public let version: String
    public let digest: ContentDigest

    public init(id: String, version: String, digest: ContentDigest) {
        self.id = id
        self.version = version
        self.digest = digest
    }
}
