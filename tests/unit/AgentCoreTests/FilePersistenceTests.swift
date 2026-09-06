import Domain
import Foundation
import Persistence
import RuntimeContracts
import SitationFoundation
import Testing

@Suite("本地 durable 存储与工作区")
struct FilePersistenceTests {
    @Test("事件写盘后可由新实例重建并保持去重")
    func eventStoreSurvivesReopen() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("events.json")
        let runID = RunID.generate()
        let event = ExecutionEvent(
            eventID: .generate(),
            runID: runID,
            recordedAt: Date(),
            deviceID: .generate(),
            payload: .runCreated(sessionID: .generate(), parentCheckpoint: nil)
        )
        let first = try FileEventStore(fileURL: file)
        _ = try await first.append([event, event])

        let reopened = try FileEventStore(fileURL: file)
        let loaded = try await reopened.events(forRun: runID, after: nil, limit: 10)
        #expect(loaded == [event])
    }

    @Test("对象按 digest 去重，工作区写入后可枚举并读回对象")
    func artifactAndWorkspaceRoundTrip() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let artifacts = try FileArtifactStore(rootURL: root.appendingPathComponent("objects"))
        let filesystem = try LocalWorkspaceFilesystem(
            rootURL: root.appendingPathComponent("workspace"),
            artifacts: artifacts
        )
        let sessionID = SessionID.generate()
        try await filesystem.ensureWorkspace(for: sessionID)
        let path = try GuestPath(space: .sessionWorkspace(sessionID), relativePath: "docs/hello.txt")
        let expected = Data("hello".utf8)
        let digest = try await filesystem.writeAtomically(expected, to: path)

        #expect(try await artifacts.get(digest) == expected)
        let files = try await filesystem.files(for: sessionID)
        #expect(files.map(\.relativePath) == ["docs/hello.txt"])
        #expect(try await filesystem.store(contentsOf: path) == digest)
    }

    @Test("旧 ISO 日期事件可恢复，追加后仍保留旧事件")
    func legacyEventsSurviveMigration() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("events.json")
        let runID = RunID.generate()
        let original = ExecutionEvent(
            eventID: .generate(), runID: runID,
            recordedAt: Date(timeIntervalSince1970: 1_780_000_000), deviceID: .generate(),
            payload: .runCreated(sessionID: .generate(), parentCheckpoint: nil)
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode([original]).write(to: file)
        let store = try FileEventStore(fileURL: file)
        #expect(try await store.events(forRun: runID, after: nil, limit: 10) == [original])
        let next = ExecutionEvent(
            eventID: .generate(after: original.eventID), runID: runID,
            recordedAt: Date(), deviceID: original.deviceID, payload: .runPaused(reason: "test")
        )
        _ = try await store.append([next])
        let reopened = try FileEventStore(fileURL: file)
        #expect(try await reopened.events(forRun: runID, after: nil, limit: 10) == [original, next])
    }

    private func temporaryRoot() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("sitation-tests-\(UUID().uuidString)", isDirectory: true)
    }
}
