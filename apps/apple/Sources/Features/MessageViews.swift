import AgentCore
import DesignSystem
import Presentation
import SwiftUI

struct ConversationItemView: View {
    let item: ConversationItem
    @ViewBuilder var body: some View {
        switch item {
        case let .userMessage(message):
            HStack {
                Spacer(minLength: 40)
                Text(message.text.value).font(Typography.messageBody).textSelection(.enabled)
                    .padding(.horizontal, 18).padding(.vertical, 13)
                    .background(Color.accentColor.opacity(0.085), in: RoundedRectangle(cornerRadius: 18))
                    .contextMenu { Button("复制消息", systemImage: "doc.on.doc") { PlatformClipboard.copy(message.text.value) } }
            }
        case let .assistantMessage(message): AssistantBubble(text: message.text.value, isStreaming: false)
        case let .step(step): StepCard(step: step)
        case let .notice(notice): NoticeCard(notice: notice)
        }
    }
}

struct AssistantBubble: View {
    let text: String
    let isStreaming: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 9) {
                Image(systemName: "point.3.connected.trianglepath.dotted")
                    .foregroundStyle(Color.accentColor).font(.system(size: 18, weight: .medium))
                Text("Sitation").font(.system(size: 13, weight: .semibold))
                if isStreaming { ProgressView().controlSize(.small) }
                Spacer()
                if !isStreaming { CopyTextButton(text: text, label: "复制回答") }
            }
            MarkdownMessageView(text: text)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct MarkdownMessageView: View {
    let text: String
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(MessageBlock.parse(text)) { block in
                switch block.kind {
                case .paragraph:
                    inline(block.text).font(Typography.messageBody).lineSpacing(5)
                case let .heading(level):
                    inline(block.text).font(.system(size: level == 1 ? 23 : level == 2 ? 20 : 16, weight: .semibold)).padding(.top, 5)
                case let .bullet(marker):
                    HStack(alignment: .top, spacing: 10) {
                        Text(marker).foregroundStyle(.secondary)
                        inline(block.text)
                    }.font(Typography.messageBody)
                case .quote:
                    HStack(spacing: 12) {
                        RoundedRectangle(cornerRadius: 2).fill(Color.accentColor.opacity(0.45)).frame(width: 3)
                        inline(block.text).foregroundStyle(.secondary).padding(.vertical, 5)
                    }.fixedSize(horizontal: false, vertical: true)
                case let .code(language):
                    VStack(alignment: .leading, spacing: 0) {
                        HStack {
                            Text(language.isEmpty ? "代码" : language).font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            CopyTextButton(text: block.text, label: "复制代码")
                        }.padding(10)
                        Divider()
                        ScrollView(.horizontal) {
                            Text(block.text).font(.system(size: 12, design: .monospaced))
                                .textSelection(.enabled).padding(14).fixedSize(horizontal: true, vertical: false)
                        }
                    }.background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10))
                        .overlay { RoundedRectangle(cornerRadius: 10).stroke(SemanticColor.separator, lineWidth: 0.5) }
                case .divider: Divider().padding(.vertical, 4)
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
    }
    private func inline(_ value: String) -> Text {
        let attributed = try? AttributedString(markdown: value, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
        return Text(attributed ?? AttributedString(value))
    }
}

struct CopyTextButton: View {
    let text: String
    let label: String
    @State private var copied = false
    var body: some View {
        Button { PlatformClipboard.copy(text); copied = true } label: {
            Label(copied ? "已复制" : label, systemImage: copied ? "checkmark" : "doc.on.doc")
        }.buttonStyle(.plain).font(.caption).foregroundStyle(.secondary)
            .onChange(of: text) { _, _ in copied = false }
    }
}
