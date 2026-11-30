import Foundation
import Testing
@testable import masko

/// Additional dedup coverage for ``CodexSource``.
///
/// ``CodexSourceHookDedupTests`` (XCTest) already verifies the primary
/// suppression paths: JSONL events with matching taskId or toolUseId are
/// dropped when a hook for the same turn has already been served.
///
/// This file covers the cases that fall outside that scope:
///
/// - **Cross-ID isolation**: different toolUseIds must never suppress each other.
/// - **Session-level lifecycle suppression**: once a hook is active for a
///   session, lifecycle JSONL records without a stable id (toolUseId/taskId)
///   are treated as redundant fallback noise and suppressed.
/// - **Compact lifecycle recovery**: matching hook compact events suppress
///   JSONL duplicates, but JSONL PostCompact can still clear compacting when
///   the hook path missed the exit event.
/// - **No-sessionId bypass**: events without a sessionId are excluded from
///   every dedup path (dedupKey guards return nil) and are never suppressed.
/// - **TTL expiry** (disabled): the 5-minute sweep needs time injection to
///   test deterministically. Marked @Test(.disabled) to capture the intent
///   without a fragile sleep-based assertion.
@MainActor
struct CodexSourceDedupTests {

    // MARK: - Setup helper

    private func makeFixture() -> (
        source: CodexSource,
        bus: EventBus,
        sessions: SessionStore,
        notifications: NotificationStore,
        sandbox: TestSandbox
    ) {
        let sandbox = TestSandbox(label: "CodexSourceDedup")
        let notifications = NotificationStore(storageDirectory: sandbox.directory)
        let sessions = SessionStore()
        let bus = ControlSurfaceTestFactory.eventBus(notifications: notifications, sessions: sessions)
        let source = CodexSource()
        let app = AgentSystemApp(spec: .codex)
        let context = AppRuntimeContext(
            mascot: MascotContext(),
            interactions: .noop,
            haptics: .noop,
            agent: AgentContext(
                sessions: AgentSessionsContext(record: { [weak sessions] event in
                    sessions?.recordSessionEvent(event)
                }),
                tokens: .noop,
                permissions: .noop,
                lifecycle: .noop
            )
        )
        source.onEvent = { event in
            app.handle(event: event, context: context)
        }
        return (source, bus, sessions, notifications, sandbox)
    }

    // MARK: - 1. Different toolUseIds are never cross-suppressed

