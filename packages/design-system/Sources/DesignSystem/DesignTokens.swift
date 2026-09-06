import SwiftUI

/// 设计令牌。`system-architecture.md` §3.2 要求 macOS/iOS 共享颜色、排版、间距与组件 token；
/// 平台差异留给导航容器与输入方式，而不是各端各写一套数值。
///
/// UI 信息架构目前缺设计文档（`roadmap-and-open-questions.md` Q8），
/// 因此这里只固定标度，不预设具体视图结构。
public enum Spacing {
    public static let xs: CGFloat = 4
    public static let sm: CGFloat = 8
    public static let md: CGFloat = 12
    public static let lg: CGFloat = 16
    public static let xl: CGFloat = 24
    public static let xxl: CGFloat = 32
}

public enum CornerRadius {
    public static let sm: CGFloat = 6
    public static let md: CGFloat = 10
    public static let lg: CGFloat = 16
}

/// 语义色。使用 system 色以自动适配深浅色与增强对比度设置。
public enum SemanticColor {
    public static let brand = Color.indigo
    public static let primaryText = Color.primary
    public static let secondaryText = Color.secondary
    public static let separator = Color.gray.opacity(0.24)

    /// 运行状态色。含义与 `Run.State` 对应，避免各视图自行取色。
    public static func runState(_ isRunning: Bool, failed: Bool) -> Color {
        if failed { return .red }
        return isRunning ? .blue : .green
    }
}

public enum Typography {
    public static let sessionTitle = Font.headline
    public static let messageBody = Font.system(size: 14)
    /// 终端与日志使用等宽，且不随正文字号缩放规则改变对齐。
    public static let terminalOutput = Font.system(size: 11, design: .monospaced)
    public static let metadata = Font.system(size: 12)
}
