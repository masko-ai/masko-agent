import Foundation

struct AgentLifecycleMappingPolicy {
    let sessionSource: AgentSource
    let userPromptCreatesRunningSession: Bool
    let postToolUseCreatesRunningSession: Bool
    let postCompactSessionKind: AgentSessionEvent.Kind
    let completedStopSessionKind: AgentSessionEvent.Kind
    let interruptedStopSessionKind: AgentSessionEvent.Kind

    // Mascot working/waiting behavior is not carried here. This policy maps
    // hook events to shared session facts; each Agent App observes its own
    // facts and owns the corresponding mascot requests.

    init(
        sessionSource: AgentSource,
        userPromptCreatesRunningSession: Bool = true,
        postToolUseCreatesRunningSession: Bool = true,
        postCompactSessionKind: AgentSessionEvent.Kind = .running,
        completedStopSessionKind: AgentSessionEvent.Kind = .idle,
        interruptedStopSessionKind: AgentSessionEvent.Kind = .idle
    ) {
        self.sessionSource = sessionSource
        self.userPromptCreatesRunningSession = userPromptCreatesRunningSession
        self.postToolUseCreatesRunningSession = postToolUseCreatesRunningSession
        self.postCompactSessionKind = postCompactSessionKind
        self.completedStopSessionKind = completedStopSessionKind
        self.interruptedStopSessionKind = interruptedStopSessionKind
    }

    static let claudeCode = AgentLifecycleMappingPolicy(sessionSource: .claudeCode, postCompactSessionKind: .idle)

    /// Codex can deliver a late tool completion after Escape has already
    /// closed the turn, so a tool result never reopens the session.
    static let codex = AgentLifecycleMappingPolicy(sessionSource: .codex, postToolUseCreatesRunningSession: false)

    static let kimiCode = AgentLifecycleMappingPolicy(sessionSource: .kimiCode)

    static let grokBuild = AgentLifecycleMappingPolicy(sessionSource: .grokBuild)

    static let openCode = AgentLifecycleMappingPolicy(sessionSource: .openCode)

    static let cursor = AgentLifecycleMappingPolicy(sessionSource: .cursor, completedStopSessionKind: .ended)

    static let hermes = AgentLifecycleMappingPolicy(sessionSource: .hermes)
}

enum AgentEventLifecycleMapper {
    static func sessionEvent(
        from event: AgentEvent,
        policy: AgentLifecycleMappingPolicy
    ) -> AgentSessionEvent? {
        guard let sessionId = event.sessionId, !sessionId.isEmpty,
              let kind = sessionKind(for: event, policy: policy) else {
            return nil
        }
        return AgentSessionEvent(
            sessionId: sessionId,
            kind: kind,
            projectDir: event.cwd,
            projectName: event.projectName,
            source: policy.sessionSource,
            toolName: event.toolName,
            terminalPid: event.terminalPid,
            shellPid: event.shellPid,
            transcriptPath: event.transcriptPath,
            hostSessionId: event.hostSessionId,
            prompt: event.eventType == .userPromptSubmit ? (event.prompt ?? event.taskSubject) : nil,
            agentTitle: event.sessionTitle,
            occurredAt: event.receivedAt,
            activityDetail: activityDetail(for: event)
        )
    }

    /// Tools that only read the project. While one runs the mascot reads.
    /// Claude Code, Cursor, Kimi and Grok: read, grep, glob, ls; OpenCode adds
    /// list; Hermes: read_file, search_files.
    static let readingToolNames: Set<String> = [
        "read", "grep", "glob", "ls", "list", "read_file", "search_files"
    ]

    /// What the agent does once this event lands, until the next one: a read
    /// tool starting means reading; a prompt, a turn start or a tool result
    /// means thinking until the next tool starts. Anything else (another
    /// tool, a permission request, compacting, a stop, the end) means neither.
    static func activityDetail(for event: AgentEvent) -> AgentSessionActivity.Detail {
        switch event.eventType {
        case .preToolUse?:
            guard let toolName = event.toolName?.lowercased(), !toolName.isEmpty else { return .other }
            if readingToolNames.contains(toolName) { return .reading }
            let candidates = AgentToolReaction.candidates(forToolName: toolName)
            return candidates.isEmpty ? .other : .tool(candidates: candidates)
        case .userPromptSubmit?, .turnStarted?, .postToolUse?, .postToolUseFailure?:
            return .thinking
        default:
            return .other
        }
    }

    static func lifecycleInput(
        from event: AgentEvent,
        policy: AgentLifecycleMappingPolicy,
        hasActivePermissionRequest: Bool
    ) -> AgentLifecycleInput {
        AgentLifecycleInput(
            kind: lifecycleKind(for: event),
            sessionId: event.sessionId ?? "unknown-session",
            source: policy.sessionSource.appId,
            projectName: event.projectName,
            hasActivePermissionRequest: hasActivePermissionRequest
        )
    }

    private static func sessionKind(
        for event: AgentEvent,
        policy: AgentLifecycleMappingPolicy
    ) -> AgentSessionEvent.Kind? {
        guard let eventType = event.eventType else { return nil }
        switch eventType {
        case .sessionStart:
            return .started
        case .userPromptSubmit, .turnStarted:
            return policy.userPromptCreatesRunningSession ? .running : nil
        case .preToolUse, .permissionRequest:
            return .running
        case .postToolUse, .postToolUseFailure:
            // Codex can deliver a late tool completion after Escape has
            // already closed the turn. It must not reopen an idle session.
            return policy.postToolUseCreatesRunningSession ? .running : nil
        case .preCompact:
            return .compacting
        case .postCompact:
            return policy.postCompactSessionKind
        case .interrupt:
            return policy.interruptedStopSessionKind
        case .stopCancelled:
            return policy.interruptedStopSessionKind
        case .stop where isInterruptedStop(event):
            return policy.interruptedStopSessionKind
        case .stop:
            return policy.completedStopSessionKind
        case .stopFailure:
            return .idle
        case .sessionEnd:
            return .ended
        case .subagentStart:
            return .subagentStarted(id: event.agentId)
        case .subagentStop:
            return .subagentStopped(id: event.agentId)
        case .permissionResult, .permissionDenied, .sessionHeartbeat, .notification, .taskCompleted, .teammateIdle, .configChange, .worktreeCreate, .worktreeRemove:
            return nil
        }
    }

    private static func lifecycleKind(for event: AgentEvent) -> AgentLifecycleInput.Kind {
        guard let eventType = event.eventType else { return .other }
        switch eventType {
        case .interrupt, .stopCancelled:
            return .interrupted
        case .stop:
            return isInterruptedStop(event) ? .interrupted : .completed
        case .stopFailure:
            return .failed
        default:
            return .other
        }
    }

    private static func isInterruptedStop(_ event: AgentEvent) -> Bool {
        let values = [event.reason, event.status].compactMap { $0?.lowercased() }
        return values.contains { value in
            value == "interrupted" || value == "cancelled" || value == "canceled"
        }
    }
}
