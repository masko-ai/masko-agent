import XCTest
@testable import masko

/// Analytics of the mascot and its permission cards: answer origins, card
/// dismissals and mascot clicks.
@MainActor
final class MascotCardAnalyticsTests: XCTestCase {

    // MARK: Answer origin

    func testAnswerOriginIsAClickUnlessAShortcutRunsIt() {
        var seen: [ControlResponseOrigin?] = []

        ControlResponseOrigin.answer(from: .mascotCard) { seen.append(ControlResponseOrigin.current) }
        ControlResponseOrigin.byShortcut {
            ControlResponseOrigin.answer(from: .collapsedPill) { seen.append(ControlResponseOrigin.current) }
        }
        ControlResponseOrigin.answer(from: .mascotCard, input: .shortcut, bulk: true) {
            seen.append(ControlResponseOrigin.current)
        }

        XCTAssertEqual(seen, [
            ControlResponseOrigin(surface: .mascotCard, input: .click, bulk: false),
            ControlResponseOrigin(surface: .collapsedPill, input: .shortcut, bulk: false),
            ControlResponseOrigin(surface: .mascotCard, input: .shortcut, bulk: true),
        ])
        XCTAssertNil(ControlResponseOrigin.current)
    }

    func testNestedAnswerOriginRestoresTheOuterOne() {
        var inner: ControlResponseOrigin?
        var outerAfter: ControlResponseOrigin?

        ControlResponseOrigin.answer(from: .expandedCard) {
            ControlResponseOrigin.answer(from: .collapsedPill) { inner = ControlResponseOrigin.current }
            outerAfter = ControlResponseOrigin.current
        }

        XCTAssertEqual(inner?.surface, .collapsedPill)
        XCTAssertEqual(outerAfter?.surface, .expandedCard)
        XCTAssertNil(ControlResponseOrigin.current)
    }

    func testAnswerOriginSurfacesAreTheSpecKeys() {
        XCTAssertEqual(
            ControlResponseOrigin.Surface.allCases.map(\.rawValue),
            ["mascot_card", "expanded_card", "collapsed_pill"]
        )
        XCTAssertEqual(ControlResponseOrigin.Input.allCases.map(\.rawValue), ["click", "shortcut"])
    }

    func testEndingIsOnlyReadForItsOwnRequest() {
        let requestId = UUID()
        var mine: InteractionEnding?
        var other: InteractionEnding?

        InteractionEnding.dismissed.reporting(for: requestId) {
            mine = InteractionEnding.current(for: requestId)
            other = InteractionEnding.current(for: UUID())
        }

        guard case .dismissed = mine else { return XCTFail("expected dismissed, got \(String(describing: mine))") }
        XCTAssertNil(other)
        XCTAssertNil(InteractionEnding.current(for: requestId))
    }

    // MARK: ⌘Esc on a card

    func testCommandEscapeDenyIsAShortcutOnTheMascotCard() throws {
        let harness = try HotkeyHarness()
        _ = try harness.addPermission(transport: MockResponseTransport())

        harness.router.handleInteractionCommand(.exit)

        XCTAssertEqual(harness.tracked.map(\.event), [.permissionDenied])
        XCTAssertEqual(harness.tracked[0].properties["surface"] as? String, "mascot_card")
        XCTAssertEqual(harness.tracked[0].properties["input"] as? String, "shortcut")
        XCTAssertEqual(harness.tracked[0].properties["response"] as? String, "deny")
        harness.tearDown()
    }

    func testCommandEscapeOnNativePromptAgentIsADismiss() throws {
        let harness = try HotkeyHarness()
        let transport = MockResponseTransport()
        transport.capabilities = [.openTerminal]
        _ = try harness.addPermission(transport: transport)

        harness.router.handleInteractionCommand(.exit)

        XCTAssertEqual(harness.tracked.map(\.event), [.permissionDismissed])
        XCTAssertEqual(harness.tracked[0].properties["reason"] as? String, "dismissed")
        XCTAssertEqual(harness.tracked[0].properties["input"] as? String, "shortcut")
        harness.tearDown()
    }

    // MARK: Mascot clicks

