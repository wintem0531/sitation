import Domain
import Foundation
import SitationFoundation

/// Anthropic Messages API 的 `ModelProvider` 实现。
///
/// API key 以闭包形式取得而非构造时传值：key 存在 Keychain，构造 provider 的时刻
/// 可能早于用户填写 key，也可能晚于用户清除 key。持有一份拷贝会让"已清除"在
/// 内存里继续有效，闭包则每次请求都重新问一次当前状态。
///
/// key 只出现在 `URLRequest` 的 header 上，不进日志、不进 `ModelRequest`、
/// 不进任何抛出的错误文本。
public struct AnthropicProvider: ModelProvider {
    public let identifier: String
    public let contextWindowTokens: Int

    /// 出网即不可离线。这是实现的固有性质，不因配置而变。
    public var isAvailableOffline: Bool { false }

    private let baseURL: URL
    private let wireFormat: AnthropicWireFormat
    private let session: URLSession
    private let apiKeyProvider: @Sendable () throws -> String?

    public init(
        settings: ProviderSettings,
        session: URLSession = .shared,
        apiKey: @escaping @Sendable () throws -> String?
    ) throws {
        guard let baseURL = settings.resolvedBaseURL else {
            throw AnthropicProviderError.invalidBaseURL(settings.baseURLText)
        }
        self.baseURL = baseURL
        self.identifier = "anthropic:\(settings.modelID)"
        self.contextWindowTokens = settings.contextWindowTokens
        self.wireFormat = AnthropicWireFormat(
            modelID: settings.modelID,
            maxOutputTokens: settings.maxOutputTokens
        )
        self.session = session
        self.apiKeyProvider = apiKey
    }

    public func send(_ request: ModelRequest) -> AsyncThrowingStream<ModelStreamEvent, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await stream(request, into: continuation)
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            // 取消要传导到 URLSession，否则用户点停止后请求仍在跑、仍在计费。
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func stream(
        _ request: ModelRequest,
        into continuation: AsyncThrowingStream<ModelStreamEvent, any Error>.Continuation
    ) async throws {
        let urlRequest = try makeURLRequest(for: request)
        let (bytes, response) = try await session.bytes(for: urlRequest)

        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw AnthropicProviderError.httpFailure(
                status: http.statusCode,
                message: await Self.errorMessage(from: bytes)
            )
        }

        var decoder = AnthropicStreamDecoder()
        for try await line in bytes.lines {
            for event in try decoder.consume(line: line) {
                continuation.yield(event)
            }
        }
        try decoder.finish()
    }

    private func makeURLRequest(for request: ModelRequest) throws -> URLRequest {
        guard let key = try apiKeyProvider(), !key.isEmpty else {
            throw AnthropicProviderError.missingAPIKey
        }
        var urlRequest = URLRequest(url: baseURL.appendingPathComponent("v1/messages"))
        urlRequest.httpMethod = "POST"
        urlRequest.setValue(key, forHTTPHeaderField: "x-api-key")
        urlRequest.setValue(AnthropicWireFormat.apiVersion, forHTTPHeaderField: "anthropic-version")
        urlRequest.setValue("application/json", forHTTPHeaderField: "content-type")
        urlRequest.httpBody = try wireFormat.requestBody(for: request, stream: true)
        return urlRequest
    }

    /// 从非 2xx 响应体取 `error.message`。
    ///
    /// 只取这一个字段而不是回传整个响应体：响应体可能很大，且我们只需要能让用户
    /// 判断"是 key 不对还是模型名写错"的那句话。取不到就返回空串，由错误类型
    /// 补上 HTTP 状态码——比塞一段无结构的原文更可读。
    private static func errorMessage(from bytes: URLSession.AsyncBytes) async -> String {
        var data = Data()
        // 上限防止一个异常大的错误体把内存吃掉。
        let limit = 8 * 1024
        do {
            for try await byte in bytes {
                data.append(byte)
                if data.count >= limit { break }
            }
        } catch {
            return ""
        }
        guard
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let error = object["error"] as? [String: Any],
            let message = error["message"] as? String
        else { return "" }
        return message
    }
}
