import Testing
import Foundation
@testable import masko

@Suite("Cursor integration")
@MainActor
struct CursorIntegrationTests {
    @Test("audited agent versions request review after an update")
    func auditedAgentVersionsRequestReviewAfterUpdate() {
        #expect(AgentIntegrationCompatibility.claudeCodeTestedVersion == "2.1.227")
        #expect(AgentIntegrationCompatibility.codexTestedVersion == "0.147.0")
        #expect(AgentIntegrationCompatibility.cursorTestedVersion == "3.16.17")
        #expect(AgentIntegrationCompatibility.hermesTestedVersion == "0.17.0")
        #expect(!AgentIntegrationCompatibility.requiresReview(
            installedVersion: "cursor 3.16.17",
            testedVersion: AgentIntegrationCompatibility.cursorTestedVersion
        ))
        #expect(AgentIntegrationCompatibility.requiresReview(
            installedVersion: "cursor 3.17.0",
            testedVersion: AgentIntegrationCompatibility.cursorTestedVersion
        ))
        #expect(AgentIntegrationCompatibility.requiresReview(
            installedVersion: "cursor 3.16.170",
            testedVersion: AgentIntegrationCompatibility.cursorTestedVersion
        ))
    }

    @Test("Cursor source accepts explicit Cursor events and nil-source Cursor hook names")
    func cursorSourceAcceptsCursorEvents() {
        let source = CursorSource()

        #expect(source.acceptsHook(AgentEvent(hookEventName: "sessionStart", source: "cursor")))
        #expect(source.acceptsHook(AgentEvent(hookEventName: "sessionStart", source: "cursor-desktop")))
        #expect(source.acceptsHook(AgentEvent(hookEventName: "sessionStart", source: nil)))
        #expect(source.acceptsHook(AgentEvent(hookEventName: "beforeSubmitPrompt", source: nil)))
        #expect(!source.acceptsHook(AgentEvent(hookEventName: "sessionStart", source: "claude-code")))
        #expect(!source.acceptsHook(AgentEvent(hookEventName: "sessionStart", source: "codex-cli")))
    }

    @Test("Cursor source normalizes Cursor hook names to shared agent lifecycle names")
    func cursorSourceNormalizesHookNames() {
        let source = CursorSource()
        var emitted: [AgentEvent] = []
        source.onEvent = { emitted.append($0) }

        source.handleHookEvent(AgentEvent(
            hookEventName: "beforeSubmitPrompt",
            sessionId: "cursor-session",
            cwd: "/Users/test/project",
            source: "cursor"
        ))
        source.handleHookEvent(AgentEvent(
            hookEventName: "afterFileEdit",
            sessionId: "cursor-session",
            cwd: "/Users/test/project",
            source: "cursor"
        ))
        source.handleHookEvent(AgentEvent(
            hookEventName: "afterAgentResponse",
            sessionId: "cursor-session",
            cwd: "/Users/test/project",
            source: "cursor"
        ))
        source.handleHookEvent(AgentEvent(
            hookEventName: "sessionEnd",
            sessionId: "cursor-session",
            cwd: "/Users/test/project",
            source: "cursor"
        ))

        #expect(emitted.map(\.hookEventName) == [
            HookEventType.userPromptSubmit.rawValue,
            HookEventType.postToolUse.rawValue,
            HookEventType.stop.rawValue,
            HookEventType.sessionEnd.rawValue,
        ])
        #expect(emitted.allSatisfy { $0.source == "cursor" })
    }

    @Test("Cursor source normalizes subagent lifecycle hooks")
    func cursorSourceNormalizesSubagentLifecycle() {
        let source = CursorSource()
        var emitted: [AgentEvent] = []
        source.onEvent = { emitted.append($0) }

        source.handleHookEvent(AgentEvent(
            hookEventName: "subagentStart",
            sessionId: "cursor-session",
            source: "cursor"
        ))
        source.handleHookEvent(AgentEvent(
            hookEventName: "subagentStop",
            sessionId: "cursor-session",
            source: "cursor"
        ))

        #expect(emitted.map(\.eventType) == [.subagentStart, .subagentStop])
    }

    @Test("nil-source lower-camel Cursor hooks are classified as Cursor")
    func nilSourceCursorHooksAreClassifiedAsCursor() {
        #expect(AgentEvent(hookEventName: "beforeSubmitPrompt", source: nil).assistantClientKind == .cursor)
        #expect(AgentEvent(hookEventName: "preToolUse", source: nil).assistantClientKind == .cursor)
        #expect(AgentEvent(hookEventName: "stop", source: nil).assistantClientKind == .cursor)
        #expect(AgentEvent(hookEventName: HookEventType.stop.rawValue, source: nil).assistantClientKind == .claude)
    }

    @Test("Cursor source dedupes duplicate hook payloads")
    func cursorSourceDedupesDuplicateHookPayloads() {
        let source = CursorSource()
        var emitted: [AgentEvent] = []
        source.onEvent = { emitted.append($0) }

        source.handleHookEvent(AgentEvent(
            hookEventName: "preToolUse",
            sessionId: "cursor-session",
            cwd: "/tmp/project",
            toolName: "Shell",
            toolUseId: "call-1",
            source: "cursor"
        ))
        source.handleHookEvent(AgentEvent(
            hookEventName: "preToolUse",
            sessionId: "cursor-session",
            cwd: "/tmp/project",
            toolName: "Shell",
            toolUseId: "call-1",
            source: nil
        ))
        source.handleHookEvent(AgentEvent(
            hookEventName: "preToolUse",
            sessionId: "cursor-session",
            cwd: "/tmp/project",
            toolName: "Shell",
            toolUseId: "call-2",
            source: nil
        ))

        #expect(emitted.map(\.toolUseId) == ["call-1", "call-2"])
        #expect(emitted.allSatisfy { $0.source == "cursor" })
    }

    @Test("Cursor aliases decode from observed hook field names")
    func cursorAliasesDecode() throws {
        let payload = """
        {
          "hook_event_name": "afterShellExecution",
          "source": "cursor",
          "conversation_id": "conversation-1",
          "workspace_roots": ["/Users/test/project"],
          "call_id": "call-1",
          "turn_id": "turn-1",
          "text": "Which path should I take?",
          "cursor_version": "3.4.20"
        }
        """

        let event = try JSONDecoder().decode(AgentEvent.self, from: Data(payload.utf8))

        #expect(event.assistantClientKind == .cursor)
        #expect(event.assistantDisplayName == "Cursor")
        #expect(event.sessionId == "conversation-1")
        #expect(event.cwd == "/Users/test/project")
        #expect(event.toolUseId == "call-1")
        #expect(event.taskId == "turn-1")
        #expect(event.message == "Which path should I take?")
        #expect(event.model == "3.4.20")
    }

    @Test("Cursor response text survives lifecycle normalization")
    func cursorResponseTextSurvivesNormalization() {
        let normalized = CursorSource.normalized(AgentEvent(
            hookEventName: "afterAgentResponse",
            sessionId: "cursor-session",
            message: "Which path should I take?",
            source: "cursor"
        ))

        #expect(normalized.eventType == .stop)
        #expect(normalized.message == "Which path should I take?")
        #expect(normalized.lastAssistantMessage == "Which path should I take?")
    }

    @Test("Cursor system app records Cursor sessions through app runtime")
    func cursorSystemAppRecordsSession() {
        var records: [AgentSessionEvent] = []
        var behaviorFamilies: [MascotBehaviorFamily] = []
        let context = AppRuntimeContext(
            mascot: MascotContext(
                behavior: { family, _, _, _, _, _, _, _ in
                    behaviorFamilies.append(family)
                    return "cursor-behavior"
                },
                clear: { _ in },
                clearBehaviorByKey: { _, _ in }
            ),
            interactions: .noop,
            haptics: .noop,
            agent: AgentContext(
                sessions: AgentSessionsContext(record: { records.append($0) }),
                tokens: .noop,
                permissions: .noop,
                lifecycle: .noop
            )
        )

        AgentSystemApp(spec: .cursor).handle(
            event: AgentEvent(
                hookEventName: HookEventType.sessionStart.rawValue,
                sessionId: "cursor-session",
                cwd: "/Users/test/project",
                source: "cursor"
            ),
            context: context
        )

        #expect(records.count == 1)
        #expect(records.first?.sessionId == "cursor-session")
        #expect(records.first?.source == .cursor)
        // Working is derived from session phase by the Cursor App;
        // the app no longer pushes a working behavior request on sessionStart.
        #expect(behaviorFamilies.isEmpty)
    }

    @Test("Cursor stop ends session activity in the session scope")
    func cursorSessionActivityUsesSessionScope() {
        var records: [AgentSessionEvent] = []
        var behaviorKeys: [String?] = []
        var clears: [(String, MascotBehaviorScope)] = []
        let context = AppRuntimeContext(
            mascot: MascotContext(
                behavior: { _, _, _, _, _, _, _, dedupeKey in
                    behaviorKeys.append(dedupeKey)
                    return "behavior"
                },
                clear: { _ in },
                clearBehaviorByKey: { key, scope in clears.append((key, scope)) }
            ),
            interactions: .noop,
            haptics: .noop,
            agent: AgentContext(
                sessions: AgentSessionsContext(record: { records.append($0) }),
                tokens: .noop,
                permissions: .noop,
                lifecycle: .noop
            )
        )
        let app = AgentSystemApp(spec: .cursor)

        app.handle(event: AgentEvent(
            hookEventName: HookEventType.sessionStart.rawValue,
            sessionId: "cursor-session",
            source: "cursor"
        ), context: context)
        app.handle(event: AgentEvent(
            hookEventName: HookEventType.userPromptSubmit.rawValue,
            sessionId: "cursor-session",
            source: "cursor"
        ), context: context)
        app.handle(event: AgentEvent(
            hookEventName: HookEventType.stop.rawValue,
            sessionId: "cursor-session",
            source: "cursor",
            status: "completed"
        ), context: context)

        // Phase recording is the app's job and still holds; the mascot working
        // behavior is derived from these phases by the Cursor App, so
        // the app emits no per-session "activity" behavior requests or clears.
        #expect(records.map(\.kind) == [.started, .running, .ended])
        #expect(!behaviorKeys.contains("session:cursor-session:activity"))
        #expect(!clears.contains { $0.0 == "activity" })
    }

    @Test("Cursor app subscribes to its connector events and interactions")
    func cursorAppDeclaresConnectorSubscriptions() {
        let app = AgentSystemApp(spec: .cursor)

        #expect(app.id == "cursor")
        #expect(app.subscriptions == [.connector("cursor-hooks"), .interaction("cursor-hooks")])
    }

    @Test("runtime bootstrap registers Cursor source and system app")
    func runtimeBootstrapRegistersCursor() {
        let registry = ConnectorRegistry()
        let source = CursorSource()
        registry.register(source)

        #expect(registry.connector(id: "cursor-hooks") is CursorSource)
        #expect(AgentSystemApp(spec: .cursor).id == "cursor")
    }

    @Test("Cursor hook installer uses Cursor's direct hook schema")
    func cursorHookInstallerUsesDirectSchema() {
        let entry = HookInstaller.hookEntry(for: HookInstaller.cursor, event: "sessionStart")

        #expect(entry["type"] as? String == "command")
        #expect(entry["hooks"] == nil)
        #expect(entry["matcher"] == nil)
        #expect(entry["async"] == nil)
        #expect((entry["command"] as? String)?.contains("--source cursor") == true)
        #expect(HookInstaller.cursor.events.contains("subagentStart"))
        #expect(HookInstaller.cursor.events.contains("subagentStop"))
    }

    @Test("Codex hook installer covers current session and subagent lifecycle")
    func codexHookInstallerCoversCurrentLifecycle() {
        #expect(HookInstaller.codex.events.contains("SubagentStart"))
        #expect(HookInstaller.codex.events.contains("SubagentStop"))
        #expect(HookInstaller.codex.events.contains("SessionEnd"))
    }

    @Test("Claude hook installer still uses nested hook schema")
    func claudeHookInstallerStillUsesNestedSchema() {
        let entry = HookInstaller.hookEntry(for: HookInstaller.claude, event: "Stop")
        let hooks = entry["hooks"] as? [[String: Any]]

        #expect(entry["matcher"] as? String == "")
        #expect(hooks?.first?["type"] as? String == "command")
        #expect(hooks?.first?["async"] as? Bool == true)
        #expect(entry["command"] == nil)
    }
}
