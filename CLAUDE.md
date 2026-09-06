# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## 仓库当前状态

契约骨架已落地。构建系统为 Swift Package Manager（`Package.swift`，`swift-tools-version: 6.2`），全 target 统一 Swift 6 语言模式 + `ExistentialAny`（见 `Package.swift` 末尾的 `[SwiftSetting].strict`）。

```bash
swift build        # 构建全部 target
swift test         # 契约测试 + 单元测试
```

Apple App target 由 xcodegen 从 `apps/apple/project.yml` 生成。`.xcodeproj` 是派生物且不入版本控制，**改工程配置一律改清单**，手工改 `.xcodeproj` 会在下次生成时丢失：

```bash
cd apps/apple && xcodegen generate
xcodebuild -project apps/apple/Sitation.xcodeproj -scheme "Sitation (macOS)" \
  -destination 'platform=macOS' build CODE_SIGNING_ALLOWED=NO
```

`RuntimeMacVZ` 与 `RuntimeIOSISH` 目前是占位实现，真实 runtime 未接入。App 当前装配的是 `RuntimeFake`。

Agent loop 骨架已落地（`packages/agent-core/`，设计见 `docs/adr/0002-agent-loop-and-extensibility.md`），可离线跑通完整一支。三条纪律在改动 loop 时必须保持：

- **`EventJournal` 是事件写入的唯一出口**，顺序固定为 脱敏 → 存对象拿 digest → append 事件。不要在别处直接 `EventStore.append`——"payload 只放 digest、明文先经 `SecretRedactor`"这两条不变式只要有第二条写入路径就会被绕过。
- **`LoopState` 是 projection**，由 `rebuild(from:)` 从事件流导出。loop 不持有 phase；若在 loop 里再存一份内存状态，两者必然漂移，且 iOS 被系统终止后无法恢复。
- **权限判定严格位于 `tool.invoke` 之前**。被拒时不发 `toolCallStarted`，因此事件流本身即可证明 handler 没被调用过。

事件 ID 用 `TypedID.generate(after:)` 的单调形式，不要退回 `generate()`：普通 ULID 只保证毫秒级有序，而一次工具往返的十余条事件通常同毫秒，随机位会打乱顺序，"`toolCallStarted` 有而收尾无即为悬挂"这条判据随之失效。

`DefaultPermissionGate` 拒绝一切，这是刻意的失败方向选择，授权 UI 接入前不要改成放行。App 层尚未装配 loop——`AppEnvironment` 目前只有 runtime 与 capability。

界面已推进到「聊天 / 项目」双入口 + 项目三栏布局（`RootView.swift`），但**它是 Presentation 层基线，不是接好的功能**：项目、消息、执行步骤全部来自视图内的 `ProjectPreview` / `ChatPreview` 预览常量，详情栏的文件变更、运行环境、同步三块是显式标注状态的 `PlaceholderSection`。这些占位文案刻意不伪装成可用功能，替换数据源时不要保留占位而只改文案。验收记录见 `design-qa.md`（引用的截图在未入库的 `docs/design-qa/`）。

UI 技术方向已由 `docs/adr/0004-apple-ui-stack-and-design-system.md` 决定：**SwiftUI 是 Apple 客户端主体，Sitation Design System 和 Agent 专用组件负责定制视觉，AppKit/UIKit 只作为经过验证的局部能力适配器。** 不因默认 `List`、`Form` 或系统按钮显得朴素而迁移 Electron、Tauri、Flutter 或 Compose。终端、长日志、富文本/代码编辑、特殊窗口和输入行为确有 SwiftUI 能力或性能缺口时，才通过 representable/hosting 边界嵌入原生视图；适配器仍只消费 projection 和 capability，不得直接读取 runtime 实现细节。

最终视觉方向尚未确认。大规模改造 `RootView` 或扩展完整 Design System 前，先以“项目会话 + 工具执行 + 文件修改 + Inspector”为代表页面完成高保真评审；用户确认后再实施。共享的是 Agent 语义、Presentation Model、token 和组件，不是三端像素：macOS 保留三栏与桌面交互，iPad 按空间折叠侧栏/Inspector，iPhone 使用紧凑逐层导航。宽窄分流依据尺寸与能力，不用平台名代替布局判断。

