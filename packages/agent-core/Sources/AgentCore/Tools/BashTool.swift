import Domain
import Foundation
import RuntimeContracts
import SitationFoundation

/// 沙箱执行工具。
///
/// 这是内置集里唯一执行任意代码的工具，也是"加能力 = 加 guest CLI"这条扩展路径的
/// 承载点：ripgrep、fd 以及日后插件带来的 CLI 都经由它调用，因此不需要为每个新
/// 工具写一份 Swift 包装。
///
/// script body 以内容寻址引用传给 `RuntimePort`（`CommandRequest.Payload.script`），
/// 大脚本因此不在事件流里重复内联。
public struct BashTool: Tool {
    public static let toolName = "bash"

    private let runtime: any RuntimePort
    private let journal: EventJournal

    public init(runtime: any RuntimePort, journal: EventJournal) {
        self.runtime = runtime
        self.journal = journal
    }

    public var spec: ToolSpec {
        ToolSpec(
            name: Self.toolName,
            description: """
            在 Linux 沙箱中执行 shell 脚本。用于运行 guest 内已安装的命令行工具\
            （包括搜索用的 ripgrep/fd）。工作目录默认为会话工作区。
            """,
            parametersJSON: Data("""
            {"type":"object","properties":{\
            "script":{"type":"string","description":"要执行的 shell 脚本"},\
            "timeoutSeconds":{"type":"integer","description":"超时秒数，默认 120"}},\
            "required":["script"]}
            """.utf8),
            // 执行任意脚本必须先拿到 grant，shell 不能自行绕过权限决策。
            permission: .grantRequired,
            hasExternalSideEffects: true
        )
    }

    public func invoke(_ call: ToolCall, context: ToolContext) async throws -> ToolResult {
        let arguments = try JSONDecoder().decode(Arguments.self, from: call.argumentsJSON)
        let bodyObject = try await journal.store(
            text: arguments.script,
            origin: .commandOutput,
            logicalName: "step-\(call.stepID.rawValue).sh"
        )

        let commandID = CommandID.generate()
        let request = CommandRequest(
            commandID: commandID,
            sessionID: context.sessionID,
            runID: context.runID,
            stepID: call.stepID,
            payload: .script(interpreter: "/bin/sh", bodyObject: bodyObject),
            cwd: context.cwd,
            environment: context.environment,
            timeout: .seconds(arguments.timeoutSeconds ?? 120),
            networkPolicy: .denied,
            resourceBudget: ResourceBudget(maxOutputBytes: 1 << 20),
            mounts: context.mounts,
            permissionGrants: context.grants
        )

        let manifestDigest = try await journal.store(
            text: try request.environment.digest().description,
            origin: .commandOutput,
            logicalName: "step-\(call.stepID.rawValue).manifest"
        )
        try await journal.append(.commandStarted(
            stepID: call.stepID,
            commandID: commandID,
            manifestDigest: manifestDigest
        ))

        var stdout = Data()
        var stderr = Data()
        var outcome: CommandOutcome = .cancelled

        for try await event in runtime.execute(request) {
            switch event {
            case .started:
                continue
            case let .stdout(chunk):
                let object = try await journal.store(
                    data: chunk,
                    mimeType: "application/octet-stream",
                    origin: .commandOutput
                )
                try await journal.append(.stdoutChunk(
                    commandID: commandID,
                    chunkObject: object,
                    byteRange: ByteRange(offset: UInt64(stdout.count), length: UInt64(chunk.count))
                ))
                stdout.append(chunk)
            case let .stderr(chunk):
                let object = try await journal.store(
                    data: chunk,
                    mimeType: "application/octet-stream",
                    origin: .commandOutput
                )
                try await journal.append(.stderrChunk(
                    commandID: commandID,
                    chunkObject: object,
                    byteRange: ByteRange(offset: UInt64(stderr.count), length: UInt64(chunk.count))
                ))
                stderr.append(chunk)
            case let .fileDelta(digest):
                try await journal.append(.fileDeltaRecorded(stepID: call.stepID, changeSetDigest: digest))
            case let .exited(commandOutcome):
                outcome = commandOutcome
            }
        }

        try await journal.append(.commandExited(commandID: commandID, outcome: outcome))

        switch outcome {
        case let .exit(code) where code == 0:
            let object = try await journal.store(
                data: stdout,
                mimeType: "text/plain; charset=utf-8",
                origin: .commandOutput,
                logicalName: "step-\(call.stepID.rawValue).stdout"
            )
            return ToolResult(stepID: call.stepID, outcome: .ok(contentObject: object))
        case let .exit(code):
            return ToolResult(stepID: call.stepID, outcome: .failed(reason: "退出码 \(code)"))
        case let .signal(number):
            return ToolResult(stepID: call.stepID, outcome: .failed(reason: "被信号 \(number) 终止"))
        case let .timedOut(after):
            return ToolResult(stepID: call.stepID, outcome: .failed(reason: "超时 \(after)"))
        case .cancelled:
            return ToolResult(stepID: call.stepID, outcome: .failed(reason: "已取消"))
        }
    }

    private struct Arguments: Decodable {
        let script: String
        let timeoutSeconds: Int?
    }
}
