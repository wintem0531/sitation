import AgentCore
import DesignSystem
import SwiftUI

struct ProviderSettingsView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss
    @State private var kind: ProviderSettings.Kind = .openAICompatible
    @State private var modelID = ""
    @State private var baseURL = ""
    @State private var maxOutputTokens = "4096"
    @State private var contextWindowTokens = "200000"
    @State private var apiKey = ""
    @State private var testResult: String?
    @State private var testFailed = false
    @State private var probeTask: Task<Void, Never>?
    @State private var testing = false
    private var settings: ProviderSettings {
        ProviderSettings(kind: kind, modelID: modelID.trimmingCharacters(in: .whitespacesAndNewlines),
                         baseURLText: baseURL.trimmingCharacters(in: .whitespacesAndNewlines),
                         maxOutputTokens: Int(maxOutputTokens) ?? 0, contextWindowTokens: Int(contextWindowTokens) ?? 0)
    }
    private var validationMessage: String? { settings.validationMessage }
    private var providerSelection: Binding<ProviderSettings.Kind> {
        Binding(get: { kind }, set: { value in
            kind = value; modelID = value.defaultModelID; baseURL = value.defaultBaseURLText; apiKey = ""; testResult = nil
        })
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 6) {
                Text("模型与连接").font(.title2.bold())
                Text("连接你自己的模型，让聊天与项目使用同一套配置。")
                    .font(.callout).foregroundStyle(.secondary)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    field("服务协议") {
                        Picker("服务协议", selection: providerSelection) {
                            ForEach(ProviderSettings.Kind.allCases) { Text($0.displayName).tag($0) }
                        }.labelsHidden()
                    }
                    if kind != .offlineFake {
                        field("模型 ID") { TextField("例如 qwen3.8-27b-0517-mtp", text: $modelID).textFieldStyle(.roundedBorder) }
                        field("Base URL") { TextField(kind.defaultBaseURLText, text: $baseURL).textFieldStyle(.roundedBorder) }
                        field("API key") {
                            SecureField(environment.hasSecret(for: kind) ? "已保存在 Keychain，留空保持" : "填写密钥，内网兼容服务可留空", text: $apiKey)
                                .textFieldStyle(.roundedBorder)
                            Text("密钥仅保存在本机 Keychain。").font(.caption).foregroundStyle(.secondary)
                            if environment.hasSecret(for: kind) {
                                Button("移除已保存的 API key", role: .destructive) {
                                    environment.removeProviderSecret(kind: kind)
                                }.font(.caption)
                            }
                        }
                        HStack(spacing: 20) {
                            field("最大输出 tokens") { TextField("4096", text: $maxOutputTokens).textFieldStyle(.roundedBorder) }
                            field("上下文 tokens") { TextField("200000", text: $contextWindowTokens).textFieldStyle(.roundedBorder) }
                        }
                        if let validationMessage {
                            Label(validationMessage, systemImage: "exclamationmark.circle").font(.callout).foregroundStyle(.orange)
                        }
                    } else {
                        Label("离线示例用于检查界面与对话流程，不会调用在线模型。", systemImage: "network.slash")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    Divider()
                    HStack {
                        Button(action: testConnection) {
                            Label(testing ? "正在测试…" : "测试连接", systemImage: "network")
                        }.disabled(testing || validationMessage != nil)
                        if testing {
                            ProgressView().controlSize(.small)
                            Button("停止测试") { probeTask?.cancel() }
                        }
                        Spacer()
                    }
                    Text("测试将发送一条简短消息，使用当前表单配置；保存后应用于后续对话。")
                        .font(.caption).foregroundStyle(.secondary)
                    if let testResult {
                        Label(testResult, systemImage: testFailed ? "exclamationmark.circle" : "checkmark.circle")
                            .foregroundStyle(testFailed ? .red : .green).font(.callout).textSelection(.enabled)
                    }
                }.padding(1)
            }
            HStack {
                Button("Qwen 配置") { apply(AppEnvironment.suggestedQwenSettings) }.disabled(testing)
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") {
                    if environment.updateProvider(settings: settings, apiKey: apiKey) { dismiss() }
                }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    .disabled(validationMessage != nil || testing)
            }
        }.padding(24).frame(minWidth: 320, idealWidth: 570, minHeight: 570, idealHeight: 650)
            .onAppear { apply(environment.providerSettings) }
            .onDisappear { probeTask?.cancel() }
            .onChange(of: settings) { _, _ in testResult = nil }
            .onChange(of: apiKey) { _, _ in testResult = nil }
    }
    private func field<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(.callout.weight(.medium))
            content()
        }.frame(maxWidth: .infinity, alignment: .leading).disabled(testing)
    }
    private func apply(_ settings: ProviderSettings) {
        kind = settings.kind; modelID = settings.modelID; baseURL = settings.baseURLText
        maxOutputTokens = String(settings.maxOutputTokens); contextWindowTokens = String(settings.contextWindowTokens)
        apiKey = ""; testResult = nil
    }
    private func testConnection() {
        testing = true; testResult = nil
        let snapshot = settings
        let key = apiKey
        probeTask = Task { @MainActor in
            defer { testing = false }
            do {
                let reply = try await environment.testProvider(settings: snapshot, apiKey: key)
                try Task.checkCancellation()
                testFailed = false; testResult = "连接成功 · \(reply)"
            } catch is CancellationError { }
            catch {
                guard !Task.isCancelled else { return }
                testFailed = true; testResult = error.localizedDescription
            }
        }
    }
}
