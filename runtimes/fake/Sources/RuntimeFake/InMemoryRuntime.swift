import Foundation
import RuntimeContracts
import SitationFoundation

/// 纯内存 `RuntimePort` 实现。
///
/// ADR 0001 §3.4 把它列为硬性要求：契约测试必须能对任意 `RuntimePort` 实现运行，
/// **包括一个纯内存 fake**。它的存在同时是边界纪律的自检 —— 如果某个契约无法在
/// 不涉及真实 Linux 的情况下表达，说明实现细节已经渗进了契约。
public actor InMemoryRuntime: RuntimePort {
    /// 预置的命令响应。按 payload 匹配，未命中时返回 `defaultOutcome`。
    public struct Script: Sendable {
        public var stdout: Data
        public var stderr: Data
        public var outcome: CommandOutcome

        public init(stdout: Data = Data(), stderr: Data = Data(), outcome: CommandOutcome = .exit(code: 0)) {
            self.stdout = stdout
            self.stderr = stderr
            self.outcome = outcome
        }
    }

    private let info: RuntimeInfo
    private let availableGroups: [String: PackageGroupReference]
    private var scripts: [String: Script] = [:]
    private var defaultScript = Script()
    private var bootedAt: Date?
    private var runningCommands: Set<CommandID> = []
    private var cancelledCommands: Set<CommandID> = []

    public init(info: RuntimeInfo = .fakeDefault, availablePackageGroups: [PackageGroupReference] = []) {
        self.info = info
        availableGroups = Dictionary(
            availablePackageGroups.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
    }

    public func setScript(_ script: Script, forExecutable path: String) {
        scripts[path] = script
    }

    public func setDefaultScript(_ script: Script) {
        defaultScript = script
    }

    public func boot(configuration: RuntimeConfiguration) async throws -> RuntimeInfo {
        // 缺包组必须显式失败，而不是 boot 成功后在执行阶段莫名报错。
        for required in configuration.requiredPackageGroups {
            guard let local = availableGroups[required.id] else {
                throw RuntimeError.packageGroupMissing(id: required.id, requiredVersion: required.version)
            }
            guard local.digest == required.digest else {
                throw RuntimeError.packageGroupVersionMismatch(
                    id: required.id,
                    required: required.version,
                    available: local.version
                )
            }
        }
        if configuration.networkPolicy != .denied, !info.capabilities.network {
            throw RuntimeError.capabilityUnavailable(name: "network")
        }
        bootedAt = Date()
        return info
    }

    public nonisolated func execute(_ request: CommandRequest) -> AsyncThrowingStream<CommandEvent, any Error> {
        AsyncThrowingStream { continuation in
            Task { await self.run(request, into: continuation) }
        }
    }

    private func run(
        _ request: CommandRequest,
        into continuation: AsyncThrowingStream<CommandEvent, any Error>.Continuation
    ) async {
        guard bootedAt != nil else {
            continuation.finish(throwing: RuntimeError.notBooted)
            return
        }
        // cwd 与 mount 必须属于本次 boot 授权的空间，越界在契约层就要拒绝。
        guard isWithinGrantedSpace(request.cwd, sessionID: request.sessionID, mounts: request.mounts) else {
            continuation.finish(throwing: RuntimeError.pathOutsideGrantedSpace(request.cwd))
            return
        }

        runningCommands.insert(request.commandID)
        continuation.yield(.started(at: Date()))

        let script = resolveScript(for: request.payload)
        if !script.stdout.isEmpty { continuation.yield(.stdout(chunk: script.stdout)) }
        if !script.stderr.isEmpty { continuation.yield(.stderr(chunk: script.stderr)) }

        let outcome = cancelledCommands.contains(request.commandID) ? CommandOutcome.cancelled : script.outcome
        runningCommands.remove(request.commandID)
        cancelledCommands.remove(request.commandID)
        continuation.yield(.exited(outcome: outcome))
        continuation.finish()
    }

    private func resolveScript(for payload: CommandRequest.Payload) -> Script {
        switch payload {
        case let .executable(path, _):
            scripts[path] ?? defaultScript
        case let .script(interpreter, _):
            scripts[interpreter] ?? defaultScript
        }
    }

    private func isWithinGrantedSpace(
        _ path: GuestPath,
        sessionID: SessionID,
        mounts: [MountSnapshot]
    ) -> Bool {
        switch path.space {
        case let .sessionWorkspace(id):
            id == sessionID
        case .globalSkills, .globalMemory:
            true
        case let .mount(mountID):
            mounts.contains { $0.mountID == mountID }
        }
    }

    public func cancel(commandID: CommandID) async {
        cancelledCommands.insert(commandID)
    }

    public func inspect() async throws -> RuntimeHealth {
        RuntimeHealth(
            state: bootedAt == nil ? .notBooted : .ready,
            bootedAt: bootedAt,
            runningCommandCount: runningCommands.count
        )
    }

    public func reset(policy: ResetPolicy) async throws -> ResetOutcome {
        let terminated = Array(runningCommands)
        runningCommands.removeAll()
        cancelledCommands.removeAll()
        if policy == .discardWritableLayer { scripts.removeAll() }
        return ResetOutcome(policy: policy, terminatedCommandIDs: terminated, completedAt: Date())
    }
}

public extension RuntimeInfo {
    /// 测试基线。刻意把 `processCheckpoint` 设为 false，与 iSH 路线一致，
    /// 使依赖进程快照的实现无法悄悄通过契约测试。
    static var fakeDefault: RuntimeInfo {
        RuntimeInfo(
            runtimeID: "fake-in-memory",
            runtimeVersion: "0.1.0",
            guestPlatform: .aarch64Linux,
            baseImageDigest: ContentDigest(hashing: Data("fake-base-image".utf8)),
            capabilities: RuntimeCapabilities(
                pty: false,
                parallelExec: true,
                network: false,
                processCheckpoint: false,
                packageInstall: .packageGroupsOnly,
                hostMounts: true
            ),
            packageGroups: [],
            limits: RuntimeLimits(maxMemoryBytes: 512 * 1024 * 1024, backgroundExecution: .foregroundOnly)
        )
    }
}
