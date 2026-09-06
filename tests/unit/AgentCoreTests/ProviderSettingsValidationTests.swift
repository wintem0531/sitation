import AgentCore
import Testing

@Suite("模型配置验证")
struct ProviderSettingsValidationTests {
    @Test(arguments: ["localhost:8000", "ftp://host", "https://key:secret@host", "https://host?key=secret", "https://host#fragment"])
    func invalidEndpoints(_ endpoint: String) {
        #expect(ProviderSettings(kind: .openAICompatible, baseURLText: endpoint).validationMessage != nil)
    }
    @Test func validLocalEndpointAndBudgets() {
        #expect(ProviderSettings(kind: .openAICompatible, baseURLText: "http://127.0.0.1:8000/v1").validationMessage == nil)
        #expect(ProviderSettings(kind: .openAICompatible, modelID: " ").validationMessage != nil)
        #expect(ProviderSettings(maxOutputTokens: 0).validationMessage != nil)
        #expect(ProviderSettings(maxOutputTokens: 500, contextWindowTokens: 500).validationMessage != nil)
        #expect(ProviderSettings(baseURLText: "").validationMessage == nil)
    }
}
