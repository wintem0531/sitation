@testable import AgentCore
import Domain
import Foundation
import Persistence
import SitationFoundation
import Testing

@Suite("受控文件重放")
struct FileReplayLabTests {
    @Test("重启后从记录重新执行；新工作区不依赖源文件或源 CAS")
    func portableReplay() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let sourceURL = root.appendingPathComponent("source")
        let source = try FileReplayLab(rootURL: sourceURL, deviceID: .generate())
        let original = try await source.record(text: "你好，离线重放")
        let sourceResult = try #require(original.result)
        let exported = try original.archive.exportData()
        let reopened = try FileReplayLab(rootURL: sourceURL, deviceID: .generate())
        #expect(try await reopened.load()?.archive == original.archive)

        // 目标端没有源事件、源文件、源对象；只有完整的记录输入。
        let targetURL = root.appendingPathComponent("target")
        let target = try FileReplayLab(rootURL: targetURL, deviceID: .generate())
        let imported = try await target.importArchive(exported)
        #expect(imported.result == nil)
        let replayed = try await target.replay(imported.archive)
        let result = try #require(replayed.result)
        #expect(result.matches)
        #expect(result.sourceRunID == sourceResult.runID)
        #expect(result.runID != sourceResult.runID)
        #expect(result.sessionID != sourceResult.sessionID)
        #expect(result.output == "状态：已完成\n你好，离线重放\n")

        let path = targetURL.appendingPathComponent("workspace/sessions/\(result.sessionID.rawValue)/workspace/replay.txt")
        #expect(try String(contentsOf: path, encoding: .utf8) == result.output)
        let sourcePath = sourceURL.appendingPathComponent("workspace/sessions/\(sourceResult.sessionID.rawValue)/workspace/replay.txt")
        #expect(try String(contentsOf: sourcePath, encoding: .utf8) == sourceResult.output)
        let eventStore = try FileEventStore(fileURL: targetURL.appendingPathComponent("events.json"))
        let events = try await eventStore.events(forRun: result.runID, after: nil, limit: 100)
        #expect(events.filter { if case .toolCallStarted = $0.payload { true } else { false } }.count == 3)
        #expect(events.filter { if case .toolCallCompleted = $0.payload { true } else { false } }.count == 3)
        #expect(events.last?.payload == .runCompleted)
        let reopenedTarget = try FileReplayLab(rootURL: targetURL, deviceID: .generate())
        #expect(try await reopenedTarget.load()?.result == result)
        let again = try await reopenedTarget.replay(imported.archive)
        #expect(again.result?.matches == true)
        #expect(again.result?.sessionID != result.sessionID)
    }

    @Test("哈希偏离时记录差异并停止后续操作")
    func divergenceStopsExecution() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let lab = try FileReplayLab(rootURL: root, deviceID: .generate())
        let original = try await lab.record(text: "原始输入")
        let altered = replacing(original.archive, at: 0, digest: ContentDigest(hashing: Data("different".utf8)))
        let result = try #require(try await lab.replay(altered).result)
        #expect(!result.matches)
        #expect(result.steps.count == 1)
        #expect(result.output == "状态：待完成\n原始输入\n")
        let events = try FileEventStore(fileURL: root.appendingPathComponent("events.json"))
        let recorded = try await events.events(forRun: result.runID, after: nil, limit: 100)
        #expect(recorded.filter { if case .toolCallStarted = $0.payload { true } else { false } }.count == 1)
        #expect(recorded.last?.payload == .runPaused(reason: "重放内容哈希不一致，已停止后续步骤"))
    }

    @Test("损坏记录、越界路径、未知工具与版本在执行前拒绝")
    func rejectsInvalidArchives() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let lab = try FileReplayLab(rootURL: root, deviceID: .generate())
        let original = try await lab.record(text: "安全范围")
        var envelope = try #require(JSONSerialization.jsonObject(with: original.archive.exportData()) as? [String: Any])
        envelope["payload"] = Data("broken".utf8).base64EncodedString()
        let broken = try JSONSerialization.data(withJSONObject: envelope)
        #expect(throws: (any Error).self) { try FileReplayArchive.decode(broken) }
        let outside = try JSONEncoder().encode(["path": "../outside.txt", "content": "no"])
        let invalid = [
            replacing(original.archive, at: 0, arguments: outside),
            replacing(original.archive, at: 0, toolName: "bash"),
            FileReplayArchive(version: 99, executor: original.archive.executor, sourceRunID: original.archive.sourceRunID,
                              createdAt: original.archive.createdAt, steps: original.archive.steps)
        ]
        for archive in invalid {
            await #expect(throws: (any Error).self) { try await lab.replay(archive) }
            await #expect(throws: (any Error).self) { try await lab.importArchive(archive.exportData()) }
        }
        #expect(try await lab.load()?.archive == original.archive)
        let sessions = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("workspace/sessions").path)
        #expect(sessions.count == 1)
    }

    @Test("工具执行失败有终止事件且不发布半成品记录")
    func failureIsJournaled() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let lab = try FileReplayLab(rootURL: root, deviceID: .generate())
        let original = try await lab.record(text: "输入")
        let arguments = try JSONEncoder().encode(["path": "replay.txt", "oldString": "不存在", "newString": "修改"])
        let invalid = replacing(original.archive, at: 1, arguments: arguments)
        await #expect(throws: (any Error).self) { try await lab.replay(invalid) }
        #expect(try await lab.load()?.result == original.result)
        let events = try JSONDecoder().decode([ExecutionEvent].self, from: Data(contentsOf: root.appendingPathComponent("events.json")))
        let failed = events.filter { $0.runID != original.archive.sourceRunID }
        #expect(failed.contains { if case .toolCallFailed = $0.payload { true } else { false } })
        #expect(failed.contains { if case .runFailed = $0.payload { true } else { false } })
    }

    @Test("敏感模式在写文件和导出之前脱敏")
    func redactionBeforeExecution() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let lab = try FileReplayLab(rootURL: root, deviceID: .generate())
        let secret = "sk-" + String(repeating: "a", count: 36)
        let snapshot = try await lab.record(text: secret)
        #expect(snapshot.result?.output.contains(secret) == false)
        #expect(snapshot.result?.output.contains("[redacted:unknown-secret]") == true)
        #expect(try FileReplayArchive.decode(snapshot.archive.exportData()) == snapshot.archive)
        #expect(try await lab.replay(snapshot.archive).result?.matches == true)
    }

    private func replacing(_ archive: FileReplayArchive, at index: Int, toolName: String? = nil,
                           arguments: Data? = nil, digest: ContentDigest? = nil) -> FileReplayArchive {
        var steps = archive.steps
        let step = steps[index]
        steps[index] = .init(toolName: toolName ?? step.toolName, argumentsJSON: arguments ?? step.argumentsJSON,
                             expectedDigest: digest ?? step.expectedDigest)
        return FileReplayArchive(version: archive.version, executor: archive.executor, sourceRunID: archive.sourceRunID,
                                 createdAt: archive.createdAt, steps: steps)
    }

    private func temporaryRoot() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("sitation-replay-tests-\(UUID().uuidString)")
    }
}
