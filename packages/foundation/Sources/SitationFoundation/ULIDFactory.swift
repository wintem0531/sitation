import Foundation

/// ULID 生成器。事件 ID 必须按时间可排序：`execution-sync-and-replay.md` §3.4 要求
/// event stream 为 append-only 且以 eventID 去重，可排序 ID 让本地 projection
/// 不必额外维护序号列。
public enum ULIDFactory {
    static let encoding = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")
    static let timestampLength = 10
    static let randomnessLength = 16

    public static func make(now: Date = Date(), using generator: inout some RandomNumberGenerator) -> String {
        var result = ""
        result.reserveCapacity(timestampLength + randomnessLength)

        var milliseconds = UInt64(max(0, now.timeIntervalSince1970 * 1000))
        var timestamp = [Character](repeating: encoding[0], count: timestampLength)
        for index in stride(from: timestampLength - 1, through: 0, by: -1) {
            timestamp[index] = encoding[Int(milliseconds % 32)]
            milliseconds /= 32
        }
        result.append(contentsOf: timestamp)

        for _ in 0 ..< randomnessLength {
            result.append(encoding[Int(generator.next(upperBound: UInt64(32)))])
        }
        return result
    }
}
