import Testing
@testable import masko

@Suite("Agent event lifecycle mapper")
@MainActor
struct AgentEventLifecycleMapperTests {
    @Test func postToolUseBashCarriesTheToolName() {
        let event = AgentEvent(
            hookEventName: HookEventType.postToolUse.rawValue,
            sessionId: "s1",
            cwd: "/tmp/project",
            toolName: "Bash",
            toolInput: ["command": AnyCodable("npm test")],
            source: "claude-code"
        )

        let sessionEvent = AgentEventLifecycleMapper.sessionEvent(from: event, policy: .claudeCode)
        #expect(sessionEvent?.toolName == "Bash")
    }

    @Test func claudeUserPromptRecordsRunning() {
        // A Claude UserPromptSubmit opens a running session. The mascot working
        // behavior is derived from this phase by the owning Agent App,
        // not requested here - so we only assert the phase.
        let event = AgentEvent(
            hookEventName: HookEventType.userPromptSubmit.rawValue,
            sessionId: "s1",
            cwd: "/tmp/project",
            source: "claude-code"
        )

        #expect(AgentEventLifecycleMapper.sessionEvent(from: event, policy: .claudeCode)?.kind == .running)
    }

    @Test func doctorPingDoesNotRecordSession() {
        let event = AgentEvent(
            hookEventName: "MaskoDoctorPing",
            sessionId: "doctor-test-1",
            cwd: "/tmp/project",
            source: "claude-code"
        )

        #expect(AgentEventLifecycleMapper.sessionEvent(from: event, policy: .claudeCode) == nil)
        #expect(AgentEventLifecycleMapper.sessionEvent(from: event, policy: .codex) == nil)
        #expect(AgentEventLifecycleMapper.sessionEvent(from: event, policy: .cursor) == nil)
    }

    @Test func codexUserPromptRecordsRunning() {
        let event = AgentEvent(
            hookEventName: HookEventType.userPromptSubmit.rawValue,
            sessionId: "s1",
            cwd: "/tmp/project",
            source: "codex-cli"
        )

        let sessionEvent = AgentEventLifecycleMapper.sessionEvent(from: event, policy: .codex)
        #expect(sessionEvent?.kind == .running)
        #expect(sessionEvent?.source == .codex)
    }

    @Test func codexPostToolUseDoesNotReopenInterruptedTurn() {
        let postToolUse = AgentEvent(
            hookEventName: HookEventType.postToolUse.rawValue,
            sessionId: "s1",
            cwd: "/tmp/project",
            toolUseId: "tool-1",
            source: "codex-cli"
        )
        let postToolUseFailure = AgentEvent(
            hookEventName: HookEventType.postToolUseFailure.rawValue,
            sessionId: "s1",
            cwd: "/tmp/project",
            toolUseId: "tool-1",
            source: "codex-cli"
        )

        #expect(AgentEventLifecycleMapper.sessionEvent(from: postToolUse, policy: .codex) == nil)
        #expect(AgentEventLifecycleMapper.sessionEvent(from: postToolUseFailure, policy: .codex) == nil)
        #expect(AgentEventLifecycleMapper.sessionEvent(from: postToolUse, policy: .claudeCode)?.kind == .running)
    }

    @Test func cursorUserPromptRecordsRunning() {
        let event = AgentEvent(
            hookEventName: HookEventType.userPromptSubmit.rawValue,
            sessionId: "cursor-session",
            cwd: "/tmp/project",
            source: "cursor"
        )

        let sessionEvent = AgentEventLifecycleMapper.sessionEvent(from: event, policy: .cursor)
        #expect(sessionEvent?.kind == .running)
        #expect(sessionEvent?.source == .cursor)
    }

    @Test func cursorPolicyRecordsCursorSourceEvenWhenEventSourceIsMissing() {
        let event = AgentEvent(
            hookEventName: HookEventType.preToolUse.rawValue,
            sessionId: "cursor-session",
            cwd: "/tmp/project",
            toolName: "Shell",
            source: nil
        )

        let sessionEvent = AgentEventLifecycleMapper.sessionEvent(from: event, policy: .cursor)
        #expect(sessionEvent?.kind == .running)
        #expect(sessionEvent?.source == .cursor)
    }

    @Test func postCompactDiffersByPolicy() {
        let event = AgentEvent(
            hookEventName: HookEventType.postCompact.rawValue,
            sessionId: "s1",
            cwd: "/tmp/project",
            source: "codex-cli"
        )

        #expect(AgentEventLifecycleMapper.sessionEvent(from: event, policy: .claudeCode)?.kind == .idle)
        #expect(AgentEventLifecycleMapper.sessionEvent(from: event, policy: .codex)?.kind == .running)
        #expect(AgentEventLifecycleMapper.sessionEvent(from: event, policy: .cursor)?.kind == .running)
    }

    @Test func lifecycleInputUsesPolicyAppId() {
        let event = AgentEvent(
            hookEventName: HookEventType.stop.rawValue,
            sessionId: "s1",
            cwd: "/tmp/project",
            source: "cursor-desktop"
        )

        let input = AgentEventLifecycleMapper.lifecycleInput(
            from: event,
            policy: .cursor,
            hasActivePermissionRequest: false
        )

        #expect(input.kind == .completed)
        #expect(input.source == "cursor")
    }

    @Test func stopSessionKindDiffersByPolicy() {
        let event = AgentEvent(
            hookEventName: HookEventType.stop.rawValue,
            sessionId: "s1",
            cwd: "/tmp/project",
            source: "cursor",
            status: "completed"
        )

        #expect(AgentEventLifecycleMapper.sessionEvent(from: event, policy: .claudeCode)?.kind == .idle)
        #expect(AgentEventLifecycleMapper.sessionEvent(from: event, policy: .codex)?.kind == .idle)
        #expect(AgentEventLifecycleMapper.sessionEvent(from: event, policy: .cursor)?.kind == .ended)
    }

    @Test func interruptedCursorStopRemainsIdle() {
        let event = AgentEvent(
            hookEventName: HookEventType.stop.rawValue,
            sessionId: "s1",
            cwd: "/tmp/project",
            source: "cursor",
            status: "interrupted"
        )

        let sessionEvent = AgentEventLifecycleMapper.sessionEvent(from: event, policy: .cursor)
        let input = AgentEventLifecycleMapper.lifecycleInput(
            from: event,
            policy: .cursor,
            hasActivePermissionRequest: false
        )

        #expect(sessionEvent?.kind == .idle)
        #expect(input.kind == .interrupted)
    }
}
