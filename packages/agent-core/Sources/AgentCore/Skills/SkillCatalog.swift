import Domain
import Foundation
import RuntimeContracts
import SitationFoundation

/// 一个 skill = 一个目录 + 一份 `SKILL.md`。
///
/// 这是本项目唯一的扩展机制，且**只声明不执行**：frontmatter 给元数据，正文是给模型的
/// 指令。Markdown 不是可执行代码，因此可走 CloudKit 同步且不撞 App Store 2.5.2；
/// 真正的能力来自 guest 内的 CLI，由 `bash` 调用、随包组走 ODR 分发。
public struct Skill: Hashable, Sendable {
    public let name: String
    public let description: String
    /// 限定该 skill 允许使用的工具。空表示不限制。
    public let allowedTools: Set<String>
    /// 正文按需读取，不常驻 prompt——渐进披露的落点。
    public let bodyObject: ContentDigest

    public init(name: String, description: String, allowedTools: Set<String>, bodyObject: ContentDigest) {
        self.name = name
        self.description = description
        self.allowedTools = allowedTools
        self.bodyObject = bodyObject
    }

    /// 常驻 prompt 里的一行。只有 name 与 description，正文等模型明确要用时再取。
    public var summaryLine: String { "- \(name)：\(description)" }
}

/// `SKILL.md` 解析。
///
/// frontmatter 用 `---` 包裹，识别 `name` / `description` / `allowed-tools`。
/// 刻意不引入 YAML 依赖：三个标量字段用不上完整 YAML，多一个依赖反而多一处
/// 版本兼容负担。遇到不认识的键就忽略，向前兼容。
public enum SkillParser {
    public static func parse(_ markdown: String) throws -> ParsedSkill {
        let lines = markdown.components(separatedBy: .newlines)
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---" else {
            throw SkillError.missingFrontmatter
        }
        guard let closing = lines.dropFirst().firstIndex(where: {
            $0.trimmingCharacters(in: .whitespaces) == "---"
        }) else {
            throw SkillError.unterminatedFrontmatter
        }

        var fields: [String: String] = [:]
        for line in lines[1..<closing] {
            guard let separator = line.firstIndex(of: ":") else { continue }
            let key = line[line.startIndex..<separator].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: separator)...].trimmingCharacters(in: .whitespaces)
            guard !key.isEmpty else { continue }
            fields[key] = value
        }

        guard let name = fields["name"], !name.isEmpty else {
            throw SkillError.missingField("name")
        }
        guard let description = fields["description"], !description.isEmpty else {
            throw SkillError.missingField("description")
        }

        let allowedTools = (fields["allowed-tools"] ?? "")
            .components(separatedBy: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        let body = lines[(closing + 1)...]
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        return ParsedSkill(
            name: name,
            description: description,
            allowedTools: Set(allowedTools),
            body: body
        )
    }

    public struct ParsedSkill: Hashable, Sendable {
        public let name: String
        public let description: String
        public let allowedTools: Set<String>
        public let body: String
    }
}

public enum SkillError: Error, Hashable, Sendable {
    case missingFrontmatter
    case unterminatedFrontmatter
    case missingField(String)
}

/// skill 目录加载。
///
/// 路径经 `GuestPath(space: .globalSkills, ...)` 构造，不自己拼字符串——
/// 越界检查与"宿主路径不进轨迹"两条都由 `GuestPath` 类型保证。
///
/// 每个 skill 的 digest 应写进 `EnvironmentManifest.configHashes`，于是
/// `resolve(against:)` 天然覆盖 skill 缺失/版本不符的三态结论，不必另造一套校验。
public struct SkillCatalog: Sendable {
    private let filesystem: any FilesystemPort
    private let artifacts: any ArtifactStore

    public init(filesystem: any FilesystemPort, artifacts: any ArtifactStore) {
        self.filesystem = filesystem
        self.artifacts = artifacts
    }

    /// 加载指定名字的 skill。缺失以 `nil` 返回，由调用方决定是产生显式事件还是跳过——
    /// 这里不静默失败也不擅自抛错。
    public func load(name: String) async throws -> Skill? {
        let path = try GuestPath(space: .globalSkills, relativePath: "\(name)/SKILL.md")
        let resolved = try await filesystem.resolve(path, for: .readOnly)
        guard resolved.availability == .available else { return nil }

        let digest = try await filesystem.store(contentsOf: path)
        let data = try await artifacts.get(digest)
        guard let markdown = String(data: data, encoding: .utf8) else {
            throw SkillError.missingFrontmatter
        }
        let parsed = try SkillParser.parse(markdown)
        let bodyObject = try await artifacts.put(
            Data(parsed.body.utf8),
            metadata: ArtifactMetadata(
                byteCount: parsed.body.utf8.count,
                mimeType: "text/markdown; charset=utf-8",
                logicalName: "\(name)/body.md",
                origin: .workspaceFile,
                sensitivity: .normal,
                syncPolicy: .p2
            )
        )
        return Skill(
            name: parsed.name,
            description: parsed.description,
            allowedTools: parsed.allowedTools,
            bodyObject: bodyObject
        )
    }

    /// 取正文。模型决定要用某个 skill 后才调用——渐进披露的第二步。
    public func body(of skill: Skill) async throws -> String {
        let data = try await artifacts.get(skill.bodyObject)
        return String(data: data, encoding: .utf8) ?? ""
    }
}
