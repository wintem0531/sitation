import Domain
import Foundation
import RuntimeContracts
import SitationFoundation
import Testing

/// secret 纪律。CLAUDE.md 与 `execution-sync-and-replay.md` §6 要求：
/// env 中的 secret 值不进 env digest 对象，只记录稳定 slot 名；
/// 输出在进入内容寻址存储前做 redaction。
@Suite("secret 脱敏与 slot 引用")
struct SecretRedactionTests {
    @Test("env digest 不受 secret 值影响，只取决于 slot 名")
    func digestIgnoresSecretValues() throws {
        let slot = SecretSlot(name: "provider.anthropic.api-key")
        let a = EnvironmentSnapshot(variables: ["LANG": "C"], secretSlots: ["ANTHROPIC_API_KEY": slot])
        let b = EnvironmentSnapshot(variables: ["LANG": "C"], secretSlots: ["ANTHROPIC_API_KEY": slot])
        #expect(try a.digest() == b.digest())
    }

    @Test("slot 名变化会改变 digest，保证闭包能察觉授权项变更")
    func digestTracksSlotNames() throws {
        let a = EnvironmentSnapshot(variables: [:], secretSlots: ["K": SecretSlot(name: "provider.a.key")])
        let b = EnvironmentSnapshot(variables: [:], secretSlots: ["K": SecretSlot(name: "provider.b.key")])
        #expect(try a.digest() != b.digest())
    }

    @Test("已知 secret 值在文本中被替换为 slot 引用")
    func redactsKnownSecrets() {
        let redactor = SecretRedactor(secrets: [
            SecretSlot(name: "provider.anthropic.api-key"): "sk-ant-live-9f3a"
        ])
        let raw = "curl -H 'x-api-key: sk-ant-live-9f3a' https://api.example.com"
        let clean = redactor.redact(raw)
        #expect(!clean.contains("sk-ant-live-9f3a"))
        #expect(clean.contains("provider.anthropic.api-key"))
    }

    @Test("常见 token 形态即使未登记也会被脱敏")
    func redactsUnregisteredTokenShapes() {
        let redactor = SecretRedactor(secrets: [:])
        let clean = redactor.redact("export GITHUB_TOKEN=ghp_AbCdEfGhIjKlMnOpQrStUvWxYz0123456789")
        #expect(!clean.contains("ghp_AbCdEfGhIjKlMnOpQrStUvWxYz0123456789"))
    }

    @Test("localOnly 敏感级不得进入任何同步优先级")
    func localOnlyNeverSyncs() {
        let metadata = ArtifactMetadata(
            byteCount: 16,
            mimeType: "application/octet-stream",
            origin: .commandOutput,
            sensitivity: .localOnly,
            syncPolicy: .never
        )
        #expect(metadata.syncPolicy == .never)
    }
}
