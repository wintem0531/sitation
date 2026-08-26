import Domain

/// 断言事件顺序时需要一个稳定的短名。
///
/// 刻意只存在于测试侧：`Payload` 的 case 名不是契约的一部分，
/// 把它做成 Domain 的公开成员等于允许上层拿 case 名做分支判断。
extension ExecutionEvent.Payload {
    var caseName: String {
        switch self {
        case .runCreated: "runCreated"
        case .environmentResolved: "environmentResolved"
        case .packageGroupMissing: "packageGroupMissing"
        case .userMessageAdded: "userMessageAdded"
        case .modelRequestStarted: "modelRequestStarted"
        case .modelResponseCompleted: "modelResponseCompleted"
        case .toolCallProposed: "toolCallProposed"
        case .permissionGranted: "permissionGranted"
        case .permissionDenied: "permissionDenied"
        case .toolCallStarted: "toolCallStarted"
        case .toolCallCompleted: "toolCallCompleted"
        case .toolCallFailed: "toolCallFailed"
        case .commandStarted: "commandStarted"
        case .stdoutChunk: "stdoutChunk"
        case .stderrChunk: "stderrChunk"
        case .fileDeltaRecorded: "fileDeltaRecorded"
        case .fileConflictDetected: "fileConflictDetected"
        case .commandExited: "commandExited"
        case .checkpointCreated: "checkpointCreated"
        case .contextCompacted: "contextCompacted"
        case .contextBudgetExceeded: "contextBudgetExceeded"
        case .providerFallback: "providerFallback"
        case .runPaused: "runPaused"
        case .runResumed: "runResumed"
        case .runCompleted: "runCompleted"
        case .runFailed: "runFailed"
        }
    }
}
