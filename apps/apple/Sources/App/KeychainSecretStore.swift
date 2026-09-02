import Foundation
import Security
import SitationFoundation

/// Keychain 版 `SecretStore`。
///
/// 放在 App 层而非 foundation：Keychain 是平台设施，把它写进可共享层会让
/// "packages 与平台无关"这条边界失效。foundation 只留协议与内存实现。
///
/// 可访问性固定为 `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`：
/// - `WhenUnlocked` —— 锁屏状态下后台不该还能拿 key 出网；
/// - `ThisDeviceOnly` —— 阻止随 iCloud Keychain 与设备备份外流。CLAUDE.md 要求
///   token 进 Keychain 且不入同步通道，跨设备各自授权，而不是把 key 同步过去。
struct KeychainSecretStore: SecretStore {
    /// Keychain 中的服务名。改动它等于让已存的 key"消失"，因此写死不做配置。
    static let service = "dev.sitation.secrets"

    private let service: String

    init(service: String = KeychainSecretStore.service) {
        self.service = service
    }

    func store(_ value: SecretValue) throws {
        let data = Data(value.reveal().utf8)
        let query = baseQuery(for: value.slot)

        // 先试更新。SecItemAdd 对已存在的项返回 errSecDuplicateItem，
        // 直接删了重加会在删除成功、添加失败时留下"key 凭空丢失"的状态。
        let updateStatus = SecItemUpdate(
            query as CFDictionary,
            [kSecValueData as String: data] as CFDictionary
        )
        if updateStatus == errSecSuccess { return }
        guard updateStatus == errSecItemNotFound else {
            throw KeychainError.operationFailed(status: updateStatus, slot: value.slot)
        }

        var insert = query
        insert[kSecValueData as String] = data
        insert[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let addStatus = SecItemAdd(insert as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            throw KeychainError.operationFailed(status: addStatus, slot: value.slot)
        }
    }

    func load(_ slot: SecretSlot) throws -> SecretValue? {
        var query = baseQuery(for: slot)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        // 未配置与"Keychain 本身出错"必须分开：前者要引导用户去填，
        // 后者要如实报错，混为一谈会让一次读取失败被当成"用户还没配"。
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else {
            throw KeychainError.operationFailed(status: status, slot: slot)
        }
        guard let data = item as? Data, let text = String(data: data, encoding: .utf8) else {
            throw KeychainError.malformedItem(slot: slot)
        }
        return SecretValue(slot: slot, value: text)
    }

    /// 只问"在不在"，不把明文读进内存。UI 展示配置状态走这条，不走 `load`。
    func contains(_ slot: SecretSlot) throws -> Bool {
        var query = baseQuery(for: slot)
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        let status = SecItemCopyMatching(query as CFDictionary, nil)
        if status == errSecItemNotFound { return false }
        guard status == errSecSuccess else {
            throw KeychainError.operationFailed(status: status, slot: slot)
        }
        return true
    }

    func remove(_ slot: SecretSlot) throws {
        let status = SecItemDelete(baseQuery(for: slot) as CFDictionary)
        // 删一个本就不存在的项视为成功：调用方的意图是"确保它没了"。
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError.operationFailed(status: status, slot: slot)
        }
    }

    private func baseQuery(for slot: SecretSlot) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: slot.name,
        ]
    }
}

enum KeychainError: Error, LocalizedError {
    /// 只带状态码与槽位名，不带值。
    case operationFailed(status: OSStatus, slot: SecretSlot)
    case malformedItem(slot: SecretSlot)

    var errorDescription: String? {
        switch self {
        case let .operationFailed(status, slot):
            let detail = SecCopyErrorMessageString(status, nil) as String? ?? "OSStatus \(status)"
            return "钥匙串操作失败（\(slot.name)）：\(detail)"
        case let .malformedItem(slot):
            return "钥匙串中 \(slot.name) 的内容无法解码"
        }
    }
}
