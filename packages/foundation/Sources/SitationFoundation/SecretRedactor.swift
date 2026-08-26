import Foundation

/// 落盘前的 secret 脱敏器。
///
/// CLAUDE.md：日志、stdout/stderr、env、配置、文件在进入内容寻址存储前做 secret
/// scanning/redaction。这里刻意做两层：
///
/// 1. **已登记值的精确替换**。授权时已知的 secret 值按最长优先替换成 slot 引用，
///    这样轨迹里留下的是"这一步用了哪个槽位"，重放时重新授权即可。
/// 2. **未登记形态的模式兜底**。用户可能把 token 直接敲进命令行，App 从未登记过它。
///    只做精确替换会漏掉这类值，因此对常见 token 形态额外扫一遍。
///
/// 两层都不试图判断"这看起来像不像敏感信息"——宁可多脱敏一个字符串，也不让 token
/// 进入内容寻址存储。对象一旦按 hash 落盘就会被复用和同步，事后清理无法追回。
public struct SecretRedactor: Sendable {
    /// 未登记值的替换文本。不带槽位名，因为此时并不知道它属于哪个槽位。
    public static let unknownPlaceholder = "[redacted:unknown-secret]"

    private let orderedSecrets: [(value: String, replacement: String)]
    private let patterns: [NSRegularExpression]

    /// - Parameters:
    ///   - secrets: 已登记的 slot 到明文值的映射。空值会被忽略，否则会把整段文本切碎。
    ///   - additionalPatterns: 额外的 token 形态正则，用于补充内置模式。
    public init(secrets: [SecretSlot: String], additionalPatterns: [String] = []) {
        // 长值优先，避免短值先命中后把长值切成碎片，反而留下可识别残段。
        orderedSecrets = secrets
            .filter { !$0.value.isEmpty }
            .sorted { lhs, rhs in
                lhs.value.count == rhs.value.count
                    ? lhs.key.name < rhs.key.name
                    : lhs.value.count > rhs.value.count
            }
            .map { ($0.value, Self.reference(for: $0.key)) }

        patterns = (Self.builtinPatterns + additionalPatterns).compactMap {
            try? NSRegularExpression(pattern: $0)
        }
    }

    /// 轨迹里出现的 slot 引用形式。保留槽位名是有意的：它不是秘密，
    /// 而是重放时判断"需要重新授权哪一项"的依据。
    public static func reference(for slot: SecretSlot) -> String {
        "[redacted:\(slot.name)]"
    }

    public func redact(_ text: String) -> String {
        var result = text
        for entry in orderedSecrets {
            result = result.replacingOccurrences(of: entry.value, with: entry.replacement)
        }
        for pattern in patterns {
            result = pattern.stringByReplacingMatches(
                in: result,
                range: NSRange(result.startIndex..., in: result),
                withTemplate: Self.unknownPlaceholder
            )
        }
        return result
    }

    /// 对二进制块做脱敏。非 UTF-8 内容原样返回：无法解码的字节流里做字符串替换
    /// 只会破坏内容，且此类对象本就不该按文本处理。
    public func redact(_ data: Data) -> Data {
        guard let text = String(data: data, encoding: .utf8) else { return data }
        return Data(redact(text).utf8)
    }

    /// 文本是否仍含已登记 secret。用于在写入路径上加断言，而不是只在事后检查。
    public func containsRegisteredSecret(_ text: String) -> Bool {
        orderedSecrets.contains { text.contains($0.value) }
    }

    /// 常见 token 形态。覆盖的是"用户会手输进命令行"的那些，不追求穷尽。
    private static let builtinPatterns: [String] = [
        // GitHub personal access token / OAuth / server / refresh token
        #"gh[pousr]_[A-Za-z0-9]{16,}"#,
        #"github_pat_[A-Za-z0-9_]{20,}"#,
        // Anthropic / OpenAI 风格
        #"sk-ant-[A-Za-z0-9\-_]{16,}"#,
        #"sk-[A-Za-z0-9]{32,}"#,
        // AWS access key id 与 Slack token
        #"AKIA[0-9A-Z]{16}"#,
        #"xox[baprs]-[A-Za-z0-9\-]{10,}"#,
        // PEM 私钥块的起始行，命中即说明整段都不该落盘
        #"-----BEGIN [A-Z ]*PRIVATE KEY-----"#,
    ]
}
