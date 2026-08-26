import Foundation

/// guest 内部路径。`system-architecture.md` §7.1 规定三类文件空间，且宿主真实路径
/// 不得进入 Prompt 和可移植轨迹。把 guest 路径做成独立类型，宿主路径就无法被误当作
/// guest 路径传给 `RuntimePort`。
public struct GuestPath: Hashable, Sendable, Codable, CustomStringConvertible {
    public enum Space: Sendable, Hashable, Codable {
        case sessionWorkspace(SessionID)
        case globalSkills
        case globalMemory
        case mount(MountID)

        var rootPath: String {
            switch self {
            case let .sessionWorkspace(sessionID): "/sitation/session/\(sessionID.rawValue)/workspace"
            case .globalSkills: "/sitation/global/skills"
            case .globalMemory: "/sitation/global/memory"
            case let .mount(mountID): "/sitation/mounts/\(mountID.rawValue)"
            }
        }
    }

    public let space: Space
    /// 相对 space root 的规范化路径，不含前导斜杠；指向 root 本身时为空串。
    public let relativePath: String

    /// 拼接并做越界检查。`..` 逃逸、绝对路径注入都在这里被拒绝，
    /// 而不是留给各个 runtime adapter 各自实现（`system-architecture.md` §5.2）。
    public init(space: Space, relativePath: String = "") throws {
        var components: [String] = []
        for component in relativePath.split(separator: "/", omittingEmptySubsequences: true) {
            switch component {
            case ".":
                continue
            case "..":
                guard !components.isEmpty else {
                    throw GuestPathError.escapesSpaceRoot(relativePath)
                }
                components.removeLast()
            default:
                components.append(String(component))
            }
        }
        self.space = space
        self.relativePath = components.joined(separator: "/")
    }

    public var absolutePath: String {
        relativePath.isEmpty ? space.rootPath : "\(space.rootPath)/\(relativePath)"
    }

    public var description: String { absolutePath }

    public func appending(_ component: String) throws -> GuestPath {
        let joined = relativePath.isEmpty ? component : "\(relativePath)/\(component)"
        return try GuestPath(space: space, relativePath: joined)
    }
}

public enum GuestPathError: Error, Equatable, Sendable {
    case escapesSpaceRoot(String)
    case unrecognizedSpace(String)
}
