import Domain
import Foundation
import RuntimeContracts
import SitationFoundation
import Testing

/// 事件流纪律：append-only、按 eventID 去重、不做 last-write-wins。
@Suite("事件不可变性与去重语义")
struct ExecutionEventTests {
    private func event(_ id: String, _ payload: ExecutionEvent.Payload) -> ExecutionEvent {
        ExecutionEvent(
            eventID: EventID(id),
            runID: RunID("r1"),
            recordedAt: Date(timeIntervalSince1970: 0),
            deviceID: DeviceID("d1"),
            payload: payload
        )
    }

    @Test("相同 eventID 视为同一事件，可用于幂等去重")
    func sameEventIDDeduplicates() {
        let a = event("e1", .runCompleted)
        let b = event("e1", .runCompleted)
        #expect(a == b)
        #expect(Set([a, b]).count == 1)
    }

    @Test("事件类型覆盖冲突与缺包，使异常在时间线中可见")
    func diagnosticEventsExist() throws {
        let conflict = event("e-conflict", .fileConflictDetected(
            path: try GuestPath(space: .sessionWorkspace(SessionID("s1")), relativePath: "a.txt"),
            localDigest: ContentDigest(hashing: Data("local".utf8)),
            remoteDigest: ContentDigest(hashing: Data("remote".utf8))
        ))
        let missing = event("e-missing", .packageGroupMissing(id: "node-base", requiredVersion: "20"))

        // 能编解码是进入同步通道的前提。
        for e in [conflict, missing] {
            let decoded = try JSONDecoder().decode(
                ExecutionEvent.self,
                from: try JSONEncoder().encode(e)
            )
            #expect(decoded == e)
        }
    }

    @Test("退出结果区分正常退出、信号、超时与取消")
    func outcomeDistinguishesTerminationKinds() {
        let outcomes: [CommandOutcome] = [
            .exit(code: 0), .exit(code: 1), .signal(number: 9),
            .timedOut(after: .seconds(30)), .cancelled,
        ]
        #expect(Set(outcomes).count == outcomes.count, "五种终止原因不得互相折叠")
    }

    @Test("stdout chunk 以 byteRange 定位，支持累积成 event page")
    func chunkCarriesByteRange() {
        let e = event("e-out", .stdoutChunk(
            commandID: CommandID("c1"),
            chunkObject: ContentDigest(hashing: Data("chunk".utf8)),
            byteRange: ByteRange(offset: 0, length: 5)
        ))
        guard case let .stdoutChunk(_, _, range) = e.payload else {
            Issue.record("payload 类型不符")
            return
        }
        #expect(range.length == 5)
    }
}
