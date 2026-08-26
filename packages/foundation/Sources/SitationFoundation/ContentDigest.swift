import CryptoKit
import Foundation

/// 内容寻址摘要。`system-architecture.md` §2 与 ADR 0001 §4.4 都以 `sha256:<hex>`
/// 作为对象、包组、环境清单的统一引用形式，因此在 foundation 层固定该表示。
public struct ContentDigest: Hashable, Sendable, Codable, CustomStringConvertible {
    public enum Algorithm: String, Sendable, Codable {
        case sha256
    }

    public let algorithm: Algorithm
    /// 小写 hex，不含算法前缀。
    public let hexValue: String

    public init(algorithm: Algorithm = .sha256, hexValue: String) throws {
        let normalized = hexValue.lowercased()
        guard normalized.count == 64, normalized.allSatisfy(\.isHexDigit) else {
            throw ContentDigestError.malformedHexValue(hexValue)
        }
        self.algorithm = algorithm
        self.hexValue = normalized
    }

    public init(hashing data: Data) {
        algorithm = .sha256
        hexValue = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// 解析 `sha256:abc...` 形式。事件、清单与 lockfile 中的引用都走这里，
    /// 避免各层各自做字符串切分。
    public init(parsing text: String) throws {
        let parts = text.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, let algorithm = Algorithm(rawValue: String(parts[0])) else {
            throw ContentDigestError.malformedReference(text)
        }
        try self.init(algorithm: algorithm, hexValue: String(parts[1]))
    }

    public var description: String { "\(algorithm.rawValue):\(hexValue)" }

    /// CAS 落盘路径。对应 `execution-sync-and-replay.md` §3.3 的
    /// `objects/sha256/ab/cd/<full-digest>` 布局，分片以避免单目录条目过多。
    public var storageRelativePath: String {
        let first = hexValue.prefix(2)
        let second = hexValue.dropFirst(2).prefix(2)
        return "objects/\(algorithm.rawValue)/\(first)/\(second)/\(hexValue)"
    }

    public init(from decoder: any Decoder) throws {
        try self.init(parsing: decoder.singleValueContainer().decode(String.self))
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(description)
    }
}

public enum ContentDigestError: Error, Equatable, Sendable {
    case malformedHexValue(String)
    case malformedReference(String)
}
