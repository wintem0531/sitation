import Foundation

/// 类型安全的标识符包装。避免 sessionID/runID/stepID 在调用点被互相错传。
public struct TypedID<Scope>: Hashable, Sendable, Codable, CustomStringConvertible {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    /// 调用点简写。标识符的语义已由 `Scope` 表达，参数标签在此只增噪音。
    public init(_ rawValue: String) {
        self.rawValue = rawValue
    }

    /// 生成新标识符。ULID 使其按**毫秒**可排序；同毫秒内的先后顺序不作保证。
    public static func generate(now: Date = Date(), random: (any RandomNumberGenerator)? = nil) -> Self {
        var generator = random ?? SystemRandomNumberGenerator()
        return Self(rawValue: ULIDFactory.make(now: now, using: &generator))
    }

    /// 生成严格大于 `previous` 的标识符，用于"排序结果必须等于产生顺序"的场合
    /// （事件日志）。同毫秒内连发的事件靠此保持有序，见 `ULIDFactory.makeMonotonic`。
    public static func generate(
        after previous: Self?,
        now: Date = Date(),
        random: (any RandomNumberGenerator)? = nil
    ) -> Self {
        var generator = random ?? SystemRandomNumberGenerator()
        return Self(rawValue: ULIDFactory.makeMonotonic(previous: previous?.rawValue, now: now, using: &generator))
    }

    public var description: String { rawValue }

    public init(from decoder: any Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(String.self)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

public enum SessionScope: Sendable {}
public enum RunScope: Sendable {}
public enum StepScope: Sendable {}
public enum EventScope: Sendable {}
public enum CommandScope: Sendable {}
public enum CheckpointScope: Sendable {}
public enum MountScope: Sendable {}
public enum DeviceScope: Sendable {}
public enum PermissionGrantScope: Sendable {}

public typealias SessionID = TypedID<SessionScope>
public typealias RunID = TypedID<RunScope>
public typealias StepID = TypedID<StepScope>
public typealias EventID = TypedID<EventScope>
public typealias CommandID = TypedID<CommandScope>
public typealias CheckpointID = TypedID<CheckpointScope>
public typealias MountID = TypedID<MountScope>
public typealias DeviceID = TypedID<DeviceScope>
public typealias PermissionGrantID = TypedID<PermissionGrantScope>