    @Test func differentToolUseIdsAreNotCrossSuppressed() {
        let (source, bus, sessions, _, sandbox) = makeFixture()
        defer { sandbox.cleanup() }
        _ = bus

        let sessionId = "cross-suppress-\(UUID().uuidString)"

        // Hook event for tool call A.
        let hookA = AgentEvent(
            hookEventName: HookEventType.preToolUse.rawValue,
            sessionId: sessionId,
            cwd: "/tmp",
            toolName: "exec_command",
            toolInput: ["cmd": AnyCodable("echo a")],
            toolUseId: "call-A",
            source: "codex-cli"
        )
        source.handleHookEvent(hookA)
        let countAfterHook = sessions.sessions.first(where: { $0.id == sessionId })?.eventCount ?? 0

        // JSONL event for a DIFFERENT tool call (call-B) from the same session.
        // The dedup key is (hookEventName|sessionId|toolUseId), so "call-B" must
        // NOT match "call-A" — this event must pass through.
        let jsonlB = AgentEvent(
            hookEventName: HookEventType.preToolUse.rawValue,
            sessionId: sessionId,
            cwd: "/tmp",
            toolName: "exec_command",
            toolInput: ["cmd": AnyCodable("echo b")],
            toolUseId: "call-B",
            source: "codex-cli"
        )
        source.routeFromJSONL(jsonlB)

        let countAfterJSONL = sessions.sessions.first(where: { $0.id == sessionId })?.eventCount ?? 0
        #expect(
            countAfterJSONL == countAfterHook + 1,
            "JSONL event with a different toolUseId must not be suppressed by a prior hook"
        )
    }

    // MARK: - 2. Lifecycle suppression via session-level hook record

    @Test func lifecycleJSONLStartEventIsSuppressedWhenSessionHasHookActivity() {
        let (source, bus, sessions, _, sandbox) = makeFixture()
        defer { sandbox.cleanup() }
        _ = bus

        let sessionId = "session-hook-active-\(UUID().uuidString)"

        // Hook session-start: no toolUseId, no taskId.
        // recordHookKey() stores sessionId in hookServedSessions regardless
        // of whether a stable per-event key exists.
        let hookStart = AgentEvent(
            hookEventName: HookEventType.sessionStart.rawValue,
            sessionId: sessionId,
            cwd: "/tmp",
            source: "codex-cli"
        )
        source.handleHookEvent(hookStart)
        let countAfterHook = sessions.sessions.first(where: { $0.id == sessionId })?.eventCount ?? 0

        // JSONL start event — same session, no toolUseId, no taskId.
        // isServedByHook() hits the hookServedSessions branch and returns
        // true for redundant start/prompt lifecycle records.
        let jsonlStart = AgentEvent(
            hookEventName: HookEventType.sessionStart.rawValue,
            sessionId: sessionId,
            cwd: "/tmp",
            source: "codex-cli"
        )
        source.routeFromJSONL(jsonlStart)

        let countAfterJSONL = sessions.sessions.first(where: { $0.id == sessionId })?.eventCount ?? 0
        #expect(
            countAfterJSONL == countAfterHook,
            "Lifecycle JSONL event must be suppressed when hooks are active for the session"
        )
    }

    @Test func jsonlStopPassesThroughWhenHookStopWasMissed() {
        let (source, bus, sessions, _, sandbox) = makeFixture()
        defer { sandbox.cleanup() }
        _ = bus

        let sessionId = "missed-stop-\(UUID().uuidString)"

        source.handleHookEvent(AgentEvent(
            hookEventName: HookEventType.sessionStart.rawValue,
            sessionId: sessionId,
            cwd: "/tmp",
            source: "codex-cli"
        ))

        let countAfterHook = sessions.sessions.first(where: { $0.id == sessionId })?.eventCount ?? 0
        let jsonlStop = AgentEvent(
            hookEventName: HookEventType.stop.rawValue,
            sessionId: sessionId,
            cwd: "/tmp",
            source: "codex-cli",
            lastAssistantMessage: "Done"
        )
        source.routeFromJSONL(jsonlStop)

        let sessionAfterJSONL = sessions.sessions.first(where: { $0.id == sessionId })
        #expect(sessionAfterJSONL?.eventCount == countAfterHook + 1)
        #expect(sessionAfterJSONL?.phase == .idle)
    }

    @Test func jsonlStopIsSuppressedAfterMatchingHookStop() {
        let (source, bus, sessions, _, sandbox) = makeFixture()
        defer { sandbox.cleanup() }
        _ = bus

        let sessionId = "matched-stop-\(UUID().uuidString)"

        source.handleHookEvent(AgentEvent(
            hookEventName: HookEventType.sessionStart.rawValue,
            sessionId: sessionId,
            cwd: "/tmp",
            source: "codex-cli"
        ))
        source.handleHookEvent(AgentEvent(
            hookEventName: HookEventType.stop.rawValue,
            sessionId: sessionId,
            cwd: "/tmp",
            source: "codex-cli",
            lastAssistantMessage: "Done"
        ))

        let countAfterHooks = sessions.sessions.first(where: { $0.id == sessionId })?.eventCount ?? 0
        source.routeFromJSONL(AgentEvent(
            hookEventName: HookEventType.stop.rawValue,
            sessionId: sessionId,
            cwd: "/tmp",
            source: "codex-cli",
            lastAssistantMessage: "Done"
        ))

        #expect(sessions.sessions.first(where: { $0.id == sessionId })?.eventCount == countAfterHooks)
    }

    @Test func priorTurnHookStopDoesNotSuppressNextTurnJSONLStop() {
        let (source, bus, sessions, _, sandbox) = makeFixture()
        defer { sandbox.cleanup() }
        _ = bus

        let sessionId = "consecutive-turns-\(UUID().uuidString)"
        source.handleHookEvent(AgentEvent(
            hookEventName: HookEventType.stop.rawValue,
            sessionId: sessionId,
            cwd: "/tmp",
            source: "codex-cli",
            lastAssistantMessage: "Done",
            taskId: "turn-one"
        ))
        source.handleHookEvent(AgentEvent(
            hookEventName: HookEventType.userPromptSubmit.rawValue,
            sessionId: sessionId,
            cwd: "/tmp",
            source: "codex-cli",
            taskId: "turn-two"
        ))
        #expect(sessions.sessions.first(where: { $0.id == sessionId })?.phase == .running)

        source.routeFromJSONL(AgentEvent(
            hookEventName: HookEventType.stop.rawValue,
            sessionId: sessionId,
            cwd: "/tmp",
            source: "codex-cli",
            reason: "completed",
            lastAssistantMessage: "Done",
            taskId: "turn-two"
        ))

        #expect(
            sessions.sessions.first(where: { $0.id == sessionId })?.phase == .idle,
            "A previous turn's hook Stop must not hide the current turn's JSONL completion"
        )
    }

    // MARK: - 2b. Compact lifecycle dedup and recovery

    @Test func jsonlPostCompactIsSuppressedAfterMatchingPostCompactHook() {
        let (source, bus, sessions, _, sandbox) = makeFixture()
        defer { sandbox.cleanup() }
        _ = bus

        let sessionId = "compact-dedup-\(UUID().uuidString)"

        source.handleHookEvent(AgentEvent(
            hookEventName: HookEventType.preCompact.rawValue,
            sessionId: sessionId,
            cwd: "/tmp",
            source: "codex-cli"
        ))
        source.handleHookEvent(AgentEvent(
            hookEventName: HookEventType.postCompact.rawValue,
            sessionId: sessionId,
            cwd: "/tmp",
            source: "codex-cli"
        ))

        let countAfterHooks = sessions.sessions.first(where: { $0.id == sessionId })?.eventCount ?? 0
        let phaseAfterHooks = sessions.sessions.first(where: { $0.id == sessionId })?.phase

        let jsonlCompacted = AgentEvent(
            hookEventName: HookEventType.postCompact.rawValue,
            sessionId: sessionId,
            cwd: "/tmp",
            source: "codex-cli",
            reason: "context_compacted"
        )
        source.routeFromJSONL(jsonlCompacted)

        let sessionAfterJSONL = sessions.sessions.first(where: { $0.id == sessionId })
        #expect(countAfterHooks == 2)
        #expect(phaseAfterHooks == .running)
        #expect(
            sessionAfterJSONL?.eventCount == countAfterHooks,
            "JSONL PostCompact must be suppressed after a matching PostCompact hook"
        )
        #expect(sessionAfterJSONL?.phase == .running)
    }

    @Test func jsonlPostCompactClearsCompactingWhenPostCompactHookIsMissing() {
        let (source, bus, sessions, _, sandbox) = makeFixture()
        defer { sandbox.cleanup() }
        _ = bus

        let sessionId = "compact-recovery-\(UUID().uuidString)"

        source.handleHookEvent(AgentEvent(
            hookEventName: HookEventType.preCompact.rawValue,
            sessionId: sessionId,
            cwd: "/tmp",
            source: "codex-cli"
        ))

        let sessionAfterPreCompact = sessions.sessions.first(where: { $0.id == sessionId })
        #expect(sessionAfterPreCompact?.eventCount == 1)
        #expect(sessionAfterPreCompact?.phase == .compacting)

        let jsonlCompacted = AgentEvent(
            hookEventName: HookEventType.postCompact.rawValue,
            sessionId: sessionId,
            cwd: "/tmp",
            source: "codex-cli",
            reason: "context_compacted"
        )
        source.routeFromJSONL(jsonlCompacted)

        let sessionAfterRecovery = sessions.sessions.first(where: { $0.id == sessionId })
        #expect(
            sessionAfterRecovery?.eventCount == 2,
            "JSONL PostCompact must pass through when it is the only compact exit signal"
        )
        #expect(sessionAfterRecovery?.phase == .running)
        #expect(!sessions.activeSessions.contains { $0.phase == .compacting })
    }

    // MARK: - 2c. Interrupt JSONL Stop bypasses hook-served session dedup
    //
    // Codex never fires a Stop hook on user interrupt (Escape key); the only
    // signal is the JSONL `turn_aborted` line, which CodexEventMapper maps to
    // a Stop event with reason="interrupted". Without a bypass, the lifecycle
    // dedup above would silently drop this event and the mascot would stay in
    // "working" state forever. This test guards the bypass at
    // CodexSource.isServedByHook.

    @Test func interruptJSONLStopBypassesDedupEvenWhenSessionHasHookActivity() {
        let (source, bus, sessions, _, sandbox) = makeFixture()
        defer { sandbox.cleanup() }
        _ = bus

        let sessionId = "session-interrupt-\(UUID().uuidString)"

        // Hook session-start primes hookServedSessions[sessionId] so the
        // lifecycle suppression branch in isServedByHook() is in scope.
        let hookStart = AgentEvent(
            hookEventName: HookEventType.sessionStart.rawValue,
            sessionId: sessionId,
            cwd: "/tmp",
            source: "codex-cli"
        )
        source.handleHookEvent(hookStart)
        let countAfterHook = sessions.sessions.first(where: { $0.id == sessionId })?.eventCount ?? 0

        // JSONL Stop with reason="interrupted" must pass through.
        let interruptStop = AgentEvent(
            hookEventName: HookEventType.stop.rawValue,
            sessionId: sessionId,
            cwd: "/tmp",
            source: "codex-cli",
            reason: "interrupted"
        )
        source.routeFromJSONL(interruptStop)

        let countAfterInterrupt = sessions.sessions.first(where: { $0.id == sessionId })?.eventCount ?? 0
        #expect(
            countAfterInterrupt == countAfterHook + 1,
            "Stop with reason=interrupted must bypass hook-served dedup so app session memory sees the interrupt"
        )
    }

    @Test func interruptJSONLStopClearsCompactingAfterPreCompactHook() {
        let (source, bus, sessions, _, sandbox) = makeFixture()
        defer { sandbox.cleanup() }
        _ = bus

        let sessionId = "compact-interrupt-\(UUID().uuidString)"

        source.handleHookEvent(AgentEvent(
            hookEventName: HookEventType.preCompact.rawValue,
            sessionId: sessionId,
            cwd: "/tmp",
            source: "codex-cli"
        ))

        let sessionAfterPreCompact = sessions.sessions.first(where: { $0.id == sessionId })
        #expect(sessionAfterPreCompact?.phase == .compacting)

        let interruptStop = AgentEvent(
            hookEventName: HookEventType.stop.rawValue,
            sessionId: sessionId,
            cwd: "/tmp",
            source: "codex-cli",
            reason: "interrupted"
        )
        source.routeFromJSONL(interruptStop)

        let sessionAfterInterrupt = sessions.sessions.first(where: { $0.id == sessionId })
        #expect(
            sessionAfterInterrupt?.eventCount == 2,
            "Interrupted JSONL Stop must pass through to recover a compacting session"
        )
        #expect(sessionAfterInterrupt?.phase == .idle)
        #expect(!sessions.activeSessions.contains { $0.phase == .compacting })
    }

    // MARK: - 3. Events without a sessionId bypass all dedup paths

    @Test func eventsWithoutSessionIdAreNeverSuppressed() {
        let (source, bus, _, _, sandbox) = makeFixture()
        defer { sandbox.cleanup() }
        _ = bus
        var routedEvents: [AgentEvent] = []
        source.onEvent = { event in
            routedEvents.append(event)
        }

        // Prime the dedup table with a hook event from "some-session".
        let hookEvent = AgentEvent(
            hookEventName: HookEventType.preToolUse.rawValue,
            sessionId: "some-session",
            cwd: "/tmp",
            toolName: "exec_command",
            toolInput: ["cmd": AnyCodable("pwd")],
            toolUseId: "call-Z",
            source: "codex-cli"
        )
        source.handleHookEvent(hookEvent)

        // JSONL notification with NO sessionId — dedupKey() returns nil because
        // its guard `guard let sessionId = event.sessionId` fails.
        // The session-level branch also fails the same guard.
        // Result: isServedByHook returns false → event passes through.
        let noSessionEvent = AgentEvent(
            hookEventName: "Notification",
            sessionId: nil,   // ← explicitly no session
            cwd: "/tmp",
            message: "Build finished",
            notificationType: "idle_prompt",
            source: "codex-cli"
        )
        source.routeFromJSONL(noSessionEvent)

        #expect(
            routedEvents.contains { $0.id == noSessionEvent.id },
            "Events without a sessionId must bypass dedup and reach the app"
        )
    }

    // MARK: - 4. TTL expiry (disabled — needs time injection)

    @Test(.disabled("Requires date injection into CodexSource to fast-forward past hookDedupTTL (5 min) without using sleep"))
    func eventsAfterTTLExpiryAreNotSuppressed() {
        // Intent: set hookServedKeys[key] to Date() - 301 seconds (just past the
        // 300-second TTL) and confirm that a subsequent JSONL event with the same
        // key is no longer suppressed.
        //
        // Currently untestable because hookServedKeys is private and CodexSource
        // constructs Date() directly in sweepExpiredKeys(). To enable this test:
        //   1. Inject a DateProvider (or Clock) into CodexSource.
        //   2. Override it in tests to return a date 6 minutes in the future.
        //   3. Call sweepExpiredKeys() (or any method that triggers a sweep) to
        //      clear the expired entry.
        //   4. Assert that routeFromJSONL passes through.
    }
}
