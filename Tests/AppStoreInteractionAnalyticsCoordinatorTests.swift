import XCTest
@testable import masko

@MainActor
final class AppStoreInteractionAnalyticsCoordinatorTests: XCTestCase {

    func testInteractionTracksPermissionShown() {
        let interactionObserver = FakeInteractionAnalyticsObserver()
        let resolutionObserver = FakeInteractionResolutionAnalyticsObserver()
        var tracked: [TrackedAnalyticsEvent] = []
        let coordinator = AppStoreInteractionAnalyticsCoordinator(
            interactionObserver: interactionObserver,
            resolutionObserver: resolutionObserver,
            track: { event, properties in
                tracked.append(TrackedAnalyticsEvent(event: event, properties: properties))
            }
        )
        let event = EventFactory.makePermission(sourceId: "codex", toolName: "Bash")

        coordinator.install()
        interactionObserver.onInteraction?(
            testInteraction(sourceId: "codex", event: event, transport: MockResponseTransport())
        )

        XCTAssertEqual(tracked.map(\.event), [.permissionShown])
        XCTAssertEqual(tracked[0].string("tool_name"), "Bash")
        XCTAssertEqual(tracked[0].string("assistant"), "Codex")
        XCTAssertEqual(tracked[0].string("source_id"), "codex")
        XCTAssertEqual(tracked[0].string("interaction_id"), event.id.uuidString)
    }

    func testShownSendsMCPToolsAsMCP() {
        let interactionObserver = FakeInteractionAnalyticsObserver()
        var tracked: [TrackedAnalyticsEvent] = []
        let coordinator = AppStoreInteractionAnalyticsCoordinator(
            interactionObserver: interactionObserver,
            resolutionObserver: FakeInteractionResolutionAnalyticsObserver(),
            track: { event, properties in
                tracked.append(TrackedAnalyticsEvent(event: event, properties: properties))
            }
        )
        let event = EventFactory.makePermission(toolName: "mcp__acme-corp__create_ticket")

        coordinator.install()
        interactionObserver.onInteraction?(
            testInteraction(event: event, transport: MockResponseTransport())
        )

        XCTAssertEqual(tracked[0].string("tool_name"), "mcp")
        XCTAssertFalse(tracked[0].containsValue("acme"))
    }

    func testResolutionTracksTerminalOutcomes() {
        let interactionObserver = FakeInteractionAnalyticsObserver()
        let resolutionObserver = FakeInteractionResolutionAnalyticsObserver()
        var tracked: [TrackedAnalyticsEvent] = []
        let now = Date()
        let coordinator = AppStoreInteractionAnalyticsCoordinator(
            interactionObserver: interactionObserver,
            resolutionObserver: resolutionObserver,
            now: { now.addingTimeInterval(2) },
            track: { event, properties in
                tracked.append(TrackedAnalyticsEvent(event: event, properties: properties))
            }
        )
        let event = EventFactory.makePermission(toolName: "Read")
        let resolution = InteractionResolution(
            requestId: event.id,
            toolName: event.toolName,
            assistantDisplayName: event.assistantDisplayName,
            receivedAt: event.receivedAt
        )

        coordinator.install()
        resolutionObserver.emit(resolution: resolution, outcome: .allowed)
        resolutionObserver.emit(resolution: resolution, outcome: .denied)
        resolutionObserver.emit(resolution: resolution, outcome: .expired)

        XCTAssertEqual(tracked.map(\.event), [
            .permissionApproved,
            .permissionDenied,
            .permissionTimeout,
        ])
        XCTAssertEqual(tracked[0].string("tool_name"), "Read")
        XCTAssertEqual(tracked[0].string("assistant"), "Claude Code")
        XCTAssertGreaterThanOrEqual(tracked[0].int("latency_ms") ?? -1, 0)
        XCTAssertEqual(tracked.map { $0.string("interaction_id") }, Array(repeating: event.id.uuidString, count: 3))
        // No origin or ending was reported: nothing is guessed.
        XCTAssertNil(tracked[0].string("surface"))
        XCTAssertNil(tracked[0].string("response"))
        XCTAssertEqual(tracked[2].string("reason"), "expired")
    }

    func testResolutionIgnoresUnknownAndPendingOutcomes() {
        let interactionObserver = FakeInteractionAnalyticsObserver()
        let resolutionObserver = FakeInteractionResolutionAnalyticsObserver()
        var tracked: [TrackedAnalyticsEvent] = []
        let coordinator = AppStoreInteractionAnalyticsCoordinator(
            interactionObserver: interactionObserver,
            resolutionObserver: resolutionObserver,
            track: { event, properties in
                tracked.append(TrackedAnalyticsEvent(event: event, properties: properties))
            }
        )
        let event = EventFactory.makePermission()
        let resolution = InteractionResolution(
            requestId: event.id,
            toolName: event.toolName,
            assistantDisplayName: event.assistantDisplayName,
            receivedAt: event.receivedAt
        )

        coordinator.install()
        resolutionObserver.emit(resolution: resolution, outcome: .unknown)
        resolutionObserver.emit(resolution: resolution, outcome: .pending)

        XCTAssertTrue(tracked.isEmpty)
    }

