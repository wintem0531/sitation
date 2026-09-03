import Domain
import Foundation
import SitationFoundation

/// OpenAI Chat Completions 兼容 Provider，可连接 OpenAI、SGLang、vLLM 等服务。
public struct OpenAICompatibleProvider: ModelProvider {
    public let identifier: String
    public let contextWindowTokens: Int
    public var isAvailableOffline: Bool { false }

    private let baseURL: URL
    private let wireFormat: OpenAIWireFormat
    private let session: URLSession
    private let apiKeyProvider: @Sendable () throws -> String?

    public init(
        settings: ProviderSettings,
        session: URLSession = .shared,
        apiKey: @escaping @Sendable () throws -> String?
    ) throws {
        guard let baseURL = settings.resolvedBaseURL else {
            throw OpenAIProviderError.invalidBaseURL(settings.baseURLText)
        }
        self.baseURL = baseURL
        self.identifier = "openai-compatible:\(settings.modelID)"
        self.contextWindowTokens = settings.contextWindowTokens
        self.wireFormat = OpenAIWireFormat(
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
            throw OpenAIProviderError.httpFailure(
                status: http.statusCode,
                message: await Self.errorMessage(from: bytes)
            )
        }

        var decoder = OpenAIStreamDecoder()
        for try await line in bytes.lines {
            for event in try decoder.consume(line: line) {
                continuation.yield(event)
            }
        }
        for event in try decoder.finish() {
            continuation.yield(event)
        }
    }

    private func makeURLRequest(for request: ModelRequest) throws -> URLRequest {
        var urlRequest = URLRequest(url: baseURL.appendingPathComponent("chat/completions"))
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("application/json", forHTTPHeaderField: "content-type")
        if let key = try apiKeyProvider()?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty {
            urlRequest.setValue("Bearer \(key)", forHTTPHeaderField: "authorization")
        }
        urlRequest.httpBody = try wireFormat.requestBody(for: request, stream: true)
        return urlRequest
    }

    private static func errorMessage(from bytes: URLSession.AsyncBytes) async -> String {
        var data = Data()
        do {
            for try await byte in bytes {
                data.append(byte)
                if data.count >= 8 * 1024 { break }
            }
        } catch { return "" }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return "" }
        if let error = object["error"] as? [String: Any], let message = error["message"] as? String {
            return message
        }
        return object["message"] as? String ?? ""
    }
}

public enum OpenAIProviderError: Error, Hashable, Sendable, LocalizedError {
    case invalidBaseURL(String)
    case toolResultMissingStepID
    case httpFailure(status: Int, message: String)
    case streamError(type: String, message: String)
    case malformedEvent(String)

    public var errorDescription: String? {
        switch self {
        case let .invalidBaseURL(text): "端点地址无法解析：\(text)"
        case .toolResultMissingStepID: "工具结果缺少 stepID，无法与调用配对"
        case let .httpFailure(status, message):
            message.isEmpty ? "请求失败（HTTP \(status)）" : "请求失败（HTTP \(status)）：\(message)"
        case let .streamError(type, message): "流式响应报错（\(type)）：\(message)"
        case let .malformedEvent(detail): "响应事件无法解析：\(detail)"
        }
    }
}
