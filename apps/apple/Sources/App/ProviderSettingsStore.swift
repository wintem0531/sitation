import AgentCore
import Foundation
import SitationFoundation

/// `ProviderSettings` 的持久化。
///
/// 用 `UserDefaults` 而不是 SQLite：这份数据是**设备本地偏好**，不是会话真相源，也不进
/// 同步通道（换设备时端点与模型可能本就该不同）。放进事件流反而会让"改一次模型"变成一条
/// 需要同步与合并的事件。
///
/// 这里存的每个字段都非敏感——`ProviderSettings` 里根本没有 key 字段，只有 slot 名。
/// key 走 `KeychainSecretStore`，两条路径不共用序列化。
struct ProviderSettingsStore {
    private static let key = "provider.settings.v1"

    private let defaults: UserDefaults
    private let defaultSettings: ProviderSettings

    init(defaults: UserDefaults = .standard, defaultSettings: ProviderSettings = ProviderSettings()) {
        self.defaults = defaults
        self.defaultSettings = defaultSettings
    }

    func load() -> ProviderSettings {
        guard let data = defaults.data(forKey: Self.key) else { return defaultSettings }
        // 解不出来就回落默认值而不是抛错：一个旧版本残留的编码不该让 App 起不来，
        // 用户重新在设置里选一次即可，而设置界面本身不依赖这份数据能否解出。
        guard let decoded = try? JSONDecoder().decode(ProviderSettings.self, from: data) else {
            return defaultSettings
        }
        return decoded
    }

    func save(_ settings: ProviderSettings) {
        guard let data = try? JSONEncoder().encode(settings) else { return }
        defaults.set(data, forKey: Self.key)
    }
}

/// 设备标识。
///
/// 事件要记 `deviceID` 用于跨设备分支诊断，所以它必须在同一台设备上跨启动稳定；
/// 又不能是任何可用于追踪用户的硬件标识，所以首次运行时生成一个随机 ULID 存下来。
struct DeviceIdentity {
    private static let key = "device.identity.v1"

    static func current(defaults: UserDefaults = .standard) -> String {
        if let existing = defaults.string(forKey: Self.key), !existing.isEmpty {
            return existing
        }
        let generated = DeviceID.generate().rawValue
        defaults.set(generated, forKey: Self.key)
        return generated
    }
}
