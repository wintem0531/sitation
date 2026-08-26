import Foundation
import RuntimeContracts
import RuntimeFake
import SitationFoundation
import Testing

/// 用纯内存 fake 跑通完整契约套件。
///
/// 这套断言不会随实现变化：接入 macOS VZ 或 iOS iSH runtime 时，
/// 新增的测试入口应该只有 factory 不同，套件本身原样复用。
@Suite("RuntimePort 契约 — 纯内存 fake")
struct InMemoryRuntimeContractTests {
    @Test("fake 满足全部 RuntimePort 契约")
    func fakeSatisfiesContract() async throws {
        let contract = RuntimePortContract { InMemoryRuntime() }
        try await contract.runAll()
    }

    @Test("包组 digest 不匹配时 boot 报版本冲突，而不是当作缺失")
    func versionMismatchIsDistinctFromMissing() async throws {
        let local = PackageGroupReference(
            id: "python-base",
            version: "1.0.0",
            digest: ContentDigest(hashing: Data("v1".utf8))
        )
        let required = PackageGroupReference(
            id: "python-base",
            version: "2.0.0",
            digest: ContentDigest(hashing: Data("v2".utf8))
        )
        let runtime = InMemoryRuntime(availablePackageGroups: [local])

        await #expect(throws: RuntimeError.packageGroupVersionMismatch(
            id: "python-base",
            required: "2.0.0",
            available: "1.0.0"
        )) {
            _ = try await runtime.boot(configuration: .init(
                sessionID: .init("s-mismatch"),
                requiredPackageGroups: [required]
            ))
        }
    }

    @Test("runtime 不具备 network capability 时不得接受放行网络的 boot 配置")
    func networkPolicyRequiresCapability() async throws {
        let runtime = InMemoryRuntime()
        #expect(RuntimeInfo.fakeDefault.capabilities.network == false)

        await #expect(throws: RuntimeError.capabilityUnavailable(name: "network")) {
            _ = try await runtime.boot(configuration: .init(
                sessionID: .init("s-net"),
                networkPolicy: .allowed
            ))
        }
    }

    @Test("取消后退出结果为 cancelled，可与正常退出区分")
    func cancellationIsDistinguishable() async throws {
        let runtime = InMemoryRuntime()
        _ = try await runtime.boot(configuration: .init(sessionID: .init("s-cancel")))

        let request = try CommandRequest.probe(sessionID: .init("s-cancel"))
        await runtime.cancel(commandID: request.commandID)

        var outcome: CommandOutcome?
        for try await event in runtime.execute(request) {
            if case let .exited(value) = event { outcome = value }
        }
        #expect(outcome == .cancelled)
    }

    @Test("mount 已授权时同一路径不再被拒")
    func grantedMountIsAccessible() async throws {
        let runtime = InMemoryRuntime()
        let sessionID = SessionID("s-mount")
        let mountID = MountID("docs")
        let mount = MountSnapshot(
            mountID: mountID,
            guestPath: try GuestPath(space: .mount(mountID), relativePath: "."),
            access: .readOnly,
            displayName: "文档"
        )
        _ = try await runtime.boot(configuration: .init(sessionID: sessionID, mounts: [mount]))

        var request = try CommandRequest.probe(sessionID: sessionID)
        request = request.with(cwd: try GuestPath(space: .mount(mountID), relativePath: "a.txt"))
        request = request.with(mounts: [mount])

        var sawExit = false
        for try await event in runtime.execute(request) {
            if case .exited = event { sawExit = true }
        }
        #expect(sawExit, "已授权 mount 内的路径不应被判为越界")
    }
}

extension InMemoryRuntime: InMemoryRuntimeScriptable {
    func scriptStreams(stdout: String, stderr: String, exitCode: Int32) async {
        setDefaultScript(.init(
            stdout: Data(stdout.utf8),
            stderr: Data(stderr.utf8),
            outcome: .exit(code: exitCode)
        ))
    }
}

extension CommandRequest {
    func with(mounts newMounts: [MountSnapshot]) -> CommandRequest {
        CommandRequest(
            commandID: commandID,
            sessionID: sessionID,
            runID: runID,
            stepID: stepID,
            payload: payload,
            cwd: cwd,
            environment: environment,
            stdinObject: stdinObject,
            timeout: timeout,
            networkPolicy: networkPolicy,
            resourceBudget: resourceBudget,
            mounts: newMounts,
            permissionGrants: permissionGrants
        )
    }
}