    func testStopClearsHandlers() {
        let interactionObserver = FakeInteractionAnalyticsObserver()
        let resolutionObserver = FakeInteractionResolutionAnalyticsObserver()
        let coordinator = AppStoreInteractionAnalyticsCoordinator(
            interactionObserver: interactionObserver,
            resolutionObserver: resolutionObserver,
            track: { _, _ in }
        )

        coordinator.install()
        XCTAssertNotNil(interactionObserver.onInteraction)
        XCTAssertEqual(resolutionObserver.handlers.count, 1)

        coordinator.stop()

        XCTAssertNil(interactionObserver.onInteraction)
        XCTAssertTrue(resolutionObserver.handlers.isEmpty)
    }
}

// MARK: - Answers through the real resolution path

@MainActor
final class PermissionAnswerAnalyticsTests: XCTestCase {
    private var sandbox: TestSandbox!
    private var notifications: NotificationStore!
    private var surface: ControlInteractionSurface!
    private var coordinator: AppStoreInteractionAnalyticsCoordinator!
    private var tracked: [TrackedAnalyticsEvent] = []

    override func setUp() {
        super.setUp()
        sandbox = TestSandbox()
        notifications = NotificationStore(storageDirectory: sandbox.directory)
        surface = ControlSurfaceTestFactory.interactionSurface(for: notifications)
        tracked = []
        coordinator = AppStoreInteractionAnalyticsCoordinator(
            interactionObserver: FakeInteractionAnalyticsObserver(),
            resolutionObserver: surface,
            track: { [weak self] event, properties in
                self?.tracked.append(TrackedAnalyticsEvent(event: event, properties: properties))
            }
        )
        coordinator.install()
    }

    override func tearDown() {
        coordinator.stop()
        notifications.stopTimers()
        sandbox.cleanup()
        coordinator = nil
        surface = nil
        notifications = nil
        sandbox = nil
        super.tearDown()
    }

    func testAllowFromCollapsedPillReportsOriginAndAllowOnce() throws {
        let (cardId, request) = try add(toolName: "Bash")

        ControlResponseOrigin.answer(from: .collapsedPill) {
            surface.decide(interactionId: cardId, .allow)
        }

        XCTAssertEqual(tracked.map(\.event), [.permissionApproved])
        let approved = tracked[0]
        XCTAssertEqual(approved.string("interaction_id"), request.id.uuidString)
        XCTAssertEqual(approved.string("surface"), "collapsed_pill")
        XCTAssertEqual(approved.string("input"), "click")
        XCTAssertEqual(approved.bool("bulk"), false)
        XCTAssertEqual(approved.string("response"), "allow_once")
        XCTAssertEqual(approved.string("tool_name"), "Bash")
        XCTAssertNil(ControlResponseOrigin.current)
    }

    func testDenyByShortcutReportsShortcutInput() throws {
        let (cardId, _) = try add(toolName: "Bash")

        ControlResponseOrigin.byShortcut {
            ControlResponseOrigin.answer(from: .mascotCard) {
                surface.decide(interactionId: cardId, .deny)
            }
        }

        XCTAssertEqual(tracked.map(\.event), [.permissionDenied])
        XCTAssertEqual(tracked[0].string("surface"), "mascot_card")
        XCTAssertEqual(tracked[0].string("input"), "shortcut")
        XCTAssertEqual(tracked[0].string("response"), "deny")
    }

    func testAllowAllMarksEveryAnswerBulk() throws {
        _ = try add(toolName: "Bash")
        _ = try add(toolName: "Read")

        ControlResponseOrigin.answer(from: .mascotCard, bulk: true) {
            surface.resolveAll(decision: .allow)
        }

        XCTAssertEqual(tracked.map(\.event), [.permissionApproved, .permissionApproved])
        XCTAssertEqual(tracked.map { $0.bool("bulk") }, [true, true])
        XCTAssertEqual(Set(tracked.compactMap { $0.string("interaction_id") }).count, 2)
    }

    func testAlwaysAllowSendsRuleKeysNeverTheRule() throws {
        let (cardId, _) = try add(toolName: "Bash")
        let suggestion = PermissionSuggestion(
            type: "addRules",
            destination: "localSettings",
            behavior: "allow",
            rules: [["toolName": "Bash", "ruleContent": "deploy --secret-project"]],
            mode: nil
        )

        ControlResponseOrigin.answer(from: .expandedCard) {
            surface.allowWithPermissions(interactionId: cardId, [suggestion])
        }

        XCTAssertEqual(tracked[0].string("response"), "always_allow")
        XCTAssertEqual(tracked[0].string("rule_type"), "add_rules")
        XCTAssertEqual(tracked[0].string("destination"), "local_settings")
        XCTAssertEqual(tracked[0].string("surface"), "expanded_card")
        XCTAssertFalse(tracked[0].containsValue("secret-project"))
    }