`RuntimeStatusView.swift` 是上一版界面的遗留，当前无任何视图引用。它示范了「只经 capability 与 `RuntimeInfo` 读取运行时状态」的正确形状，接运行环境面板时应回收这段逻辑，而不是另写一份。

SPM 会对 `tests/` 下的非默认测试布局发出 `Source files for target ... should be located under 'Tests/...'` 警告。`Package.swift` 已显式声明 `path:`，该警告是无害噪音，不要为消除它而改动目录结构。

设计文档保留在本地 `docs/`（未纳入版本控制）。若该目录存在，改动任何设计前先通读，其中 `docs/adr/` 下的 ADR 为权威已决内容，优先级高于其他文档中的开放表述。

## 目录布局

```text
packages/          可共享层，与平台无关
  foundation/      标识符、ContentDigest、GuestPath、SecretSlot/Redactor、ULID
  runtime-contracts/  四大端口契约 + CommandRequest/Event/Capabilities
  domain/          Session、ExecutionEvent、EnvironmentClosure、ReplayLevel
  persistence/     EventStore
  agent-core/      Agent loop、工具、Skill、上下文预算、Provider 契约
  sync-cloudkit/   CloudKit 复制通道
  design-system/   设计令牌
runtimes/          平台 adapter，只允许依赖 runtime-contracts
  fake/            纯内存 InMemoryRuntime，契约测试的默认被测对象
  macos-vz/        Virtualization.framework（占位）
  ios-ish/         iSH ARM64 fork（占位）
apps/apple/        Apple 客户端，project.yml 为工程配置的唯一真相源
  Sources/App      入口与依赖装配（AppEnvironment）
  Sources/Features 界面
  Resources/       两端 entitlements
tests/
  contract/        对任意 RuntimePort 实现运行的可复用套件
  unit/            领域层单测
```

新增 runtime 实现时**不要另写一套断言**：`tests/contract/RuntimeContractTests/RuntimePortContract.swift` 是可复用套件，只需新增一个入口把 factory 交给它。需要为 fake 预置输出的能力放在测试侧的 `InMemoryRuntimeScriptable` 协议里，不得写进 `RuntimePort` 本体——契约不能被测试便利性污染。

App 层同样受端口边界约束：视图只持有 `AppEnvironment`，不自行构造 runtime/store，也拿不到 `RuntimePort` 本体——要判断"能不能开 PTY"应问 capability，而不是拿端口去试。macOS 与 iOS 共用同一批源文件，平台差异只允许出现在场景容器与 settings 层；`SitationApp` 里现有的两处 `#if os(macOS)` 是菜单与工具栏样式，属于这一类。视图内的宽窄分流应依据 SwiftUI 尺寸类别，**不要用 `#if os(iOS)`**——那会把 iPad 误当手机处理。

`AppEnvironment.development()` 装配 `RuntimeFake` 是过渡状态。接入真实 runtime 后此工厂应改为按 capability 探测选择实现，而不是换成 `#if os(...)` 分支——后者等于把设备判断重新写回上层。

## 项目是什么

Sitation 是一个**离线优先、设备自治、以本地 Linux 为统一工具工作面**的 Agent 客户端，面向 macOS 与 iOS/iPadOS。核心命题：用户在任一设备上创建、运行、继续同一项工作，不要求另一台电脑在线，也不以同步整个系统镜像为代价。

## 语言与技术选型

首版 Apple 客户端：SwiftUI（页面组合和跨端组件主体）+ Sitation Design System + AppKit/UIKit 局部适配 + Swift concurrency + SQLite（本地权威数据）+ 版本化 JSON/CBOR/Protobuf 契约。macOS/iOS/iPadOS 共享 Agent 语义、Presentation Model、设计令牌和大部分组件，不强求共享页面像素。

**不要在第一阶段先写一个庞大的跨语言 core。** 先用 schema 和行为测试冻结协议，再决定哪些稳定模块值得迁移到 Rust。Linux 桌面不支持 SwiftUI，若进入范围应先以 headless daemon/CLI 交付。

支持范围为 Apple silicon；Linux guest 架构统一为 `aarch64-linux`。

## 架构策略

技术策略是**冻结上层契约，把平台差异关进 runtime adapter**，而不是强行共享一个容器实现。核心契约：

