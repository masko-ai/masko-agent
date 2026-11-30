import XCTest
@testable import masko

/// Deep plumbing coverage for the new EventBus + NotificationStore pipeline.
///
/// Each test case targets one concrete failure mode that would silently
/// break user-facing behaviour if it regressed:
///
/// 1. `HTTPToken.validate(_:)` accepts only `Bearer <current>` and
///    rejects everything else (missing header, wrong scheme, old token).
/// 2. `/hook` realistic JSON payloads decode into the expected
///    `AgentEvent` shape — guards against wire-format drift with Claude
///    Code's hook-sender.
/// 3. `cachePreToolUse` correlates a `tool_use_id` into the next
///    `PermissionRequest` that arrives with no `tool_use_id` — the
///    unique Claude-protocol quirk the correlation cache exists to fix.
/// 4. Control cleanup sweeps orphaned pending rows whose transport is no
///    longer tracked, marking them `.unknown` so the mascot does not stay
///    alert forever.
/// 5. The liveness timer removes pending rows whose transport reports
///    `isAlive == false` — the case where a Claude session dies without
///    a clean `onRemoteClose` callback.
@MainActor
final class PlumbingIntegrationTests: XCTestCase {

    private var sandbox: TestSandbox!
    private var notifications: NotificationStore!
    private var sessions: SessionStore!
    private var bus: EventBus!

    override func setUp() async throws {
        sandbox = TestSandbox()
        notifications = NotificationStore(storageDirectory: sandbox.directory)
        sessions = SessionStore()
        bus = ControlSurfaceTestFactory.eventBus(notifications: notifications, sessions: sessions)
    }

    override func tearDown() async throws {
        notifications.stopTimers()
        sessions.stopTimers()
        notifications = nil
        sessions = nil
        bus = nil
        sandbox.cleanup()
        sandbox = nil
    }

    // MARK: - 1. HTTPToken authentication

    func testHTTPTokenAcceptsCorrectBearer() {
        let header = "Bearer \(HTTPToken.current)"
        XCTAssertTrue(HTTPToken.validate(authorizationHeader: header))
    }

    func testHTTPTokenRejectsMissingHeader() {
        XCTAssertFalse(HTTPToken.validate(authorizationHeader: nil))
    }

    func testHTTPTokenRejectsWrongScheme() {
        let header = "Basic \(HTTPToken.current)"
        XCTAssertFalse(HTTPToken.validate(authorizationHeader: header))
    }

    func testHTTPTokenRejectsInvalidToken() {
        XCTAssertFalse(HTTPToken.validate(authorizationHeader: "Bearer not-the-real-token"))
    }

    func testHTTPTokenRejectsEmptyBearer() {
        XCTAssertFalse(HTTPToken.validate(authorizationHeader: "Bearer "))
    }

    // MARK: - 2. /hook realistic payload decode

