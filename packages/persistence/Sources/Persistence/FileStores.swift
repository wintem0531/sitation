import Domain
import Foundation
import RuntimeContracts
import SitationFoundation

/// 单机可恢复的 append-only 事件仓储。
///
/// 当前以一个原子替换的 JSON 快照持久化，保持与最终 SQLite 实现相同的 EventStore
/// 契约；数据库迁移只替换 adapter，不影响 AgentCore 与 UI。每次 append 都先写盘，
/// 成功后才通知观察者，因此界面不会展示尚未 durable 的事件。
public actor FileEventStore: EventStoreObserving {
    private let fileURL: URL
    private var byID: [EventID: ExecutionEvent]
    private var observers: [UUID: AsyncStream<[ExecutionEvent]>.Continuation] = [:]

    public init(fileURL: URL) throws {
        self.fileURL = fileURL
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        if FileManager.default.fileExists(atPath: fileURL.path) {
            let data = try Data(contentsOf: fileURL)
            let decoded = try JSONDecoder.sitation.decode([ExecutionEvent].self, from: data)
            byID = Dictionary(decoded.map { ($0.eventID, $0) }, uniquingKeysWith: { first, _ in first })
        } else {
            byID = [:]
        }
    }

    public func changes() -> AsyncStream<[ExecutionEvent]> {
        AsyncStream { continuation in
            let id = UUID()
            observers[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeObserver(id) }
            }
        }
    }

    public func append(_ events: [ExecutionEvent]) async throws -> AppendResult {
        var candidate = byID
        var appended: [EventID] = []
        var deduplicated: [EventID] = []
        var fresh: [ExecutionEvent] = []
        for event in events {
            if candidate[event.eventID] != nil {
                deduplicated.append(event.eventID)
            } else {
                candidate[event.eventID] = event
                appended.append(event.eventID)
                fresh.append(event)
            }
        }
        if !fresh.isEmpty {
            let ordered = candidate.values.sorted { $0.eventID.rawValue < $1.eventID.rawValue }
            let data = try JSONEncoder.sitation.encode(ordered)
            try data.write(to: fileURL, options: .atomic)
            byID = candidate
            for observer in observers.values { observer.yield(fresh) }
        }
        return AppendResult(appendedEventIDs: appended, deduplicatedEventIDs: deduplicated)
    }

    public func events(forRun runID: RunID, after cursor: EventID?, limit: Int) async throws -> [ExecutionEvent] {
        var result = byID.values
            .filter { $0.runID == runID }
            .sorted { $0.eventID.rawValue < $1.eventID.rawValue }
        if let cursor { result = result.filter { $0.eventID.rawValue > cursor.rawValue } }
        return Array(result.prefix(max(0, limit)))
    }

    public func projection(forSession sessionID: SessionID) async throws -> SessionProjection {
        EventStoreProjection.build(events: Array(byID.values), sessionID: sessionID)
    }

    private func removeObserver(_ id: UUID) {
        observers[id] = nil
    }
}

/// 磁盘版内容寻址对象存储，目录布局遵循 ArtifactStore 契约。
public actor FileArtifactStore: ArtifactStore {
    private let rootURL: URL

    public init(rootURL: URL) throws {
        self.rootURL = rootURL
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
    }

    public func put(_ data: Data, metadata: ArtifactMetadata) async throws -> ContentDigest {
        let digest = ContentDigest(hashing: data)
        let objectURL = url(for: digest)
        let metadataURL = objectURL.appendingPathExtension("metadata.json")
        try FileManager.default.createDirectory(
            at: objectURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        if !FileManager.default.fileExists(atPath: objectURL.path) {
            try data.write(to: objectURL, options: .atomic)
            try JSONEncoder.sitation.encode(metadata).write(to: metadataURL, options: .atomic)
        }
        return digest
    }

    public func get(_ digest: ContentDigest) async throws -> Data {
        let objectURL = url(for: digest)
        guard FileManager.default.fileExists(atPath: objectURL.path) else {
            throw ArtifactStoreError.objectMissing(digest)
        }
        return try Data(contentsOf: objectURL)
    }

    public func contains(_ digest: ContentDigest) async -> Bool {
        FileManager.default.fileExists(atPath: url(for: digest).path)
    }

    public func metadata(for digest: ContentDigest) async throws -> ArtifactMetadata {
        let metadataURL = url(for: digest).appendingPathExtension("metadata.json")
        guard FileManager.default.fileExists(atPath: metadataURL.path) else {
            throw ArtifactStoreError.objectMissing(digest)
        }
        return try JSONDecoder.sitation.decode(ArtifactMetadata.self, from: Data(contentsOf: metadataURL))
    }

    public func missing(from digests: some Sequence<ContentDigest> & Sendable) async -> [ContentDigest] {
        digests.filter { !FileManager.default.fileExists(atPath: url(for: $0).path) }
    }

    private func url(for digest: ContentDigest) -> URL {
        let hex = digest.hexValue
        return rootURL
            .appendingPathComponent("sha256", isDirectory: true)
            .appendingPathComponent(String(hex.prefix(2)), isDirectory: true)
            .appendingPathComponent(String(hex.dropFirst(2).prefix(2)), isDirectory: true)
            .appendingPathComponent(hex, isDirectory: false)
    }
}

private extension JSONEncoder {
    static var sitation: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .deferredToDate
        return encoder
    }
}

private extension JSONDecoder {
    static var sitation: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = CompatibleDateDecoding.strategy
        return decoder
    }
}
