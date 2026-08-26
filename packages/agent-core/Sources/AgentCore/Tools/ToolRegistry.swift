import Domain
import Foundation
import RuntimeContracts
import SitationFoundation

/// 工具声明。发给 provider 的部分是 `parametersJSON`，权限与副作用标记留给本地。
public struct ToolSpec: Hashable, Sendable {
    public let name: String
    public let description: String
    /// JSON Schema，序列化后原样交给 provider。此处不实现校验：
    /// 契约层的 schema 也只以 digest 出现，本轮不引入 schema 引擎。
    public let parametersJSON: Data
    /// 复用契约层的 `PermissionRequirement`，不另立一套等价枚举。
    public let permission: PermissionRequirement
    /// replay 时据此跳过。默认 `ReplayPolicy.allowExternalSideEffects` 为 false。
    public let hasExternalSideEffects: Bool

    public init(
        name: String,
        description: String,
        parametersJSON: Data,
        permission: PermissionRequirement,
        hasExternalSideEffects: Bool
    ) {
        self.name = name
        self.description = description
        self.parametersJSON = parametersJSON
        self.permission = permission
        self.hasExternalSideEffects = hasExternalSideEffects
    }
}

/// 模型提议的一次调用。`stepID` 在提议时即分配，使后续所有事件可归属到同一 step。
public struct ToolCall: Hashable, Sendable {
    public let stepID: StepID
    public let toolName: String
    public let argumentsJSON: Data

    public init(stepID: StepID, toolName: String, argumentsJSON: Data) {
        self.stepID = stepID
        self.toolName = toolName
        self.argumentsJSON = argumentsJSON
    }
}

public struct ToolResult: Hashable, Sendable {
    public let stepID: StepID
    public let outcome: Outcome

    public init(stepID: StepID, outcome: Outcome) {
        self.stepID = stepID
        self.outcome = outcome
    }

    /// 成功结果只以 digest 回到事件流；失败沿用既有 `reason: String` 风格
    /// （与 `permissionDenied`/`runFailed` 一致）。
    public enum Outcome: Hashable, Sendable {
        case ok(contentObject: ContentDigest)
        case failed(reason: String)
    }
}

/// 工具执行所需的上下文。工具自己不持有端口，避免每个工具各自决定怎么用沙箱。
public struct ToolContext: Sendable {
    public let sessionID: SessionID
    public let runID: RunID
    public let cwd: GuestPath
    public let environment: EnvironmentSnapshot
    public let grants: PermissionGrantSnapshot
    public let mounts: [MountSnapshot]

    public init(
        sessionID: SessionID,
        runID: RunID,
        cwd: GuestPath,
        environment: EnvironmentSnapshot,
        grants: PermissionGrantSnapshot,
        mounts: [MountSnapshot] = []
    ) {
        self.sessionID = sessionID
        self.runID = runID
        self.cwd = cwd
        self.environment = environment
        self.grants = grants
        self.mounts = mounts
    }
}

public protocol Tool: Sendable {
    var spec: ToolSpec { get }
    func invoke(_ call: ToolCall, context: ToolContext) async throws -> ToolResult
}

/// 内置工具注册表。
///
/// 内置集刻意只有 5 个：`bash`、`read`/`write`/`edit`、`host`。`grep` 与 `find`
/// **不内置**——用 `bash` 加包组里的 ripgrep/fd。这既少写两份 Swift 搜索实现，
/// 也让"加能力 = 加一个 guest CLI"这条扩展路径从第一天就成立，而不是先长出
/// 一堆内置工具、日后再宣称支持插件。
public struct ToolRegistry: Sendable {
    private let tools: [String: any Tool]

    public init(tools: [any Tool]) {
        self.tools = Dictionary(tools.map { ($0.spec.name, $0) }, uniquingKeysWith: { first, _ in first })
    }

    public func tool(named name: String) -> (any Tool)? { tools[name] }

    /// 告诉模型的工具声明。
    ///
    /// 当前 5 个内置工具只依赖四大端口本身（execute 属五方法闭集、文件工具走
    /// `FilesystemPort`、host 工具自身即 capability 门面），没有一个依赖可选
    /// capability，所以这里没有过滤条件。真正需要按 capability 收窄的是 `host`
    /// 工具**内部**可调用的 manifest 列表（见 `HostTool`），而不是工具是否存在。
    /// 等出现依赖 `pty` 之类可选能力的内置工具时，过滤才在这里发生。
    public var specs: [ToolSpec] {
        tools.values.map(\.spec).sorted { $0.name < $1.name }
    }
}
