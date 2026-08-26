import Foundation

/// secret 槽位名。CLAUDE.md 与 `execution-sync-and-replay.md` §6 要求：env 中的
/// secret 值不进 env digest 对象，只记录稳定 slot 名（如 `provider.anthropic.api-key`），
/// 重放时重新授权。因此轨迹里出现的必须是本类型，而不是字符串值。
public struct SecretSlot: Hashable, Sendable, Codable, CustomStringConvertible {
    public let name: String

    public init(name: String) {
        self.name = name
    }

    public var description: String { name }

    public init(from decoder: any Decoder) throws {
        name = try decoder.singleValueContainer().decode(String.self)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(name)
    }
}

/// 值在内存中的持有形式。`debugDescription` 与 `description` 都不暴露明文，
/// 防止 secret 经由字符串插值进入日志。
public struct SecretValue: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public let slot: SecretSlot
    private let value: String

    public init(slot: SecretSlot, value: String) {
        self.slot = slot
        self.value = value
    }

    /// 仅在真正需要注入时调用，调用点应可被审计。
    public func reveal() -> String { value }

    public var description: String { "SecretValue(\(slot.name))" }
    public var debugDescription: String { description }
}