    func testPlanAnswersNameTheirResponse() throws {
        let (autoId, _) = try add(toolName: "ExitPlanMode")
        let (manualId, _) = try add(toolName: "ExitPlanMode")
        let (feedbackId, _) = try add(toolName: "ExitPlanMode")
        let autoAccept = PermissionSuggestion(
            type: "setMode",
            destination: "session",
            behavior: nil,
            rules: nil,
            mode: "acceptEdits"
        )

        ControlResponseOrigin.answer(from: .mascotCard) {
            surface.allowWithPermissions(interactionId: autoId, [autoAccept])
            surface.decide(interactionId: manualId, .allow)
            surface.submitFeedback(interactionId: feedbackId, "Rename the private launch plan")
        }

        XCTAssertEqual(tracked.compactMap { $0.string("response") }, [
            "plan_auto_accept", "plan_manual", "plan_feedback",
        ])
        XCTAssertFalse(tracked.contains { $0.containsValue("private launch") })
    }

    func testQuestionAnswersCountOtherAndSkipIsSkipped() throws {
        let (answerId, _) = try add(toolName: "AskUserQuestion", toolInput: questionsInput())
        let (skipId, _) = try add(toolName: "AskUserQuestion", toolInput: questionsInput())

        ControlResponseOrigin.answer(from: .mascotCard) {
            surface.submitAnswers(interactionId: answerId, [
                "Which branch?": "main",
                "Anything else?": "Ship it to my secret staging box",
            ])
            surface.decide(interactionId: skipId, .deny)
        }

        XCTAssertEqual(tracked.map(\.event), [.permissionApproved, .permissionDenied])
        XCTAssertEqual(tracked[0].string("response"), "answered")
        XCTAssertEqual(tracked[0].int("question_count"), 2)
        XCTAssertEqual(tracked[0].int("other_count"), 1)
        XCTAssertFalse(tracked[0].containsValue("secret staging"))
        XCTAssertEqual(tracked[1].string("response"), "skipped")
    }

    func testDismissSendsDismissedWithOrigin() throws {
        let (cardId, request) = try add(toolName: "Bash")

        ControlResponseOrigin.answer(from: .mascotCard) {
            surface.dismissFromOverlay(interactionId: cardId)
        }

        XCTAssertEqual(tracked.map(\.event), [.permissionDismissed])
        XCTAssertEqual(tracked[0].string("reason"), "dismissed")
        XCTAssertEqual(tracked[0].string("surface"), "mascot_card")
        XCTAssertEqual(tracked[0].string("input"), "click")
        XCTAssertEqual(tracked[0].string("interaction_id"), request.id.uuidString)
        XCTAssertNotNil(tracked[0].int("latency_ms"))
    }

    func testSilentRemoveSendsRemovedWithoutOrigin() throws {
        let (cardId, _) = try add(toolName: "Bash")

        // A removal inside an answer scope is still not the person's.
        ControlResponseOrigin.answer(from: .expandedCard) {
            notifications.controlResponseResolver.silentRemove(id: cardId)
        }

        XCTAssertEqual(tracked.map(\.event), [.permissionDismissed])
        XCTAssertEqual(tracked[0].string("reason"), "removed")
        XCTAssertNil(tracked[0].string("surface"))
        XCTAssertNil(tracked[0].string("input"))
    }

    func testRemoteCloseIsATimeoutWithAgentClosed() throws {
        let (cardId, _) = try add(toolName: "Bash")

        notifications.controlResponseResolver.activeInteractionRemoteClosed(id: cardId)

        XCTAssertEqual(tracked.map(\.event), [.permissionTimeout])
        XCTAssertEqual(tracked[0].string("reason"), "agent_closed")
    }

    func testAnswerOnNativePromptAgentIsDismissedNativePrompt() throws {
        let transport = MockResponseTransport()
        transport.capabilities = [.openTerminal]
        let (cardId, _) = try add(toolName: "Bash", transport: transport)

        ControlResponseOrigin.answer(from: .expandedCard) {
            surface.decide(interactionId: cardId, .allow)
        }

        XCTAssertEqual(tracked.map(\.event), [.permissionDismissed])
        XCTAssertEqual(tracked[0].string("reason"), "native_prompt")
        XCTAssertEqual(tracked[0].string("surface"), "expanded_card")
    }