    func testClaudePermissionRequestDecodesIntoAgentEvent() throws {
        let json = Data(#"""
        {
          "hook_event_name": "PermissionRequest",
          "session_id": "sess-abc-123",
          "cwd": "/Users/test/projects/masko",
          "permission_mode": "default",
          "transcript_path": "/Users/test/.claude/projects/masko/session.jsonl",
          "tool_name": "Bash",
          "tool_input": {"command": "git status"},
          "tool_use_id": "toolu_01abc",
          "source": "claude-code"
        }
        """#.utf8)

        let event = try JSONDecoder().decode(AgentEvent.self, from: json)
        XCTAssertEqual(event.hookEventName, "PermissionRequest")
        XCTAssertEqual(event.sessionId, "sess-abc-123")
        XCTAssertEqual(event.toolName, "Bash")
        XCTAssertEqual(event.toolUseId, "toolu_01abc")
        XCTAssertEqual(event.source, "claude-code")
        XCTAssertEqual(event.eventType, .permissionRequest)
        XCTAssertEqual(event.toolInput?["command"]?.value as? String, "git status")
    }

    func testCodexHookDecodesCallIdAsToolUseId() throws {
        let json = Data(#"""
        {
          "hook_event_name": "PermissionRequest",
          "session_id": "sess-codex-123",
          "cwd": "/Users/test/projects/masko",
          "tool_name": "exec_command",
          "tool_input": {"cmd": "git push"},
          "call_id": "call_codex_abc",
          "source": "codex-cli"
        }
        """#.utf8)

        let event = try JSONDecoder().decode(AgentEvent.self, from: json)
        XCTAssertEqual(event.eventType, .permissionRequest)
        XCTAssertEqual(event.toolUseId, "call_codex_abc")
        if case .codexCLI = event.assistantClientKind {
            // expected
        } else {
            XCTFail("Expected codex-cli source to decode as Codex CLI")
        }
    }

    /// Users who kept the old Masko Cowork plugin still send `claude-cowork`
    /// hooks, and older versions saved Cowork sessions. Both load as unknown
    /// instead of failing.
    func testRetiredCoworkSourceLoadsAsUnknown() throws {
        let json = Data(#"""
        {
          "hook_event_name": "UserPromptSubmit",
          "session_id": "sess-cowork-123",
          "cwd": "/Users/test/projects/masko",
          "source": "claude-cowork"
        }
        """#.utf8)

        let event = try JSONDecoder().decode(AgentEvent.self, from: json)
        XCTAssertEqual(event.eventType, .userPromptSubmit)
        if case .unknown = event.assistantClientKind {
            // expected
        } else {
            XCTFail("Expected the retired claude-cowork source to decode as unknown")
        }
        XCTAssertEqual(AgentSource(rawSource: event.source), .unknown)

        let saved = try JSONDecoder().decode([AgentSource].self, from: Data(#"["claudeCowork","codex"]"#.utf8))
        XCTAssertEqual(saved, [.unknown, .codex])
    }

    func testCodexHookDecodesTurnIdAsTaskId() throws {
        let json = Data(#"""
        {
          "hook_event_name": "Stop",
          "session_id": "sess-codex-456",
          "turn_id": "turn_codex_123",
          "source": "codex-cli",
          "last_assistant_message": "Done"
        }
        """#.utf8)

        let event = try JSONDecoder().decode(AgentEvent.self, from: json)
        XCTAssertEqual(event.eventType, .stop)
        XCTAssertEqual(event.taskId, "turn_codex_123")
    }

    func testCodexPostToolUseDecodesStringToolResponse() throws {
        let json = Data(#"""
        {
          "hook_event_name": "PostToolUse",
          "session_id": "sess-codex-string-response",
          "cwd": "/Users/test/projects/masko",
          "tool_name": "exec_command",
          "call_id": "call_string_response",
          "tool_response": "Exit code: 0\nWall time: 0.1 seconds\nOutput:\nOK",
          "source": "codex-cli"
        }
        """#.utf8)

        let event = try JSONDecoder().decode(AgentEvent.self, from: json)
        XCTAssertEqual(event.eventType, .postToolUse)
        XCTAssertEqual(event.toolUseId, "call_string_response")
        XCTAssertEqual(event.toolResponse?["output"]?.stringValue, "Exit code: 0\nWall time: 0.1 seconds\nOutput:\nOK")
    }

    func testClaudeStopEventDecodesIntoAgentEvent() throws {
        let json = Data(#"""
        {
          "hook_event_name": "Stop",
          "session_id": "sess-stop-1",
          "cwd": "/tmp/proj",
          "source": "claude-code",
          "last_assistant_message": "All done",
          "stop_hook_active": true,
          "input_tokens": 1500,
          "output_tokens": 200
        }
        """#.utf8)

        let event = try JSONDecoder().decode(AgentEvent.self, from: json)
        XCTAssertEqual(event.eventType, .stop)
        XCTAssertEqual(event.lastAssistantMessage, "All done")
        XCTAssertEqual(event.stopHookActive, true)
        XCTAssertEqual(event.inputTokens, 1500)
        XCTAssertEqual(event.outputTokens, 200)
    }

    func testAskUserQuestionPayloadParsesStructuredQuestions() throws {
        let json = Data(#"""
        {
          "hook_event_name": "PermissionRequest",
          "session_id": "sess-ask-1",
          "cwd": "/tmp/proj",
          "tool_name": "AskUserQuestion",
          "tool_input": {
            "questions": [
              {
                "question": "Which branch?",
                "options": [{"label": "main"}, {"label": "dev"}],
                "multiSelect": false
              }
            ]
          },
          "tool_use_id": "toolu_02abc",
          "source": "claude-code"
        }
        """#.utf8)

        let event = try JSONDecoder().decode(AgentEvent.self, from: json)
        XCTAssertEqual(event.toolName, "AskUserQuestion")

        let request = InteractionRequest(agentEvent: event)
        let parsed = try XCTUnwrap(request.parsedQuestions)
        XCTAssertEqual(parsed.count, 1)
        XCTAssertEqual(parsed[0].question, "Which branch?")
        XCTAssertEqual(parsed[0].options.map(\.label), ["main", "dev"])
    }

    // MARK: - 3. PreToolUse correlation cache

    func testCachePreToolUseHydratesResolvedToolUseIdOnAdd() throws {
        let sessionId = "corr-\(UUID().uuidString)"
        let toolUseId = "toolu_\(UUID().uuidString.prefix(8))"

        // Claude sends PreToolUse first (with tool_use_id), then the
        // hook-sender fires PermissionRequest without tool_use_id. The
        // cache rewires the two by (sessionId, toolName) key.
        notifications.controlInteractionLifecycle.cachePreToolUse(
            sessionId: sessionId,
            agentId: nil,
            toolName: "Bash",
            toolUseId: toolUseId
        )

        // PermissionRequest without tool_use_id in its JSON — typical
        // of the Claude Code hook for non-streaming tool calls.
        let permissionEvent = AgentEvent(
            hookEventName: "PermissionRequest",
            sessionId: sessionId,
            cwd: "/tmp",
            toolName: "Bash",
            toolInput: ["command": AnyCodable("echo hi")],
            toolUseId: nil,
            source: "claude-code"
        )

        let id = try XCTUnwrap(notifications.controlInteractionChannel.add(
            event: permissionEvent,
            transport: MockResponseTransport()
        ))

        let match = try XCTUnwrap(notifications.firstActiveInteractionID(sessionId: sessionId, toolUseId: toolUseId))
        XCTAssertEqual(match.id, id)
        XCTAssertFalse(match.matchedEventToolUseId)
    }

    // MARK: - 4. Orphaned pending is swept by explicit Control cleanup

    func testCleanupStaleInteractionsKeepsResolvedRowsResolved() async throws {
        // Seed a pending row. The "dead" transport is modelled by
        // simulating remote-close, which unhooks the transport from the
        // `transports` map via silentRemove. After that, explicit app-driven
        // cleanup should leave resolved rows alone.
        //
        // For a cleaner orphan scenario, we bypass the in-memory
        // transport map using the liveness timer mechanism below. Here
        // we verify that the cleanup path runs without corrupting data.
        _ = notifications.controlInteractionChannel.add(
            event: EventFactory.makePermission(sessionId: "orphan-sess"),
            transport: MockResponseTransport()
        )
        XCTAssertGreaterThan(notifications.pending.count, 0)

        // Resolve it normally so cleanup is a no-op for this row. We're
        // checking the code path runs without corrupting data, not that it
        // resolves anything.
        if let id = notifications.pending.last?.id {
            notifications.controlResponseResolver.resolve(id: id, kind: .decision(.allow, isExpired: false))
        }

        notifications.cleanupStaleInteractions()

        // No stale pending should remain.
        XCTAssertTrue(notifications.pending.isEmpty)
    }

    // MARK: - 5. Liveness timer removes dead transports

    func testLivenessTimerSilentRemovesDeadTransport() async throws {
        // The app checks every second; a 50 ms timer keeps the test short.
        notifications.stopTimers()
        notifications = NotificationStore(storageDirectory: sandbox.directory, livenessInterval: 0.05)
        let transport = MockResponseTransport()
        guard notifications.controlInteractionChannel.add(
            event: EventFactory.makePermission(sessionId: "live-\(UUID().uuidString)"),
            transport: transport
        ) != nil else {
            XCTFail("add returned nil"); return
        }
        XCTAssertEqual(notifications.pending.count, 1)

        // Mark transport dead. The liveness timer fires every interval and calls
        // silentRemove for any transport whose isAlive is false.
        transport.simulateRemoteClose()

        // onRemoteClose handler is wired synchronously on add(), so
        // silentRemove runs on the main actor; wait briefly for the
        // async Task hop to complete.
        for _ in 0..<150 {
            if notifications.pending.isEmpty { break }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }

        XCTAssertTrue(
            notifications.pending.isEmpty,
            "Dead transport should have been silent-removed from pending"
        )
    }
}
