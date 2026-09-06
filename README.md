# Sitation

一个**离线优先、设备自治、以本地 Linux 为统一工具工作面**的 Agent 客户端，面向 macOS 与 iOS/iPadOS。

用户可以在 Mac、iPhone 或 iPad 上创建、运行和继续同一项工作，不要求另一台电脑持续在线，也不以同步整个系统镜像为代价。

## 状态

**契约骨架已落地，真实 runtime 未接入。** 已冻结的部分：四大端口契约（`RuntimePort`、`FilesystemPort`、`HostCapabilityPort`、`ArtifactStore`）、L0–L4 同步模型的领域类型、可对任意 `RuntimePort` 实现运行的契约测试套件，以及 Apple 客户端 UI 技术方向与 macOS 界面基线。

当前装配的是纯内存 `RuntimeFake`；`RuntimeMacVZ` 与 `RuntimeIOSISH` 是占位实现。界面为可评审的 Presentation 层，数据仍是本地预览值，等持久化层与 Agent Core 提供 projection 后替换。

```bash
swift build        # 构建全部 target
swift test         # 契约测试 + 单元测试
```

Apple App target 由 xcodegen 从 `apps/apple/project.yml` 生成，`.xcodeproj` 不入版本控制。

## 设计取向

- **设备自治**：每台设备都有本地会话数据库、本地 Agent 编排器和可执行 shell 与脚本的 Linux 兼容运行环境。离线时可浏览历史、编辑内容、运行不依赖网络的工具链。
- **按需物化，而非镜像同步**：新设备不必先下载数 GB 的 VM 磁盘。先同步轻量会话元数据，再按需获取环境清单、输入和产物。
- **本地优先**：本地数据库是真相源，云端只是复制通道。所有写入先落本地，同步恢复后再收敛。
- **契约优先于实现**：冻结上层契约（运行时、文件系统、原生能力、内容寻址存储），把平台差异关进 runtime adapter，而不是强行共享一个容器实现。
- **可恢复优先于确定性重放**：普通会话保证事件、输出和文件产物可恢复；只有封闭输入且固定时钟与随机源的任务才进入强重放等级。
- **原生行为与定制视觉并重**：Apple 客户端以 SwiftUI 为主体，通过 Sitation Design System 和 Agent 专用组件建立视觉语言；终端、长日志、富文本/代码编辑及特殊窗口行为按需嵌入 AppKit/UIKit。macOS、iPadOS 与 iPhone 共享语义、projection、token 和组件，不强求共享页面像素。

## 平台范围

Apple silicon Mac 与 iOS/iPadOS。Linux guest 架构统一为 `aarch64-linux`。Intel Mac 不在支持范围内。

## 许可证

GPLv3。详见 [COPYING](COPYING)。
