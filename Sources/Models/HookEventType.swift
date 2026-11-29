import Foundation

enum HookEventType: String, Codable, CaseIterable, Identifiable {
    case sessionStart = "SessionStart"
    case sessionEnd = "SessionEnd"
    case userPromptSubmit = "UserPromptSubmit"
    case preToolUse = "PreToolUse"
    case postToolUse = "PostToolUse"
    case postToolUseFailure = "PostToolUseFailure"
    case permissionRequest = "PermissionRequest"
    case permissionResult = "PermissionResult"
    case turnStarted = "TurnStarted"
    case sessionHeartbeat = "SessionHeartbeat"
    case interrupt = "Interrupt"
    case stop = "Stop"
    case stopFailure = "StopFailure"
    case stopCancelled = "StopCancelled"
    case permissionDenied = "PermissionDenied"
    case subagentStart = "SubagentStart"
    case subagentStop = "SubagentStop"
    case notification = "Notification"
    case preCompact = "PreCompact"
    case postCompact = "PostCompact"
    case taskCompleted = "TaskCompleted"
    case teammateIdle = "TeammateIdle"
    case configChange = "ConfigChange"
    case worktreeCreate = "WorktreeCreate"
    case worktreeRemove = "WorktreeRemove"

    var id: String { rawValue }
}
