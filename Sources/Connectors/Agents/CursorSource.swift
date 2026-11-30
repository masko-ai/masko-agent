import Foundation
import Network

/// Cursor hook connector.
///
/// Cursor invokes `hook-sender --source cursor` from `~/.cursor/hooks.json`.
/// The payloads use lower-camel hook names, so this connector normalizes the
/// event name before the app runtime applies shared agent lifecycle behavior.
@MainActor
final class CursorSource: LocalHookConnector {
    let id = "cursor-hooks"

    var onEvent: ((AgentEvent) -> Void)?
    var onInteraction: ((ConnectorInteraction) async -> Void)?
    private var recentEventKeys: [String: Date] = [:]
    private let dedupTTL: TimeInterval = 2

    func start() throws {}
    func stop() {}

    func acceptsHook(_ event: AgentEvent) -> Bool {
        event.assistantClientKind == .cursor
    }

    func handleHookEvent(_ event: AgentEvent) {
        let normalized = Self.normalized(event)
        guard shouldEmit(normalized) else { return }
        onEvent?(normalized)
    }

    func handleHookPermission(event: AgentEvent, connection: NWConnection) {
        let normalized = Self.normalized(event)
        if shouldEmit(normalized) {
            onEvent?(normalized)
        }
        presentHeldHook(normalized, connection: connection, capabilities: HookConnectionTransport.nativePromptCapabilities)
    }

    private func shouldEmit(_ event: AgentEvent) -> Bool {
        guard let key = dedupKey(for: event) else { return true }
        let now = Date()
        recentEventKeys = recentEventKeys.filter { now.timeIntervalSince($0.value) <= dedupTTL }
        if let seenAt = recentEventKeys[key],
           now.timeIntervalSince(seenAt) <= dedupTTL {
            return false
        }
        recentEventKeys[key] = now
        return true
    }

    private func dedupKey(for event: AgentEvent) -> String? {
        guard let sessionId = event.sessionId, !sessionId.isEmpty else { return nil }
        let stableId = event.toolUseId ?? event.taskId
        if let stableId, !stableId.isEmpty {
            return "\(event.hookEventName)|\(sessionId)|\(stableId)"
        }
        switch event.eventType {
        case .userPromptSubmit:
            // Two prompts sent in a row are two turns; only a repeat of the
            // same prompt is dropped (invariant I32).
            return "\(event.hookEventName)|\(sessionId)|\(event.cwd ?? "")|\(event.prompt ?? event.message ?? "")"
        case .sessionStart, .preCompact, .stop, .sessionEnd:
            return "\(event.hookEventName)|\(sessionId)|\(event.cwd ?? "")"
        default:
            return nil
        }
    }

    static func normalized(_ event: AgentEvent) -> AgentEvent {
        AgentEvent(
            hookEventName: normalizedHookName(event.hookEventName),
            sessionId: event.sessionId,
            cwd: event.cwd,
            permissionMode: event.permissionMode,
            transcriptPath: event.transcriptPath,
            toolName: event.toolName,
            toolInput: event.toolInput,
            toolResponse: event.toolResponse,
            toolUseId: event.toolUseId,
            message: event.message,
            title: event.title,
            notificationType: event.notificationType,
            source: event.source ?? "cursor",
            reason: event.reason,
            status: event.status,
            model: event.model,
            stopHookActive: event.stopHookActive,
            lastAssistantMessage: event.lastAssistantMessage
                ?? (event.hookEventName == "afterAgentResponse" ? event.message : nil),
            agentId: event.agentId,
            agentType: event.agentType,
            taskId: event.taskId,
            taskSubject: event.taskSubject,
            permissionSuggestions: event.permissionSuggestions,
            terminalPid: event.terminalPid,
            shellPid: event.shellPid,
            prompt: event.prompt,
            sessionTitle: event.sessionTitle,
            inputTokens: event.inputTokens,
            outputTokens: event.outputTokens,
            cacheCreationInputTokens: event.cacheCreationInputTokens,
            cacheReadInputTokens: event.cacheReadInputTokens
        )
    }

    private static func normalizedHookName(_ name: String) -> String {
        switch name {
        case "workspaceOpen", "sessionStart":
            return HookEventType.sessionStart.rawValue
        case "sessionEnd":
            return HookEventType.sessionEnd.rawValue
        case "beforeSubmitPrompt":
            return HookEventType.userPromptSubmit.rawValue
        case "preToolUse":
            return HookEventType.preToolUse.rawValue
        case "postToolUse", "afterShellExecution", "afterMCPExecution", "afterFileEdit":
            return HookEventType.postToolUse.rawValue
        case "afterAgentResponse":
            return HookEventType.stop.rawValue
        case "subagentStart":
            return HookEventType.subagentStart.rawValue
        case "subagentStop":
            return HookEventType.subagentStop.rawValue
        case "postToolUseFailure":
            return HookEventType.postToolUseFailure.rawValue
        case "preCompact":
            return HookEventType.preCompact.rawValue
        case "stop":
            return HookEventType.stop.rawValue
        default:
            return name
        }
    }
}