- `RuntimePort` — Linux runtime 的唯一出入口，方法限于 `boot` / `execute` / `cancel` / `inspect` / `reset`。`CommandRequest` 必须显式携带 sessionID/runID/stepID、argv 或 script body、cwd、完整受控 env snapshot、stdin 的内容寻址引用、timeout、网络策略、资源预算、mount snapshot、permission grant snapshot。不依赖隐形的长期 shell 状态。
- `FilesystemPort` — guest path 与 host resource 双向解析、越界检查、外部授权目录挂载、变更集计算、按 hash 写入 ArtifactStore、read-only 在写路径上真正执行。
- `HostCapabilityPort` — 原生能力用版本化 manifest 描述。UI direct tool 与 shell CLI façade 可共用 handler，但**权限决策必须位于 handler 之前**，shell 不能自行绕过。
- `ArtifactStore` — 内容寻址存储，`objects/sha256/ab/cd/<full-digest>`，相同内容只存/传一次。

每次 boot 返回 capability 协商结果（runtimeID、guestPlatform、baseImageDigest、capabilities、packageGroups、limits）。**Agent 根据 capability 选工具和恢复策略，不根据设备名分支。** 平台差异只能通过 capability 暴露，不能写成 `if runtimeKind == "..."` 分支。

runtime 实现细节不得渗入 Agent Core、持久化层或 UI：上层不得读取特定 runtime 的路径、进程模型、syscall 编号或内部文件系统结构。契约测试必须能对任意 `RuntimePort` 实现运行，包括一个纯内存 fake。违反这些边界应在代码评审阶段拦下。

## 三类 guest 文件空间

guest 内部路径稳定，**宿主真实路径不得进入 Prompt 和可移植轨迹**：

```text
/sitation/session/<id>/workspace    会话可写工作区
/sitation/global/{skills,memory}    用户全局资源
/sitation/mounts/<mount-id>         外部授权目录
```

## 数据与同步原则

- **本地数据库是真相源，云端只是复制通道。** 所有读写先落本地事务再入 outbox；同步层绝不在 UI 写入的同步调用链上。未登录 iCloud 时 App 仍完整可用。
- **不同步 VM/rootfs 镜像。** 只同步环境清单、内容寻址对象、会话事件和用户选择的产物。VM disk、package cache、secret 永不入同步。
- **借鉴 Nix 原则但不引入 Nix 本体**：不可变输入、锁文件、内容寻址存储、derivation 风格步骤描述。
- **"可恢复"优先于"绝对确定性重放"。**
- **iOS 是完整本地运行环境，但不是常驻服务器。** 后台执行受系统预算约束，不能作为正确性前提。

## 编码时的具体约束

- **secret 处理**：日志、stdout/stderr、env、配置、文件在进入内容寻址存储前做 secret scanning/redaction。env 中的 secret 值不进 env digest 对象，只记录稳定的 slot 名（如 `provider.anthropic.api-key`），重放时重新授权。token 进 Keychain，不注入通用环境变量。轨迹不得记录 Keychain token、security-scoped bookmark 原始数据或宿主绝对路径。
- **事件不可变**：event 以 eventID 去重，append-only，**不做 last-write-wins**；进入同步层后不原地改写，修正靠新事件表达。UI 通过 projection 获得当前状态。
- **冲突可见，不静默覆盖**：同路径不同 base hash 保留两份并产生冲突事件；依赖缺失时产生显式事件，UI 必须提示缺什么，而非静默失败。
- **删除用 tombstone + 保留期**，避免离线设备复活已删除数据。
- **高频 stdout chunk 不要一条一个云端 record**，本地累积成不可变 event page 再上传。
- **文件授权**：security-scoped bookmark 持久化并检测 stale，成对调用 scope start/stop；明确区分"无权限"/"未下载"/"暂不可用"；写操作用原子临时文件 + replace；只同步 mount 的逻辑描述，不同步宿主路径。
- **step boundary 协议 macOS 与 iOS 共用**，不为桌面端开特例，这样崩溃/重启都能恢复。

## 文档写作约定

文档为中文 markdown，避免 emoji。每篇有状态头（`> 文档状态：v0.1，候选` + 更新日期）。修改已决结论时需同步更新受影响章节并保持交叉引用。
