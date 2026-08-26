import Foundation
import SitationFoundation
import Testing

/// 事件流的因果顺序依赖「按 eventID 排序 == append 顺序」。
/// 一次工具往返的十来条事件通常落在同一毫秒，普通 ULID 在该粒度内由随机位主导，
/// 因此写入侧必须用单调生成。
@Suite("ULID 排序保证")
struct ULIDOrderingTests {
    @Test("同一毫秒内连续单调生成，严格递增")
    func monotonicWithinSameMillisecond() {
        let fixed = Date(timeIntervalSince1970: 1_700_000_000)
        var previous: EventID?
        var ids: [EventID] = []

        for _ in 0 ..< 200 {
            let next = EventID.generate(after: previous, now: fixed)
            ids.append(next)
            previous = next
        }

        #expect(ids == ids.sorted { $0.rawValue < $1.rawValue })
        #expect(Set(ids).count == ids.count)
    }

    @Test("时间戳推进到更晚毫秒时正常重取随机位，仍保持递增")
    func stillIncreasesAcrossMilliseconds() {
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        var previous: EventID?
        var ids: [EventID] = []

        for offset in 0 ..< 50 {
            let next = EventID.generate(after: previous, now: base.addingTimeInterval(Double(offset) * 0.002))
            ids.append(next)
            previous = next
        }

        #expect(ids == ids.sorted { $0.rawValue < $1.rawValue })
    }

    @Test("时钟回拨时不产生更小的 ID：单调性优先于时间戳真实性")
    func clockRegressionDoesNotBreakOrder() {
        let later = Date(timeIntervalSince1970: 1_700_000_000)
        let earlier = later.addingTimeInterval(-3600)

        let first = EventID.generate(after: nil, now: later)
        let second = EventID.generate(after: first, now: earlier)

        #expect(second.rawValue > first.rawValue)
    }

    @Test("ULID 长度固定 26 字符，保证定长比较即字典序")
    func fixedLength() {
        let id = EventID.generate(after: nil)
        #expect(id.rawValue.count == 26)
    }
}
