import Foundation
import RuntimeContracts
import SitationFoundation

/// App 沙箱内的真实工作区文件系统。
///
/// 宿主路径只存在于这个 adapter 内；Agent、事件与 UI 使用的仍是 GuestPath。
public actor LocalWorkspaceFilesystem: FilesystemPort {
    public struct FileEntry: Hashable, Sendable, Identifiable {
        public let relativePath: String
        public let byteCount: Int
        public let modifiedAt: Date?
        public var id: String { relativePath }
    }

    public struct TextPreview: Sendable {
        public let text: String?
        public let isTruncated: Bool
        public let byteCount: Int
    }

    /// Local inspection does not create artifacts or model events. Read at most 256 KiB.
    public func preview(_ path: GuestPath, byteLimit: Int = 262_144) throws -> TextPreview {
        let url = try hostURL(for: path)
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true else { throw LocalWorkspaceError.missing(path) }
        let limit = max(1, min(byteLimit, 262_144))
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var data = try handle.read(upToCount: limit + 1) ?? Data()
        let truncated = data.count > limit
        if truncated { data = data.prefix(limit) }
        var text: String?
        if !data.contains(0) {
            text = String(data: data, encoding: .utf8)
            // A bounded read may end inside a UTF-8 scalar, but an invalid full file stays binary.
            if truncated, text == nil {
                for count in 1...min(3, data.count) {
                    if let candidate = String(data: data.dropLast(count), encoding: .utf8) {
                        text = candidate
                        break
                    }
                }
            }
        }
        return TextPreview(text: text, isTruncated: truncated, byteCount: values.fileSize ?? data.count)
    }

    private let rootURL: URL
    private let artifacts: any ArtifactStore

    public init(rootURL: URL, artifacts: any ArtifactStore) throws {
        self.rootURL = rootURL
        self.artifacts = artifacts
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
    }

    public func ensureWorkspace(for sessionID: SessionID) throws {
        try FileManager.default.createDirectory(
            at: rootURL.appendingPathComponent("sessions/\(sessionID.rawValue)/workspace", isDirectory: true),
            withIntermediateDirectories: true
        )
    }

    public func files(for sessionID: SessionID) throws -> [FileEntry] {
        let base = rootURL.appendingPathComponent("sessions/\(sessionID.rawValue)/workspace", isDirectory: true)
        guard FileManager.default.fileExists(atPath: base.path) else { return [] }
        guard let enumerator = FileManager.default.enumerator(
            at: base,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var result: [FileEntry] = []
        for case let url as URL in enumerator {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey])
            guard values.isRegularFile == true else { continue }
            let normalizedBase = base.standardizedFileURL.path
            let normalizedPath = url.standardizedFileURL.path
            guard normalizedPath.hasPrefix(normalizedBase + "/") else { continue }
            let relative = String(normalizedPath.dropFirst(normalizedBase.count + 1))
            result.append(FileEntry(
                relativePath: relative,
                byteCount: values.fileSize ?? 0,
                modifiedAt: values.contentModificationDate
            ))
        }
        return result.sorted { $0.relativePath < $1.relativePath }
    }

    public func resolve(_ path: GuestPath, for access: MountAccess) async throws -> ResolvedResource {
        let url = try hostURL(for: path)
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
        return ResolvedResource(
            guestPath: path,
            availability: exists ? .available : .missing,
            access: access,
            isDirectory: exists && isDirectory.boolValue
        )
    }

    public func mount(_ request: MountRequest) async throws -> MountSnapshot {
        throw RuntimeError.capabilityUnavailable(name: "external-mount")
    }

    public func unmount(mountID: MountID) async throws {}

    public func changeSet(for space: GuestPath.Space, since baseline: ContentDigest?) async throws -> FileChangeSet {
        guard case let .sessionWorkspace(sessionID) = space else {
            throw RuntimeError.capabilityUnavailable(name: "change-set-for-non-workspace")
        }
        let listed = try files(for: sessionID)
        var entries: [FileChangeSet.Entry] = []
        var treeLines: [String] = []
        for item in listed {
            let path = try GuestPath(space: space, relativePath: item.relativePath)
            let digest = try await store(contentsOf: path)
            treeLines.append("\(item.relativePath)\t\(digest.hexValue)")
            entries.append(.init(
                path: path,
                kind: baseline == nil ? .added : .modified,
                digest: digest,
                baseDigest: baseline
            ))
        }
        let treeDigest = ContentDigest(hashing: Data(treeLines.sorted().joined(separator: "\n").utf8))
        return FileChangeSet(treeDigest: treeDigest, entries: entries)
    }

    public func store(contentsOf path: GuestPath) async throws -> ContentDigest {
        let url = try hostURL(for: path)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw LocalWorkspaceError.missing(path)
        }
        let data = try Data(contentsOf: url)
        return try await artifacts.put(
            data,
            metadata: ArtifactMetadata(
                byteCount: data.count,
                mimeType: "application/octet-stream",
                logicalName: path.relativePath,
                origin: .workspaceFile,
                sensitivity: .normal,
                syncPolicy: .p2
            )
        )
    }

    public func writeAtomically(_ data: Data, to path: GuestPath) async throws -> ContentDigest {
        let url = try hostURL(for: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        return try await artifacts.put(
            data,
            metadata: ArtifactMetadata(
                byteCount: data.count,
                mimeType: "text/plain; charset=utf-8",
                logicalName: path.relativePath,
                origin: .workspaceFile,
                sensitivity: .normal,
                syncPolicy: .p2
            )
        )
    }

    private func hostURL(for path: GuestPath) throws -> URL {
        let base: URL
        switch path.space {
        case let .sessionWorkspace(sessionID):
            base = rootURL.appendingPathComponent("sessions/\(sessionID.rawValue)/workspace", isDirectory: true)
        case .globalSkills:
            base = rootURL.appendingPathComponent("global/skills", isDirectory: true)
        case .globalMemory:
            base = rootURL.appendingPathComponent("global/memory", isDirectory: true)
        case .mount:
            throw RuntimeError.capabilityUnavailable(name: "external-mount")
        }
        let candidate = path.relativePath.isEmpty ? base : base.appendingPathComponent(path.relativePath)
        // Resolve symlinks in both existing files and parent directories before applying the boundary.
        let standardizedBase = base.resolvingSymlinksInPath().standardizedFileURL.path
        let standardizedCandidate = candidate.resolvingSymlinksInPath().standardizedFileURL.path
        let normalizedRoot = rootURL.resolvingSymlinksInPath().standardizedFileURL.path
        guard standardizedBase.hasPrefix(normalizedRoot + "/") else {
            throw LocalWorkspaceError.pathEscapesWorkspace(path)
        }
        guard standardizedCandidate == standardizedBase || standardizedCandidate.hasPrefix(standardizedBase + "/") else {
            throw LocalWorkspaceError.pathEscapesWorkspace(path)
        }
        return candidate
    }
}

public enum LocalWorkspaceError: Error, LocalizedError, Sendable {
    case missing(GuestPath)
    case pathEscapesWorkspace(GuestPath)

    public var errorDescription: String? {
        switch self {
        case let .missing(path): "文件不存在：\(path.absolutePath)"
        case let .pathEscapesWorkspace(path): "路径越过工作区边界：\(path.absolutePath)"
        }
    }
}
