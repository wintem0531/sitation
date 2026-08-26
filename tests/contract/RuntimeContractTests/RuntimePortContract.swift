import Foundation
import RuntimeContracts
import SitationFoundation
import Testing

/// 可复用的 `RuntimePort` 契约套件。
///
/// ADR 0001 §3.4：契约测试必须能对任意 `RuntimePort` 实现运行，包括纯内存 fake。
/// 新增 runtime 实现时不要另写一套断言，而是提供一个 factory 交给本套件跑。
/// 断言只依赖契约类型，不触碰任何实现特有的路径或进程模型。
struct RuntimePortContract: Sendable {
    let makeRuntime: @Sendable () async -> any RuntimePort
    /// 实现可用的包组，供缺包用例构造"必定缺失"的请求。
    let availableGroups: [PackageGroupReference]

    init(
        availableGroups: [PackageGroupReference] = [],
        makeRuntime: @escaping @Sendable () async -> any RuntimePort
    ) {
        self.availableGroups = availableGroups
        self.makeRuntime = makeRuntime
    }

    func runAll() async throws {
        try await bootReturnsNegotiatedCapabilities()
        try await executeBeforeBootFails()
        try await executeEmitsStartedAndExited()
        try await executeSeparatesStdoutAndStderr()
        try await nonZeroExitIsReported()
        try await missingPackageGroupFailsBoot()
        try await pathOutsideGrantedSpaceIsRejected()
        try await inspectReflectsBootState()
        try await resetReportsPolicy()
    }

    // boot 必须返回可供上层决策的 capability，而不是让上层去猜。
    private func bootReturnsNegotiatedCapabilities() async throws {
        let runtime = await makeRuntime()
        let info = try await runtime.boot(configuration: .init(sessionID: .init("s-boot")))
        #expect(info.guestPlatform == .aarch64Linux, "guest 架构统一为 aarch64-linux")
        #expect(!info.runtimeID.isEmpty)
        #expect(info.limits.maxMemoryBytes > 0)
    }

