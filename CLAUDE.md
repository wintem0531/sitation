# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## 仓库当前状态

**本仓库处于规划阶段，尚无代码。** 没有 `package.json`、`Package.swift`、`pyproject.toml` 或任何构建系统。

因此**没有 build / lint / test 命令**。不要凭猜测创建构建配置，也不要提前创建空目录骨架——等运行时与语言选型定案后再初始化实际工程。

设计文档保留在本地 `docs/`（未纳入版本控制）。若该目录存在，改动任何设计前先通读，其中 `docs/adr/` 下的 ADR 为权威已决内容，优先级高于其他文档中的开放表述。

## 项目是什么

Sitation 是一个**离线优先、设备自治、以本地 Linux 为统一工具工作面**的 Agent 客户端，面向 macOS 与 iOS/iPadOS。核心命题：用户在任一设备上创建、运行、继续同一项工作，不要求另一台电脑在线，也不以同步整个系统镜像为代价。

## 语言与技术选型

首版 Apple 客户端：SwiftUI（macOS/iOS 共享 App shell、设计系统、Presentation Model 与大部分 View）+ Swift concurrency + SQLite（本地权威数据）+ 版本化 JSON/CBOR/Protobuf 契约。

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
