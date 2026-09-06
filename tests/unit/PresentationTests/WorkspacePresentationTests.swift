import Foundation
import Presentation
import SitationFoundation
import Testing

@Suite("会话目录与消息展示")
struct WorkspacePresentationTests {
    @Test("旧目录缺少新增字段时仍能恢复会话，更新后可重开")
    func legacyCatalogMigration() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("catalog.json")
        let store = WorkspaceCatalogStore(fileURL: file)
        let entry = WorkspaceEntry(sessionID: .generate(), runID: .generate(), kind: .project,
                                   title: "旧项目", createdAt: Date(), updatedAt: Date())
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode([entry])
        let raw = try #require(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        #expect(raw[0]["draft"] == nil)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try data.write(to: file)
        var loaded = try store.load()
        #expect(loaded[0].sessionID == entry.sessionID)
        #expect(abs(loaded[0].createdAt.timeIntervalSince(entry.createdAt)) < 1)
        #expect(!loaded[0].isArchived && !loaded[0].isPinned)
        loaded[0].title = "重命名"
        loaded[0].draft = "切换后继续输入\n第二行"
        loaded[0].instructions = "中文回答"
        loaded[0].pinnedAt = Date()
        loaded[0].archivedAt = Date()
        try store.save(loaded)
        let reopened = try WorkspaceCatalogStore(fileURL: file).load()
        #expect(reopened == loaded)
        loaded[0].archivedAt = nil
        try store.save(loaded)
        #expect(try store.load()[0].draft == "切换后继续输入\n第二行")
        #expect(try !store.load()[0].isArchived)
    }

    @Test("损坏的目录报错，不当作空目录覆盖")
    func corruptCatalogFails() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("not json".utf8).write(to: file)
        #expect(throws: (any Error).self) { try WorkspaceCatalogStore(fileURL: file).load() }
        #expect(try String(contentsOf: file, encoding: .utf8) == "not json")
    }

    @Test("置顶优先，普通记录按更新时间排序")
    func sidebarOrdering() {
        let date = Date()
        var pinned = WorkspaceEntry(sessionID: .generate(), runID: .generate(), kind: .chat,
                                    title: "旧置顶", createdAt: date, updatedAt: date)
        pinned.pinnedAt = date
        let recent = WorkspaceEntry(sessionID: .generate(), runID: .generate(), kind: .chat,
                                    title: "新记录", createdAt: date, updatedAt: date.addingTimeInterval(100))
        #expect([recent, pinned].sorted(by: WorkspaceEntry.sidebarOrder).map(\.title) == ["旧置顶", "新记录"])
    }

    @Test("标题、列表、引用与代码保留结构，代码不被 Markdown 改写")
    func markdownBlocks() {
        let blocks = MessageBlock.parse("# 标题\n\n**正文**\n\n- 第一项\n2. 第二项\n> 引用\n```swift\n  let x = \"**literal**\"\n```\n结束")
        #expect(blocks.map(\.kind) == [.heading(1), .paragraph, .bullet("•"), .bullet("2."), .quote, .code(language: "swift"), .paragraph])
        #expect(blocks[5].text == "  let x = \"**literal**\"")
        #expect(Set(blocks.map(\.id)).count == blocks.count)
    }

    @Test("流式未闭合围栏、长围栏和 CRLF 保持代码边界")
    func streamingFences() {
        let partial = MessageBlock.parse("开始\r\n\r\n````md\r\n```\r\n# 仍然是代码")
        #expect(partial.count == 2)
        #expect(partial[1].kind == .code(language: "md"))
        #expect(partial[1].text == "```\n# 仍然是代码")
        #expect(MessageBlock.parse("~~~python\nprint(1)\n~~~").first?.text == "print(1)")
    }
}
