import AgentCore
import Foundation
import Testing

@Suite("OpenAI-compatible live smoke")
struct LiveOpenAIProviderTests {
    @Test("用户显式启用时连接 SGLang/Qwen 流式端点")
    func liveQwenStream() async throws {
        guard ProcessInfo.processInfo.environment["SITATION_LIVE_LLM"] == "1" else { return }
        let endpoint = ProcessInfo.processInfo.environment["SITATION_LIVE_LLM_BASE_URL"]
            ?? "http://100.122.197.1:58087/v1"
        let model = ProcessInfo.processInfo.environment["SITATION_LIVE_LLM_MODEL"]
            ?? "qwen3.8-27b-0517-mtp"
        let provider = try OpenAICompatibleProvider(
            settings: ProviderSettings(
                kind: .openAICompatible,
                modelID: model,
                baseURLText: endpoint,
                maxOutputTokens: 128,
                contextWindowTokens: 200_000
            ),
            apiKey: { nil }
        )
        let request = ModelRequest(
            requestID: "live-smoke",
            messages: [ModelMessage(role: .user, text: "只回复：SITATION_OK")],
            tools: [],
            systemPrompt: "严格按用户要求输出，不要添加解释。"
        )
        var text = ""
        var completed = false
        for try await event in provider.send(request) {
            switch event {
            case let .textDelta(delta): text += delta
            case .completed: completed = true
            case .toolCallProposed: break
            }
        }
        #expect(completed)
        #expect(text.contains("SITATION_OK"))
    }
}
