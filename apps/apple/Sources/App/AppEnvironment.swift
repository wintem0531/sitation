import Domain
import Observation
import RuntimeContracts
import RuntimeFake
import SitationFoundation

/// UI 层唯一持有的依赖入口。视图不自行构造 runtime、store 或 artifact 存储：
/// 一旦视图知道自己用的是哪个实现，"平台差异关在 adapter 里"这条边界就漏了。
///
/// 这里刻意只暴露 `RuntimeInfo` 与 `RuntimeCapabilities`，不暴露 `RuntimePort` 本体。
/// 视图要判断"能不能开 PTY"应问 capability，而不是拿到端口去试。
@Observable
@MainActor
final class AppEnvironment {
    /// 启动阶段。`failed` 保留原因文本是有意的：boot 失败在 UI 上必须说明缺什么，
    /// 而不是退化成一个空白页面（CLAUDE.md：依赖缺失产生显式事件，UI 必须提示缺什么）。
    enum BootState: Sendable {
        case notBooted
        case booting
        case ready(RuntimeInfo)
        case failed(reason: String)
    }

    private(set) var bootState: BootState = .notBooted
    private(set) var health: RuntimeHealth?

    /// 当前会话。真实会话列表要等 SQLite EventStore 落地后才能从 projection 取，
    /// 此前先用一个内存中的占位会话把 workspace 路径链路打通。
    let sessionID: SessionID

    private let runtime: any RuntimePort

    init(runtime: any RuntimePort, sessionID: SessionID) {
        self.runtime = runtime
        self.sessionID = sessionID
    }

    /// 开发期装配。真实 runtime（RuntimeMacVZ / RuntimeIOSISH）尚未实现，
    /// 用纯内存 fake 才能验证 boot -> capability 协商这条链路本身是否成立。
    /// 接入真实 runtime 后此工厂应改为按 capability 探测选择实现，
    /// 而不是按 `#if os(...)` 分支 —— 后者会把设备判断重新写回上层。
    static func development() -> AppEnvironment {
        AppEnvironment(runtime: InMemoryRuntime(), sessionID: SessionID.generate())
    }

    /// 启动 runtime 并完成 capability 协商。
    ///
    /// 网络策略默认 `.denied`：出网是显式授权的结果，不是默认状态。fake runtime 的
    /// capability 里 `network == false`，若这里默认放开，boot 会直接失败 —— 这个失败
    /// 是对的，说明 capability 检查真的在生效。
    func boot() async {
        guard case .notBooted = bootState else { return }
        bootState = .booting
        do {
            let info = try await runtime.boot(
                configuration: RuntimeConfiguration(sessionID: sessionID)
            )
            bootState = .ready(info)
            health = try await runtime.inspect()
        } catch {
            bootState = .failed(reason: String(describing: error))
        }
    }

    func refreshHealth() async {
        guard case .ready = bootState else { return }
        health = try? await runtime.inspect()
    }

    /// 会话可写工作区的 guest 路径。宿主真实路径不得出现在 UI 与轨迹里，
    /// 展示的一律是 `/sitation/...` 形式。
    var workspaceRoot: GuestPath? {
        try? GuestPath(space: .sessionWorkspace(sessionID))
    }

    var capabilities: RuntimeCapabilities? {
        guard case let .ready(info) = bootState else { return nil }
        return info.capabilities
    }
}
