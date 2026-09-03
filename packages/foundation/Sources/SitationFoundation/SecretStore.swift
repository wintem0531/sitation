import Foundation

/// secret 的持久化出入口。
///
/// CLAUDE.md：token 进 Keychain，不注入通用环境变量。把它抽成协议而不是让上层直接调
/// Security framework，是为了让"值只在 `store`/`load` 两处经手"这件事可审计：
/// 平台实现（Keychain）在 App 层，可共享层只见协议，因此 CLI 或测试可以换实现而不必
/// 把 Keychain 的可用性变成正确性前提。
///
/// 只按 slot 寻址。slot 名（如 `provider.anthropic.api-key`）本身不是秘密——
/// 它正是轨迹里允许出现的那一半，重放时据它判断要重新授权哪一项。
public protocol SecretStore: Sendable {
    /// 写入或覆盖。同名 slot 直接替换，不保留历史：secret 没有"旧版本仍然有用"的场合。
    func store(_ value: SecretValue) throws

    /// 取出明文。返回 `nil` 表示未配置，与"取失败"区分开——
    /// 前者是正常的未配置状态，UI 该引导用户去填；后者是钥匙串本身出了问题。
    func load(_ slot: SecretSlot) throws -> SecretValue?

    /// 是否已配置。刻意与 `load` 分开：UI 只需要知道有没有，不需要把明文读进内存。
    func contains(_ slot: SecretSlot) throws -> Bool

    func remove(_ slot: SecretSlot) throws
}

/// 进程内实现。测试与"用户选择不持久化"两种场合共用。
///
/// 不是 Keychain 的降级替身：它一旦被当成回退路径，"secret 只落 Keychain"这条纪律
/// 就会在钥匙串不可用的机器上悄悄失效。选用它必须是调用点的显式决定。
public final class InMemorySecretStore: SecretStore {
    private let lock = NSLock()
    private nonisolated(unsafe) var values: [SecretSlot: String] = [:]

    public init() {}

    public func store(_ value: SecretValue) throws {
        lock.withLock { values[value.slot] = value.reveal() }
    }

    public func load(_ slot: SecretSlot) throws -> SecretValue? {
        lock.withLock {
            values[slot].map { SecretValue(slot: slot, value: $0) }
        }
    }

    public func contains(_ slot: SecretSlot) throws -> Bool {
        lock.withLock { values[slot] != nil }
    }

    public func remove(_ slot: SecretSlot) throws {
        lock.withLock { values[slot] = nil }
    }
}

/// 已知 slot。
///
/// 集中声明而不是各调用点写字符串字面量：slot 名会进入轨迹并在重放时用于匹配，
/// 一处拼错就变成一个永远匹配不上的槽位，而这种错误在运行时不会报错。
public extension SecretSlot {
    static let anthropicAPIKey = SecretSlot(name: "provider.anthropic.api-key")
    static let openAIAPIKey = SecretSlot(name: "provider.openai-compatible.api-key")
}
