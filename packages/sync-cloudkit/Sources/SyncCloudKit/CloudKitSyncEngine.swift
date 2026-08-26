import Domain
import Foundation
import Persistence
import SitationFoundation

/// CloudKit 同步适配层（`execution-sync-and-replay.md` §7）。
///
/// 本层的定位是**复制通道，不是真相源**：所有读写先落本地事务再入 outbox，
/// 未登录 iCloud 时 App 仍完整可用，只显示"仅本机"状态。
/// Phase 3 才落地 CKSyncEngine，这里先冻结 record 类型与同步边界。
public protocol SyncEngine: Sendable {
    func currentStatus() async -> SyncStatus
    /// 推送 outbox。按 P0 -> P3 优先级发送，`never` 类别不进入本方法。
    func push() async throws
    /// 拉取远端变更并幂等 apply。重复 pull 不产生重复事件或对象。
    func pull() async throws
}

public enum SyncStatus: Hashable, Sendable {
    /// 未登录 iCloud。App 功能不受影响。
    case localOnly
    case idle(lastSyncedAt: Date?)
    case syncing(pendingCount: Int)
    case failed(reason: String)
}

/// §7.3 的 record 类型。首版每用户一个 private custom zone，而非每会话一个。
public enum CloudRecordType: String, Hashable, Sendable, CaseIterable {
    case session = "Session"
    case run = "Run"
    case eventPage = "EventPage"
    case objectManifest = "ObjectManifest"
    case objectAsset = "ObjectAsset"
    case checkpoint = "Checkpoint"
    case deviceCursor = "DeviceCursor"
    case tombstone = "Tombstone"
}

/// 永不进入同步通道的数据类别。列为显式枚举而非注释，便于在代码评审中引用。
public enum NeverSyncedCategory: String, Hashable, Sendable, CaseIterable {
    case vmDisk = "vm-disk"
    case rootfsCache = "rootfs-cache"
    case packageDownloadCache = "package-download-cache"
    case secret
    case securityScopedBookmark = "security-scoped-bookmark"
    case hostAbsolutePath = "host-absolute-path"
}
