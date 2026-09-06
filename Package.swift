// swift-tools-version: 6.2
import PackageDescription

// 目录布局遵循 docs/roadmap-and-open-questions.md §5：
// packages/ 为可共享层，runtimes/ 为平台 adapter，tests/contract 对任意 RuntimePort 实现运行。
let package = Package(
    name: "Sitation",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .library(name: "SitationFoundation", targets: ["SitationFoundation"]),
        .library(name: "RuntimeContracts", targets: ["RuntimeContracts"]),
        .library(name: "Domain", targets: ["Domain"]),
        .library(name: "Persistence", targets: ["Persistence"]),
        .library(name: "AgentCore", targets: ["AgentCore"]),
        .library(name: "SyncCloudKit", targets: ["SyncCloudKit"]),
        .library(name: "DesignSystem", targets: ["DesignSystem"]),
        .library(name: "Presentation", targets: ["Presentation"]),
        .library(name: "RuntimeFake", targets: ["RuntimeFake"]),
        .library(name: "RuntimeMacVZ", targets: ["RuntimeMacVZ"]),
        .library(name: "RuntimeIOSISH", targets: ["RuntimeIOSISH"]),
    ],
    targets: [
        .target(
            name: "SitationFoundation",
            path: "packages/foundation/Sources/SitationFoundation",
            swiftSettings: .strict
        ),
        .target(
            name: "RuntimeContracts",
            dependencies: ["SitationFoundation"],
            path: "packages/runtime-contracts/Sources/RuntimeContracts",
            swiftSettings: .strict
        ),
        .target(
            name: "Domain",
            dependencies: ["SitationFoundation", "RuntimeContracts"],
            path: "packages/domain/Sources/Domain",
            swiftSettings: .strict
        ),
        .target(
            name: "Persistence",
            // ArtifactStore 契约在 RuntimeContracts，过渡期的内容寻址实现需要它。
            dependencies: ["SitationFoundation", "Domain", "RuntimeContracts"],
            path: "packages/persistence/Sources/Persistence",
            swiftSettings: .strict
        ),
        .target(
            name: "AgentCore",
            dependencies: ["SitationFoundation", "RuntimeContracts", "Domain", "Persistence"],
            path: "packages/agent-core/Sources/AgentCore",
            swiftSettings: .strict
        ),
        .target(
            name: "SyncCloudKit",
            dependencies: ["SitationFoundation", "Domain", "Persistence"],
            path: "packages/sync-cloudkit/Sources/SyncCloudKit",
            swiftSettings: .strict
        ),
        .target(
            name: "DesignSystem",
            dependencies: ["SitationFoundation"],
            path: "packages/design-system/Sources/DesignSystem",
            swiftSettings: .strict
        ),

        .target(
            name: "Presentation",
            dependencies: ["SitationFoundation"],
            path: "packages/presentation/Sources/Presentation",
            swiftSettings: .strict
        ),
        .testTarget(
            name: "PresentationTests",
            dependencies: ["Presentation", "SitationFoundation"],
            path: "tests/unit/PresentationTests",
            swiftSettings: .strict
        ),

        // runtime adapter：只允许依赖契约层，不得反向依赖 Domain/AgentCore。
        .target(
            name: "RuntimeFake",
            dependencies: ["SitationFoundation", "RuntimeContracts"],
            path: "runtimes/fake/Sources/RuntimeFake",
            swiftSettings: .strict
        ),
        .target(
            name: "RuntimeMacVZ",
            dependencies: ["SitationFoundation", "RuntimeContracts"],
            path: "runtimes/macos-vz/Sources/RuntimeMacVZ",
            swiftSettings: .strict
        ),
        .target(
            name: "RuntimeIOSISH",
            dependencies: ["SitationFoundation", "RuntimeContracts"],
            path: "runtimes/ios-ish/Sources/RuntimeIOSISH",
            swiftSettings: .strict
        ),

        .testTarget(
            name: "RuntimeContractTests",
            dependencies: ["RuntimeContracts", "RuntimeFake"],
            path: "tests/contract/RuntimeContractTests",
            swiftSettings: .strict
        ),
        .testTarget(
            name: "DomainTests",
            dependencies: ["Domain", "SitationFoundation"],
            path: "tests/unit/DomainTests",
            swiftSettings: .strict
        ),
        .testTarget(
            name: "AgentCoreTests",
            dependencies: ["AgentCore", "RuntimeFake", "Persistence", "Domain", "SitationFoundation"],
            path: "tests/unit/AgentCoreTests",
            swiftSettings: .strict
        ),
    ]
)

extension [SwiftSetting] {
    /// 全部 target 统一开启严格并发检查，避免后期补齐 Sendable 的成本。
    static var strict: [SwiftSetting] {
        [.swiftLanguageMode(.v6), .enableUpcomingFeature("ExistentialAny")]
    }
}
