import Domain
import Foundation
import SitationFoundation
import Testing

/// guest 路径纪律。文档反复强调宿主真实路径不得进入 Prompt 与可移植轨迹，
/// 因此这条约束必须由类型系统与测试共同保证，而不是靠人工检查。
@Suite("guest 路径与宿主路径隔离")
struct GuestPathTests {
    @Test("三类空间渲染为文档规定的稳定前缀")
    func stableGuestPrefixes() throws {
        let sessionID = SessionID("abc123")
        #expect(
            try GuestPath(space: .sessionWorkspace(sessionID), relativePath: "main.py").absolutePath
                == "/sitation/session/abc123/workspace/main.py"
        )
        #expect(
            try GuestPath(space: .globalSkills, relativePath: "review.md").absolutePath
                == "/sitation/global/skills/review.md"
        )
        #expect(
            try GuestPath(space: .globalMemory, relativePath: "notes.md").absolutePath
                == "/sitation/global/memory/notes.md"
        )
        #expect(
            try GuestPath(space: .mount(MountID("m-1")), relativePath: "doc.txt").absolutePath
                == "/sitation/mounts/m-1/doc.txt"
        )
    }

    @Test("空相对路径指向 space root 本身")
    func emptyRelativePathIsRoot() throws {
        let root = try GuestPath(space: .globalSkills)
        #expect(root.absolutePath == "/sitation/global/skills")
        #expect(root.relativePath.isEmpty)
    }

    @Test("路径规范化剥离 . 与多余分隔符")
    func normalizesRelativePath() throws {
        let path = try GuestPath(space: .globalSkills, relativePath: "./a//b/./c.txt")
        #expect(path.absolutePath == "/sitation/global/skills/a/b/c.txt")
    }

    // 越界不是"截断到 root 后继续"，而是显式拒绝：静默钳制会让调用方以为自己写到了
    // 预期位置，越界意图反而被藏起来。
    @Test("逃出 space root 的 .. 被拒绝，而不是静默钳制")
    func rejectsParentTraversal() {
        #expect(throws: GuestPathError.escapesSpaceRoot("../../etc/passwd")) {
            _ = try GuestPath(space: .globalSkills, relativePath: "../../etc/passwd")
        }
    }

    @Test("space 内部的 .. 可以正常回退")
    func allowsInSpaceParentTraversal() throws {
        let path = try GuestPath(space: .globalSkills, relativePath: "a/b/../c.txt")
        #expect(path.absolutePath == "/sitation/global/skills/a/c.txt")
    }

    @Test("appending 同样执行越界检查")
    func appendingEnforcesBoundary() throws {
        let root = try GuestPath(space: .globalMemory)
        #expect(try root.appending("notes.md").absolutePath == "/sitation/global/memory/notes.md")
        #expect(throws: GuestPathError.escapesSpaceRoot("..")) {
            _ = try root.appending("..")
        }
    }

    @Test("编码结果只含 guest 语义，不含宿主绝对路径")
    func encodingCarriesNoHostPath() throws {
        let path = try GuestPath(space: .sessionWorkspace(SessionID("s1")), relativePath: "out.log")
        let data = try JSONEncoder().encode(path)
        let json = String(data: data, encoding: .utf8) ?? ""
        #expect(!json.contains("/Users/"))
        #expect(!json.contains("/var/mobile"))
        #expect(json.contains("s1"))
    }

    @Test("编解码往返保持空间归属")
    func codableRoundTrip() throws {
        let original = try GuestPath(space: .mount(MountID("m-9")), relativePath: "nested/a.txt")
        let decoded = try JSONDecoder().decode(
            GuestPath.self,
            from: try JSONEncoder().encode(original)
        )
        #expect(decoded == original)
        #expect(decoded.absolutePath == "/sitation/mounts/m-9/nested/a.txt")
    }
}
