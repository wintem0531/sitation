import Foundation

/// ULID 生成器。事件 ID 必须按时间可排序：`execution-sync-and-replay.md` §3.4 要求
/// event stream 为 append-only 且以 eventID 去重，可排序 ID 让本地 projection
/// 不必额外维护序号列。
///
/// 注意 `make` 只保证**毫秒级**有序：同一毫秒内 16 位随机部分主导比较结果。
/// 需要"append 顺序 == ID 顺序"的写入侧（事件日志）必须改用 `makeMonotonic`。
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

    /// 生成严格大于 `previous` 的 ULID。
    ///
    /// 事件流里"`toolCallStarted` 有而收尾无即为悬挂 step"这条判据，前提是排序后的
    /// 事件顺序等于 append 顺序。而一次工具往返的十来条事件通常落在同一毫秒，
    /// 此时 `make` 的随机部分会把顺序打乱。ULID 规范对此的处方就是单调模式：
    /// 同毫秒内不重新取随机数，而是把上一个 ID 的随机部分 +1。
    ///
    /// `previous` 为 nil，或时间戳已经推进到更晚的毫秒时，退回普通生成。
    public static func makeMonotonic(
        previous: String?,
        now: Date = Date(),
        using generator: inout some RandomNumberGenerator
    ) -> String {
        let fresh = make(now: now, using: &generator)
        guard let previous, previous.count == timestampLength + randomnessLength else { return fresh }
        // 时间戳部分定长且用同一字母表，字典序即数值序。
        guard fresh <= previous else { return fresh }
        return increment(previous) ?? fresh
    }

    /// 把 ULID 的随机部分当作 base32 大整数 +1。全 Z（已到该毫秒上限）时返回 nil。
    static func increment(_ ulid: String) -> String? {
        var characters = Array(ulid)
        var index = characters.count - 1
        while index >= timestampLength {
            guard let position = encoding.firstIndex(of: characters[index]) else { return nil }
            if position < encoding.count - 1 {
                characters[index] = encoding[position + 1]
                return String(characters)
            }
            characters[index] = encoding[0]
            index -= 1
        }
        return nil
    }
}
