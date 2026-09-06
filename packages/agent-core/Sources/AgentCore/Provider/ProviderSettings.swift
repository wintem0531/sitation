import Foundation
import SitationFoundation

/// provider 的非敏感配置。
///
/// 刻意与 API key 分开：这份结构会进 `UserDefaults`、导出包与日后的同步通道，
/// key 只进 Keychain。两者若合成一个类型，任何一次"顺手整体序列化"都会把 key 带出去。
/// 因此这里连 key 的字段都不存在——只存 `secretSlot`，即"该去哪个槽位取"。
public struct ProviderSettings: Hashable, Sendable, Codable {
    public var kind: Kind
    /// 模型标识。由用户填写而不是写死枚举：模型发布节奏远快于 App 发版，
    /// 枚举化会让新模型必须等一次更新才能用。
    public var modelID: String
    /// 自定义端点。留空即用 provider 默认值。用于代理与兼容网关。
    public var baseURLText: String
    public var maxOutputTokens: Int
    /// 上下文上限。`ModelProvider.contextWindowTokens` 据此声明，compact 阈值随之变化，
    /// 所以换模型时要一并改——写死常量会让阈值在换模型后失准。
    public var contextWindowTokens: Int

    public init(
        kind: Kind = .anthropic,
        modelID: String = Kind.anthropic.defaultModelID,
        baseURLText: String = "",
        maxOutputTokens: Int = 4096,
        contextWindowTokens: Int = 200_000
    ) {
        self.kind = kind
        self.modelID = modelID
        self.baseURLText = baseURLText
        self.maxOutputTokens = maxOutputTokens
        self.contextWindowTokens = contextWindowTokens
    }

    public enum Kind: String, Hashable, Sendable, Codable, CaseIterable, Identifiable {
        case anthropic
        case openAICompatible = "openai-compatible"
        /// 离线脚本 provider。列进来是因为"不配置任何 key 也能验证 loop 与界面"
        /// 应当是用户可选状态，而不是只有测试代码才走得到的路径。
        case offlineFake = "offline-fake"

        public var id: String { rawValue }

        public var displayName: String {
            switch self {
            case .anthropic: "Anthropic"
            case .openAICompatible: "OpenAI 兼容"
            case .offlineFake: "离线示例（不出网）"
            }
        }

        /// 该 provider 取 key 的槽位。离线 fake 无 key，故为 nil。
        public var secretSlot: SecretSlot? {
            switch self {
            case .anthropic: .anthropicAPIKey
            case .openAICompatible: .openAIAPIKey
            case .offlineFake: nil
            }
        }

        public var defaultModelID: String {
            switch self {
            case .anthropic: "claude-opus-5"
            case .openAICompatible: "gpt-5"
            case .offlineFake: "offline-fake"
            }
        }

        public var defaultBaseURLText: String {
            switch self {
            case .anthropic: "https://api.anthropic.com"
            case .openAICompatible: "https://api.openai.com/v1"
            case .offlineFake: ""
            }
        }
    }

    /// Validate before saving or probing so a typo cannot silently select another endpoint.
    public var validationMessage: String? {
        guard kind != .offlineFake else { return nil }
        guard !modelID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return "请填写模型 ID。" }
        let value = baseURLText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !value.isEmpty {
            guard let url = URL(string: value), let scheme = url.scheme?.lowercased(),
                  ["http", "https"].contains(scheme), let host = url.host, !host.isEmpty,
                  url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else {
                return "请输入完整的 HTTP 或 HTTPS 地址，不包含密钥、查询参数或片段。"
            }
        }
        guard maxOutputTokens > 0, contextWindowTokens > maxOutputTokens else {
            return "输出 tokens 须大于 0，且小于上下文 tokens。"
        }
        return nil
    }

    /// 解析后的端点。非法输入回落到默认值而不是抛错：一个打错的 URL 不该让整个
    /// 设置界面无法保存，它的后果应当在发请求时以明确的网络错误呈现。
    public var resolvedBaseURL: URL? {
        let trimmed = baseURLText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return URL(string: kind.defaultBaseURLText)
        }
        return URL(string: trimmed) ?? URL(string: kind.defaultBaseURLText)
    }

    /// 配置是否完整到可以发请求。缺什么由调用方转成界面提示，
    /// 不在这里直接生成文案——同一判断在 CLI 上要给出不同的措辞。
    /// OpenAI 兼容服务常部署在内网且不要求 key；有 key 时仍按 Bearer 发送。
    /// Anthropic 官方接口则始终要求 key。
    public var requiresAPIKey: Bool { kind == .anthropic }
}
