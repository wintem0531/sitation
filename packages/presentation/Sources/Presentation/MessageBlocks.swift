import Foundation

/// A small, deterministic block parser. Inline Markdown is rendered by native AttributedString.
/// HTML is always text; fenced code (including unfinished streaming fences) stays literal.
public struct MessageBlock: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case paragraph
        case heading(Int)
        case bullet(String)
        case quote
        case code(language: String)
        case divider
    }
    public let id: Int
    public let kind: Kind
    public let text: String

    public static func parse(_ source: String) -> [Self] {
        let lines = source.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var result: [Self] = []
        var paragraph: [String] = []
        var code: [String] = []
        var fence: Character?
        var fenceCount = 0
        var language = ""
        func append(_ kind: Kind, _ text: String) {
            result.append(Self(id: result.count, kind: kind, text: text))
        }
        func flush() {
            if !paragraph.isEmpty { append(.paragraph, paragraph.joined(separator: "\n")); paragraph = [] }
        }
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let active = fence {
                if trimmed.prefix(while: { $0 == active }).count >= fenceCount,
                   trimmed.allSatisfy({ $0 == active }) {
                    append(.code(language: language), code.joined(separator: "\n"))
                    fence = nil; code = []
                } else { code.append(line) }
                continue
            }
            if let first = trimmed.first, first == "`" || first == "~" {
                let count = trimmed.prefix(while: { $0 == first }).count
                if count >= 3 {
                    flush(); fence = first; fenceCount = count
                    language = String(trimmed.dropFirst(count)).trimmingCharacters(in: .whitespaces)
                    continue
                }
            }
            if trimmed.isEmpty { flush(); continue }
            let hashes = trimmed.prefix(while: { $0 == "#" }).count
            if (1...6).contains(hashes), trimmed.dropFirst(hashes).first == " " {
                flush(); append(.heading(hashes), String(trimmed.dropFirst(hashes + 1))); continue
            }
            if ["---", "***", "___"].contains(trimmed) { flush(); append(.divider, ""); continue }
            if trimmed.hasPrefix("> ") { flush(); append(.quote, String(trimmed.dropFirst(2))); continue }
            if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("+ ") {
                flush(); append(.bullet("•"), String(trimmed.dropFirst(2))); continue
            }
            let digits = trimmed.prefix(while: { $0.isNumber })
            if !digits.isEmpty, trimmed.dropFirst(digits.count).hasPrefix(". ") {
                flush(); append(.bullet(String(digits) + "."), String(trimmed.dropFirst(digits.count + 2))); continue
            }
            paragraph.append(line)
        }
        flush()
        if fence != nil { append(.code(language: language), code.joined(separator: "\n")) }
        return result
    }
}
