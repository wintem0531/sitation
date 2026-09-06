import Foundation
import Persistence
import RuntimeContracts
import SitationFoundation
import Testing

@Suite("文件预览边界")
struct WorkspacePreviewTests {
    @Test("文本预览支持 UTF-8 截断，不把二进制当文本")
    func boundedPreview() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let fs = try LocalWorkspaceFilesystem(rootURL: root, artifacts: EphemeralArtifactStore())
        let path = try GuestPath(space: .sessionWorkspace(.generate()), relativePath: "hello.md")
        _ = try await fs.writeAtomically(Data("你好世界".utf8), to: path)
        let value = try await fs.preview(path, byteLimit: 7)
        #expect(value.text == "你好")
        #expect(value.isTruncated)
        #expect(value.byteCount == 12)
        _ = try await fs.writeAtomically(Data([0, 255, 17]), to: path)
        #expect(try await fs.preview(path).text == nil)
        #expect(try await !fs.preview(path).isTruncated)
    }

    @Test("预览拒绝逃出项目的符号链接")
    func symlinkEscape() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let fs = try LocalWorkspaceFilesystem(rootURL: root, artifacts: EphemeralArtifactStore())
        let id = SessionID.generate()
        try await fs.ensureWorkspace(for: id)
        let outside = root.appendingPathComponent("outside.txt")
        try Data("private".utf8).write(to: outside)
        let link = root.appendingPathComponent("sessions/\(id.rawValue)/workspace/link.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        let path = try GuestPath(space: .sessionWorkspace(id), relativePath: "link.txt")
        await #expect(throws: LocalWorkspaceError.self) { try await fs.preview(path) }
        await #expect(throws: LocalWorkspaceError.self) { try await fs.writeAtomically(Data("changed".utf8), to: path) }
        #expect(try String(contentsOf: outside, encoding: .utf8) == "private")
    }
}