    func testRollupCountsClicks() {
        let observer = MascotInteractionObserver()
        var rollups: [[String: Any]] = []
        observer.track = { event, properties in
            if event == .mascotInteractionRollup { rollups.append(properties) }
        }

        // A double-click, then a single click: the double-click's two taps
        // are not single clicks.
        observer.tapped()
        observer.tapped()
        observer.tapped()
        observer.stop()

        XCTAssertEqual(rollups.count, 1)
        XCTAssertEqual(rollups[0]["clicks"] as? Int, 1)
        XCTAssertEqual(rollups[0]["double_clicks"] as? Int, 1)
    }

    func testRollupWithoutInteractionSendsNothing() {
        let observer = MascotInteractionObserver()
        var sent = 0
        observer.track = { _, _ in sent += 1 }

        observer.stop()

        XCTAssertEqual(sent, 0)
    }

    // MARK: Helpers

    private func makeRequestMessage(title: String) -> NotificationMessage {
        NotificationMessage(
            id: UUID(),
            kind: .request,
            category: .permissionRequest,
            priority: .high,
            source: .codex,
            sourceId: "codex",
            title: title,
            body: nil,
            createdAt: Date(),
            isRead: false,
            readAt: nil,
            resolution: .pending,
            resolvedAt: nil,
            snoozedUntil: nil,
            archivedAt: nil,
            isActive: true,
            payloadType: PayloadType.claudePermission,
            payload: nil
        )
    }
}

/// A hotkey router over a real notification store, with the permission
/// analytics coordinator recording what it sends.
@MainActor
private final class HotkeyHarness {
    let sandbox: TestSandbox
    let notifications: NotificationStore
    let router: ControlHotkeyRouter
    private let coordinator: AppStoreInteractionAnalyticsCoordinator
    private let recorder: PermissionEventRecorder

    var tracked: [(event: AnalyticsEvent, properties: [String: Any])] {
        recorder.events
    }

    init() throws {
        let recorder = PermissionEventRecorder()
        let sandbox = TestSandbox()
        let notifications = NotificationStore(storageDirectory: sandbox.directory)
        self.recorder = recorder
        self.sandbox = sandbox
        self.notifications = notifications
        let sessions = SessionStore()
        let interactionSurface = ControlSurfaceTestFactory.interactionSurface(for: notifications)
        let terminalFocusChannel = TerminalFocusChannel(
            sessionReader: sessions,
            terminalFocusHandler: { _, _, _ in },
            sessionFocusHandler: { _ in },
            codexBridgeFocusHandler: { _ in false }
        )
        let actionRouter = InteractionActionRouter(
            resolver: notifications.controlResponseResolver,
            interactionReader: notifications,
            sessionReader: sessions,
            terminalFocusChannel: terminalFocusChannel
        )
        let focusSurface = ControlFocusSurface(
            interactionSurface: interactionSurface,
            sessionReader: sessions,
            interactionActionRouter: actionRouter,
            terminalFocusChannel: terminalFocusChannel,
            sessionListOpenHandler: {},
            track: { _, _ in }
        )
        router = ControlHotkeyRouter(
            hotkeyManager: GlobalHotkeyManager(),
            sessionSwitcherStore: SessionSwitcherStore(),
            sessionSurface: ControlSessionSurface(sessionReader: sessions),
            interactionSurface: interactionSurface,
            focusSurface: focusSurface
        )
        coordinator = AppStoreInteractionAnalyticsCoordinator(
            interactionObserver: NoInteractionObserver(),
            resolutionObserver: interactionSurface,
            track: { event, properties in
                recorder.events.append((event, properties))
            }
        )
        coordinator.install()
    }

    func addPermission(transport: MockResponseTransport) throws -> UUID {
        try XCTUnwrap(notifications.controlInteractionChannel.add(
            event: EventFactory.makePermission(),
            transport: transport
        ))
    }

    func tearDown() {
        coordinator.stop()
        notifications.stopTimers()
        sandbox.cleanup()
    }
}

@MainActor
private final class PermissionEventRecorder {
    var events: [(event: AnalyticsEvent, properties: [String: Any])] = []
}

@MainActor
private final class NoInteractionObserver: InteractionAnalyticsObserving {
    var onInteraction: ((InteractionSubmission) -> Void)?
}
