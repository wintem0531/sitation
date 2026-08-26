import DesignSystem
import SwiftUI

/// 根视图。macOS 与 iOS 共用同一棵内容树，只有导航容器不同：
/// macOS/iPad 用 `NavigationSplitView`，iPhone 紧凑宽度用栈式导航。
/// 分流依据是 SwiftUI 自身的尺寸类别，不是 `#if os(...)` —— 后者会让 iPad
/// 被误当成手机处理。
struct RootView: View {
    @Environment(AppEnvironment.self) private var environment

    var body: some View {
        NavigationSplitView {
            SessionSidebar()
        } detail: {
            RuntimeStatusView()
        }
        .task {
            // boot 放在 task 里而不是 init：装配阶段不做 I/O，
            // 否则启动失败会变成构造失败，UI 连报错的机会都没有。
            await environment.boot()
        }
    }
}

/// 会话列表侧栏。真实列表要等 SQLite EventStore 落地后从 `SessionProjection` 读，
/// 当前只显示开发期占位会话，避免先编一套假数据结构日后还要拆。
struct SessionSidebar: View {
    @Environment(AppEnvironment.self) private var environment

    var body: some View {
        List {
            Section("会话") {
                Label(environment.sessionID.rawValue, systemImage: "terminal")
                    .font(Typography.sessionTitle)
            }
        }
        .navigationTitle("Sitation")
        #if os(macOS)
        .listStyle(.sidebar)
        #endif
    }
}
