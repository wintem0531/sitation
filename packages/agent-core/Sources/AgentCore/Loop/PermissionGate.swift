import Domain
import Foundation
import RuntimeContracts
import SitationFoundation

/// 权限决策入口。
///
/// 抽成协议而不是让 loop 直接弹 UI：**权限决策必须位于 handler 之前**这条约束要求
/// 判定点唯一且可测。shell façade 与 UI direct tool 走同一个 gate，前者无法绕过。
///
/// `.none` 的工具也经过这里——不是多余的一跳，而是让"哪些调用不需要询问"这件事
/// 由 gate 实现统一回答，而不是散落在每个工具的调用点上各判一次。
public protocol PermissionGate: Sendable {
    func decide(_ call: ToolCall, spec: ToolSpec, context: ToolContext) async -> PermissionDecision
}

public enum PermissionDecision: Hashable, Sendable {
    case granted(PermissionGrantSnapshot)
    case denied(reason: String)
}

/// 测试与开发期用：按 spec 的 `permission` 自动放行。
///
/// 只放行 `.none`，其余一律拒绝。刻意不做"全放行"的默认实现——
/// 那会让忘记接 UI 的装配悄悄获得完整权限。
public struct DefaultPermissionGate: PermissionGate {
    private let grantID: PermissionGrantID
    private let autoGrantedTools: Set<String>

    public init(grantID: PermissionGrantID, autoGrantedTools: Set<String> = []) {
        self.grantID = grantID
        self.autoGrantedTools = autoGrantedTools
    }

    public func decide(_ call: ToolCall, spec: ToolSpec, context: ToolContext) async -> PermissionDecision {
        if spec.permission == .none || autoGrantedTools.contains(spec.name) {
            return .granted(PermissionGrantSnapshot(
                grantID: grantID,
                allowedCapabilities: [spec.name]
            ))
        }
        return .denied(reason: "\(spec.name) 需要用户授权，当前装配未接入授权界面")
    }
}
