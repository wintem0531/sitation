import Foundation
import SitationFoundation

/// Linux runtime 的唯一出入口。方法集被 ADR 0001 §3.4 与
/// `system-architecture.md` §5.1 限定为五个，不得新增旁路通道。
///
/// 判定标准（代码评审据此拦截）：
/// - 上层只能通过这五个方法与 runtime 交互；
/// - 上层不得读取任何实现特有的路径、进程模型、syscall 编号或内部文件系统结构；
/// - 平台差异只能经 `RuntimeInfo.capabilities` 暴露，不能写成按 runtimeID 分支；
/// - 契约测试须对任意实现运行，包括纯内存 fake。
public protocol RuntimePort: Sendable {
    func boot(configuration: RuntimeConfiguration) async throws -> RuntimeInfo
    func execute(_ request: CommandRequest) -> AsyncThrowingStream<CommandEvent, any Error>
    func cancel(commandID: CommandID) async
    func inspect() async throws -> RuntimeHealth
    func reset(policy: ResetPolicy) async throws -> ResetOutcome
}

/// boot 输入。声明所需包组而非具体包名，与 ADR 0001 §4.4 的闭包模型一致。
public struct RuntimeConfiguration: Hashable, Sendable, Codable {
    public let sessionID: SessionID
    public let requiredPackageGroups: [PackageGroupReference]
    public let mounts: [MountSnapshot]
    public let networkPolicy: NetworkPolicy

    public init(
        sessionID: SessionID,
        requiredPackageGroups: [PackageGroupReference] = [],
        mounts: [MountSnapshot] = [],
        networkPolicy: NetworkPolicy = .denied
    ) {
        self.sessionID = sessionID
        self.requiredPackageGroups = requiredPackageGroups
        self.mounts = mounts
        self.networkPolicy = networkPolicy
    }
}
