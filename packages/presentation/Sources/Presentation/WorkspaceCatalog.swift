import Foundation
import SitationFoundation

public enum WorkspaceKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case chat
    case project

    public var id: String { rawValue }
    public var title: String { self == .project ? "项目" : "聊天" }
    public var systemImage: String { self == .project ? "folder" : "bubble.left" }
}

public struct WorkspaceEntry: Codable, Hashable, Identifiable, Sendable {
    public let sessionID: SessionID
    public let runID: RunID
    public let kind: WorkspaceKind
    public var title: String
    public let createdAt: Date
    public var updatedAt: Date

    public var pinnedAt: Date?
    public var archivedAt: Date?
    public var draft: String?
    public var instructions: String?

    public var isArchived: Bool { archivedAt != nil }
    public var isPinned: Bool { pinnedAt != nil }
    public var id: String { sessionID.rawValue }

    public init(sessionID: SessionID, runID: RunID, kind: WorkspaceKind,
                title: String, createdAt: Date, updatedAt: Date) {
        self.sessionID = sessionID
        self.runID = runID
        self.kind = kind
        self.title = title
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public static func sidebarOrder(_ lhs: Self, _ rhs: Self) -> Bool {
        if lhs.isPinned != rhs.isPinned { return lhs.isPinned }
        if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
        return lhs.id < rhs.id
    }
}

public struct WorkspaceCatalogStore {
    private let fileURL: URL

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    public func load() throws -> [WorkspaceEntry] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = CompatibleDateDecoding.strategy
        return try decoder.decode([WorkspaceEntry].self, from: Data(contentsOf: fileURL))
    }

    public func save(_ entries: [WorkspaceEntry]) throws {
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
