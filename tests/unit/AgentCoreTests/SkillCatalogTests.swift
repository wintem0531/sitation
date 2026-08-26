import AgentCore
import Foundation
import RuntimeContracts
import SitationFoundation
import Testing

/// 声明式扩展的两条性质：SKILL.md 无需 YAML 依赖即可解析，
/// 且常驻 prompt 只含摘要行、正文按需二次取回（渐进披露）。
@Suite("Skill 声明式扩展与渐进披露")
struct SkillCatalogTests {
    private let skillMarkdown = """
    ---
    name: pdf-extract
    description: 从 PDF 抽取文本并转 markdown
    allowed-tools: bash, read
    ---

    # 步骤

    1. 用 `pdftotext -layout` 转纯文本
    2. 表格区域改用 `camelot`
    """

    @Test("frontmatter 三个标量字段解析正确，正文与 frontmatter 分离")
    func parsesFrontmatterAndBody() throws {
        let parsed = try SkillParser.parse(skillMarkdown)

        #expect(parsed.name == "pdf-extract")
        #expect(parsed.description == "从 PDF 抽取文本并转 markdown")
        #expect(parsed.allowedTools == ["bash", "read"])
        #expect(parsed.body.contains("pdftotext -layout"))
        // 正文不得夹带 frontmatter 分隔符，否则回灌 prompt 时会出现假字段。
        #expect(!parsed.body.contains("---"))
        #expect(!parsed.body.contains("name: pdf-extract"))
    }

    @Test("缺 frontmatter 或缺必填字段时报明确错误，而不是拿到空 skill")
    func rejectsMalformedSkill() throws {
        #expect(throws: SkillError.missingFrontmatter) {
            try SkillParser.parse("# 没有 frontmatter\n正文")
        }
        #expect(throws: SkillError.unterminatedFrontmatter) {
            try SkillParser.parse("---\nname: x\n还没闭合")
        }
        #expect(throws: SkillError.missingField("description")) {
            try SkillParser.parse("---\nname: x\n---\n正文")
        }
    }

    @Test("未声明的 frontmatter 键被忽略，便于日后加字段而不废掉旧 skill")
    func ignoresUnknownKeys() throws {
        let parsed = try SkillParser.parse("""
        ---
        name: x
        description: d
        future-field: 尚未支持的键
        ---
        正文
        """)

        #expect(parsed.name == "x")
        #expect(parsed.allowedTools.isEmpty)
    }

    @Test("渐进披露：目录只给摘要行，正文留在内容寻址存储里按需取")
    func catalogExposesSummaryNotBody() async throws {
        let artifacts = MemoryArtifactStore()
        let filesystem = MemoryFilesystem(artifacts: artifacts)
        await filesystem.seed(
            try GuestPath(space: .globalSkills, relativePath: "pdf-extract/SKILL.md"),
            contents: skillMarkdown
        )
        let catalog = SkillCatalog(filesystem: filesystem, artifacts: artifacts)

        let skill = try await catalog.load(name: "pdf-extract")
        let loaded = try #require(skill)

        // 第一步：常驻 prompt 只放这一行，正文不占上下文。
        #expect(loaded.summaryLine == "- pdf-extract：从 PDF 抽取文本并转 markdown")
        #expect(!loaded.summaryLine.contains("pdftotext"))

        // 第二步：模型选用该 skill 后才取回正文。
        let body = try await catalog.body(of: loaded)
        #expect(body.contains("pdftotext -layout"))
    }

    @Test("skill 不存在时返回 nil，而不是抛错中断整条 loop")
    func missingSkillIsNil() async throws {
        let artifacts = MemoryArtifactStore()
        let catalog = SkillCatalog(
            filesystem: MemoryFilesystem(artifacts: artifacts),
            artifacts: artifacts
        )

        #expect(try await catalog.load(name: "不存在") == nil)
    }
}
