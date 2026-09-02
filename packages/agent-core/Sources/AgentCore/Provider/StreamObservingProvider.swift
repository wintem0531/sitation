import Domain
import Foundation
import SitationFoundation

/// 流式增量的旁路观察。
///
/// 存在的理由：`AgentLoop` 只在一轮结束后落 `modelResponseCompleted`，事件流里没有
/// "正在输出"这个中间态。若 UI 只看事件流，模型说话期间界面是空的——一轮可能要十几秒。
///
/// 做成装饰器而不是改 loop：loop 的语义是"事件是唯一真相"，为了界面手感在里面加一条
/// 旁路输出会让这句话不再成立。装饰器把增量复制一份给 UI，同时原样透传给 loop，
/// 落盘内容与事件形状都不变——UI 上的临时文本随后被正式的 assistant 消息替换。
///
/// 观察值刻意用 `AsyncStream.Continuation` 而不是回调：回调若在内部各起一个
/// `Task { @MainActor in ... }`，多个 task 的执行顺序不保证，文本增量会被打乱顺序拼接。
/// `AsyncStream` 保证 FIFO，消费端在单个 task 里顺序取用即可。
public struct StreamObservingProvider: ModelProvider {
    /// 旁路信号。只有 UI 关心的两件事：文本在长、这一轮结束了。
    public enum Signal: Sendable {
        case textDelta(requestID: String, text: String)
        /// 这一轮的流已收尾（正常或出错）。UI 据此停止显示"正在输出"。
        /// 出错时 `error` 有值——不把它咽掉，否则界面会停在一个没有下文的状态。
        case finished(requestID: String, error: (any Error)?)
    }

    private let wrapped: any ModelProvider
    private let sink: AsyncStream<Signal>.Continuation

    public init(wrapping provider: any ModelProvider, sink: AsyncStream<Signal>.Continuation) {
        wrapped = provider
        self.sink = sink
    }

    public var identifier: String { wrapped.identifier }
    public var isAvailableOffline: Bool { wrapped.isAvailableOffline }
    public var contextWindowTokens: Int { wrapped.contextWindowTokens }

    public func send(_ request: ModelRequest) -> AsyncThrowingStream<ModelStreamEvent, any Error> {
        let upstream = wrapped.send(request)
        let requestID = request.requestID
        let sink = sink
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for try await event in upstream {
                        if case let .textDelta(delta) = event {
                            sink.yield(.textDelta(requestID: requestID, text: delta))
                        }
                        continuation.yield(event)
                    }
                    sink.yield(.finished(requestID: requestID, error: nil))
                    continuation.finish()
                } catch {
                    // 先通知 UI 再向 loop 抛：反过来的话 loop 可能先结束并触发一次刷新，
                    // 而此时 UI 仍在显示"正在输出"的临时文本。
                    sink.yield(.finished(requestID: requestID, error: error))
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
