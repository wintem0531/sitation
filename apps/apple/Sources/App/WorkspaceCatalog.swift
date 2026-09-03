import Foundation
import SitationFoundation

enum WorkspaceKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case chat
    case project

    var id: String { rawValue }
    var title: String { self == .project ? "项目" : "聊天" }
    var systemImage: String { self == .project ? "folder" : "bubble.left" }
}

struct WorkspaceEntry: Codable, Hashable, Identifiable, Sendable {
    let sessionID: SessionID
    let runID: RunID
    let kind: WorkspaceKind
    var title: String
    let createdAt: Date
    var updatedAt: Date

    var id: String { sessionID.rawValue }
}

struct WorkspaceCatalogStore {
    private let fileURL: URL

    init(fileURL: URL) {
        self.fileURL = fileURL
    }

    func load() throws -> [WorkspaceEntry] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .deferredToDate
        return try decoder.decode([WorkspaceEntry].self, from: Data(contentsOf: fileURL))
    }

    func save(_ entries: [WorkspaceEntry]) throws {
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .deferredToDate
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(entries).write(to: fileURL, options: .atomic)
    }
}
