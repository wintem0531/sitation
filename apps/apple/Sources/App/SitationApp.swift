import DesignSystem
import SwiftUI

/// App 入口。macOS 与 iOS 共用同一个 `App` 类型，平台差异只体现在场景容器上：
/// macOS 走 `WindowGroup` + 菜单，iOS 走单场景（system-architecture.md §3.2）。
///
/// 信息架构本身仍缺设计文档（roadmap-and-open-questions.md Q8），因此这里只固定
/// 装配顺序与根视图边界，不预设最终导航结构。
@main
struct SitationApp: App {
    /// 依赖装配在启动时完成一次。UI 层只持有 `AppEnvironment`，
    /// 不自行构造 runtime 或 store —— 否则视图会与具体实现耦合。
    @State private var environment = AppEnvironment.development()

    var body: some Scene {
        WindowGroup {
            Group {
                #if os(iOS)
                TabView {
                    ReplayLabView().tabItem { Label("重放实验", systemImage: "arrow.clockwise") }
                    RootView().tabItem { Label("工作区", systemImage: "square.stack") }
                }
                #else
                RootView()
                #endif
            }
                .environment(environment)
                .tint(SemanticColor.brand)
                #if os(macOS)
                .frame(minWidth: 760, minHeight: 600)
                #endif
        }
        #if os(macOS)
        // macOS 优先多窗口与键盘；标题栏留给会话名，不占用内容区。
        .defaultSize(width: 1280, height: 800)
        .windowToolbarStyle(.unified)
        .commands {
            SitationCommands()
        }
        #endif
    }
}

#if os(macOS)
/// macOS 菜单命令。命令语义与 UI 按钮共用同一动作入口，
/// 避免菜单绕过权限判定或走另一条写入路径。
struct SitationCommands: Commands {
    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button("模型设置…") {
                NotificationCenter.default.post(name: .sitationSettings, object: nil)
            }.keyboardShortcut(",", modifiers: .command)
        }
        CommandGroup(replacing: .newItem) {
            Button("新建项目") {
                NotificationCenter.default.post(name: .sitationNewProject, object: nil)
            }
                .keyboardShortcut("n", modifiers: .command)
            Button("新建聊天") {
                NotificationCenter.default.post(name: .sitationNewChat, object: nil)
            }.keyboardShortcut("n", modifiers: [.command, .shift])
        }
    }
}
#endif