    private func executeBeforeBootFails() async throws {
        let runtime = await makeRuntime()
        let request = try CommandRequest.probe(sessionID: .init("s-noboot"))
        await #expect(throws: RuntimeError.notBooted) {
            for try await _ in runtime.execute(request) {}
        }
    }

    // Phase 0 Gate：必须能捕获 exit 状态，事件流不得缺少退出事件。
    private func executeEmitsStartedAndExited() async throws {
        let runtime = await makeRuntime()
        _ = try await runtime.boot(configuration: .init(sessionID: .init("s-exec")))
        let events = try await collect(runtime.execute(.probe(sessionID: .init("s-exec"))))

        guard case .started = events.first else {
            Issue.record("事件流首条必须是 started，实际为 \(String(describing: events.first))")
            return
        }
        guard case let .exited(outcome) = events.last else {
            Issue.record("事件流末条必须是 exited，实际为 \(String(describing: events.last))")
            return
        }
        #expect(outcome == .exit(code: 0))
    }

    // stdout/stderr 分流是 §4.2 的明确要求，不能合并成一条流。
    private func executeSeparatesStdoutAndStderr() async throws {
        let runtime = await makeRuntime()
        _ = try await runtime.boot(configuration: .init(sessionID: .init("s-streams")))
        guard let fake = runtime as? any InMemoryRuntimeScriptable else { return }
        await fake.scriptStreams(stdout: "out", stderr: "err", exitCode: 0)

        let events = try await collect(runtime.execute(.probe(sessionID: .init("s-streams"))))
        let stdout = events.compactMap { if case let .stdout(c) = $0 { String(decoding: c) } else { nil } }
        let stderr = events.compactMap { if case let .stderr(c) = $0 { String(decoding: c) } else { nil } }
        #expect(stdout.joined() == "out")
        #expect(stderr.joined() == "err")
    }

    private func nonZeroExitIsReported() async throws {
        let runtime = await makeRuntime()
        _ = try await runtime.boot(configuration: .init(sessionID: .init("s-fail")))
        guard let fake = runtime as? any InMemoryRuntimeScriptable else { return }
        await fake.scriptStreams(stdout: "", stderr: "boom", exitCode: 42)

        let events = try await collect(runtime.execute(.probe(sessionID: .init("s-fail"))))
        guard case let .exited(outcome) = events.last else {
            Issue.record("缺少退出事件")
            return
        }
        #expect(outcome == .exit(code: 42), "非零退出码必须原样上报，不得归一化为失败布尔值")
    }

    // ADR 0001 §4.3：缺包组要显式失败，供 UI 诊断，而不是静默降级。
    private func missingPackageGroupFailsBoot() async throws {
        let runtime = await makeRuntime()
        let absent = PackageGroupReference(
            id: "definitely-absent-group",
            version: "9.9.9",
            digest: ContentDigest(hashing: Data("absent".utf8))
        )
        guard !availableGroups.contains(where: { $0.id == absent.id }) else { return }

        await #expect(throws: RuntimeError.packageGroupMissing(id: absent.id, requiredVersion: absent.version)) {
            _ = try await runtime.boot(configuration: .init(
                sessionID: .init("s-missing"),
                requiredPackageGroups: [absent]
            ))
        }
    }

    // 越界路径必须在契约层被拒，不能依赖各实现自觉。
    private func pathOutsideGrantedSpaceIsRejected() async throws {
        let runtime = await makeRuntime()
        let sessionID = SessionID("s-scope")
        _ = try await runtime.boot(configuration: .init(sessionID: sessionID))

        // 引用未挂载的 mount，属于未授权空间。
        let outside = try GuestPath(space: .mount(MountID("never-mounted")), relativePath: "x.txt")
        var request = try CommandRequest.probe(sessionID: sessionID)
        request = request.with(cwd: outside)

        await #expect(throws: RuntimeError.pathOutsideGrantedSpace(outside)) {
            for try await _ in runtime.execute(request) {}
        }
    }

    private func inspectReflectsBootState() async throws {
        let runtime = await makeRuntime()
        let before = try await runtime.inspect()
        #expect(before.state == .notBooted)
        #expect(before.bootedAt == nil)

        _ = try await runtime.boot(configuration: .init(sessionID: .init("s-inspect")))
        let after = try await runtime.inspect()
        #expect(after.state == .ready)
        #expect(after.bootedAt != nil)
    }

    private func resetReportsPolicy() async throws {
        let runtime = await makeRuntime()
        _ = try await runtime.boot(configuration: .init(sessionID: .init("s-reset")))
        let outcome = try await runtime.reset(policy: .processesOnly)
        #expect(outcome.policy == .processesOnly)
    }

    private func collect(
        _ stream: AsyncThrowingStream<CommandEvent, any Error>
    ) async throws -> [CommandEvent] {
        var events: [CommandEvent] = []
        for try await event in stream { events.append(event) }
        return events
    }
}

/// 让契约套件能对可编排的 fake 预置输出，同时不把该能力写进 `RuntimePort` 本体。
protocol InMemoryRuntimeScriptable: Sendable {
    func scriptStreams(stdout: String, stderr: String, exitCode: Int32) async
}

extension String {
    init(decoding data: Data) {
        self = String(data: data, encoding: .utf8) ?? ""
    }
}

extension CommandRequest {
    /// 契约用最小请求。所有必填字段都给出显式值，正是契约"不依赖隐形状态"的体现。
    static func probe(sessionID: SessionID, executable: String = "/bin/true") throws -> CommandRequest {
        CommandRequest(
            commandID: CommandID("c-probe"),
            sessionID: sessionID,
            runID: RunID("r-probe"),
            stepID: StepID("st-probe"),
            payload: .executable(path: executable, argv: [executable]),
            cwd: try GuestPath(space: .sessionWorkspace(sessionID), relativePath: "."),
            environment: EnvironmentSnapshot(variables: ["PATH": "/usr/bin:/bin"]),
            timeout: .seconds(30),
            networkPolicy: .denied,
            resourceBudget: ResourceBudget(),
            mounts: [],
            permissionGrants: PermissionGrantSnapshot(grantID: .init("g-probe"), allowedCapabilities: [])
        )
    }

    func with(cwd newCWD: GuestPath) -> CommandRequest {
        CommandRequest(
            commandID: commandID,
            sessionID: sessionID,
            runID: runID,
            stepID: stepID,
            payload: payload,
            cwd: newCWD,
            environment: environment,
            stdinObject: stdinObject,
            timeout: timeout,
            networkPolicy: networkPolicy,
            resourceBudget: resourceBudget,
            mounts: mounts,
            permissionGrants: permissionGrants
        )
    }
}