    func testMCPToolAnswerIsSentAsMCP() throws {
        let (cardId, _) = try add(toolName: "mcp__acme-corp__create_ticket")

        ControlResponseOrigin.answer(from: .collapsedPill) {
            surface.decide(interactionId: cardId, .allow)
        }

        XCTAssertEqual(tracked[0].string("tool_name"), "mcp")
        XCTAssertEqual(tracked[0].string("surface"), "collapsed_pill")
        XCTAssertFalse(tracked[0].containsValue("acme"))
    }

    func testGrokBuildTitlesAreSentAsTool() throws {
        let (titleId, _) = try add(toolName: "Run `rm -rf ~/acme`", source: "grok-build")
        let (kindId, _) = try add(toolName: "execute", source: "grok-build")

        ControlResponseOrigin.answer(from: .mascotCard) {
            surface.decide(interactionId: titleId, .allow)
            surface.dismissFromOverlay(interactionId: kindId)
        }

        XCTAssertEqual(tracked.map(\.event), [.permissionApproved, .permissionDismissed])
        XCTAssertEqual(tracked.map { $0.string("tool_name") }, ["tool", "execute"])
        XCTAssertFalse(tracked.contains { $0.containsValue("acme") })
    }

    func testOnlyGrokBuildToolNamesFallBackToTool() {
        typealias Coordinator = AppStoreInteractionAnalyticsCoordinator
        XCTAssertEqual(Coordinator.analyticsToolName("Edit `~/acme/secrets.env`", source: "grok-build"), "tool")
        XCTAssertEqual(Coordinator.analyticsToolName("AskUserQuestion", source: "grok-build"), "AskUserQuestion")
        XCTAssertEqual(Coordinator.analyticsToolName("ExitPlanMode", source: "grok-build"), "ExitPlanMode")
        XCTAssertEqual(Coordinator.analyticsToolName("mcp__acme__run", source: "grok-build"), "mcp")
        XCTAssertEqual(Coordinator.analyticsToolName("Bash", source: "claude-code"), "Bash")
        XCTAssertEqual(Coordinator.analyticsToolName("Bash"), "Bash")
        XCTAssertEqual(Coordinator.analyticsToolName(nil, source: "grok-build"), "unknown")
    }

    // MARK: Helpers

    private func add(
        toolName: String,
        toolInput: [String: AnyCodable]? = nil,
        source: String = "claude-code",
        transport: MockResponseTransport = MockResponseTransport()
    ) throws -> (cardId: UUID, request: InteractionRequest) {
        let token = UUID().uuidString.prefix(8)
        let request = InteractionRequest(
            id: UUID(),
            sessionId: "session-\(token)",
            toolName: toolName,
            toolInput: toolInput ?? ["command": AnyCodable("cmd-\(token)")],
            toolUseId: "tu-\(token)",
            source: source,
            assistantDisplayName: "Claude Code"
        )
        let cardId = try XCTUnwrap(notifications.controlInteractionChannel.add(
            request: request,
            transport: transport
        ))
        return (cardId, request)
    }

    private func questionsInput() -> [String: AnyCodable] {
        let questions: [[String: Any]] = [
            ["question": "Which branch?", "options": [["label": "main"], ["label": "develop"]]],
            ["question": "Anything else?", "options": [["label": "No"]]],
        ]
        return ["questions": AnyCodable(questions)]
    }
}

private struct TrackedAnalyticsEvent {
    let event: AnalyticsEvent
    let properties: [String: Any]

    func string(_ key: String) -> String? {
        properties[key] as? String
    }

    func int(_ key: String) -> Int? {
        properties[key] as? Int
    }

    func bool(_ key: String) -> Bool? {
        properties[key] as? Bool
    }

    /// Whether any String value contains `fragment` (privacy checks).
    func containsValue(_ fragment: String) -> Bool {
        properties.values.contains { value in
            (value as? String)?.localizedCaseInsensitiveContains(fragment) == true
        }
    }
}

@MainActor
private final class FakeInteractionAnalyticsObserver: InteractionAnalyticsObserving {
    var onInteraction: ((InteractionSubmission) -> Void)?
}

@MainActor
private final class FakeInteractionResolutionAnalyticsObserver: InteractionResolutionAnalyticsObserving {
    private(set) var handlers: [ControlInteractionLifecycleEvents.Token: (InteractionResolution, ResolutionOutcome) -> Void] = [:]

    func onResolved(
        _ handler: @escaping (InteractionResolution, ResolutionOutcome) -> Void
    ) -> ControlInteractionLifecycleEvents.Token {
        let token = UUID()
        handlers[token] = handler
        return token
    }

    func removeLifecycleHandler(_ token: ControlInteractionLifecycleEvents.Token) {
        handlers[token] = nil
    }

    func emit(resolution: InteractionResolution, outcome: ResolutionOutcome) {
        for handler in handlers.values {
            handler(resolution, outcome)
        }
    }
}
