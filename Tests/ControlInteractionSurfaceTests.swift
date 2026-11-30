import XCTest
@testable import masko

@MainActor
final class ControlInteractionSurfaceTests: XCTestCase {
    private var sandbox: TestSandbox!
    private var store: NotificationStore!
    private var surface: ControlInteractionSurface!

    override func setUp() async throws {
        sandbox = TestSandbox()
        store = NotificationStore(storageDirectory: sandbox.directory)
        surface = ControlSurfaceTestFactory.interactionSurface(for: store)
    }

    override func tearDown() async throws {
        store.stopTimers()
        surface = nil
        store = nil
        sandbox.cleanup()
        sandbox = nil
    }

    func testActiveRequestDeclaresInteractionSurfaceParticipation() throws {
        XCTAssertTrue(surface.surfaceParticipations.isEmpty)

        _ = try XCTUnwrap(store.controlInteractionChannel.add(
            event: EventFactory.makePermission(),
            transport: MockResponseTransport()
        ))

        XCTAssertEqual(surface.surfaceParticipations.map(\.id), [
            ControlInteractionSurface.interactionSurfaceDefinition.id
        ])
    }

    func testToastDeclaresAndRemovesItsOwnSurfaceParticipation() {
        store.controlNotificationChannel.showToast(title: "Done", duration: 60)

        XCTAssertEqual(surface.surfaceParticipations.map(\.id), [
            ControlInteractionSurface.toastSurfaceDefinition.id
        ])

        surface.dismissOldestToast()

        XCTAssertTrue(surface.surfaceParticipations.isEmpty)
    }

    func testDismissOldestToastRoutesThroughNotificationChannel() {
        store.controlNotificationChannel.showToast(title: "Done", duration: 60)
        let id = store.oldestToastId
        XCTAssertNotNil(id)

        surface.dismissOldestToast()

        XCTAssertNil(id.flatMap { store.toasts[$0] })
    }

    func testToastExpiryUpdatesControlSurfaceRevisionAndRemovesToast() async throws {
        let initialRevision = surface.animationRevision
        let toastExpired = expectation(description: "toast expires")
        var activeRequestChangeCalls = 0
        var activeRequestCountCalls = 0
        var visibleContentChangeCalls = 0
        var toastVisibilityChangeCalls = 0
        surface.onActiveRequestsChanged {
            activeRequestChangeCalls += 1
        }
        surface.onActiveRequestCountChanged {
            activeRequestCountCalls += 1
        }
        surface.onVisibleContentChanged {
            visibleContentChangeCalls += 1
        }
        surface.onToastVisibilityChanged {
            toastVisibilityChangeCalls += 1
            if self.surface.orderedToasts.isEmpty {
                toastExpired.fulfill()
            }
        }

        store.controlNotificationChannel.showToast(title: "Done", duration: 0.1)
        XCTAssertEqual(surface.orderedToasts.count, 1)
        XCTAssertGreaterThan(surface.animationRevision, initialRevision)
        let shownRevision = surface.animationRevision

        await fulfillment(of: [toastExpired], timeout: 3)

        XCTAssertTrue(surface.orderedToasts.isEmpty)
        XCTAssertGreaterThan(surface.animationRevision, shownRevision)
        XCTAssertEqual(activeRequestChangeCalls, 0)
        XCTAssertEqual(activeRequestCountCalls, 0)
        XCTAssertEqual(visibleContentChangeCalls, 2)
        XCTAssertEqual(toastVisibilityChangeCalls, 2)
    }

    func testActiveRequestCardsProjectHudReadModel() throws {
        let first = try XCTUnwrap(store.controlInteractionChannel.add(
            event: EventFactory.makePermission(sessionId: "first-session"),
            transport: MockResponseTransport()
        ))
        let second = try XCTUnwrap(store.controlInteractionChannel.add(
            event: EventFactory.makePermission(toolName: "Read", sessionId: "second-session"),
            transport: MockResponseTransport()
        ))

        store.collapseInteraction(id: first)

        let cards = surface.activeRequestCards

        XCTAssertEqual(cards.map(\.id), [second, first])
        XCTAssertEqual(cards.first?.state.toolName, "Read")
        XCTAssertFalse(cards.first?.content.fullToolInputText.isEmpty ?? false)
        XCTAssertEqual(cards.first?.sessionId, "second-session")
        XCTAssertEqual(cards.first?.isCollapsed, false)
        XCTAssertEqual(cards.first?.isShortcutTarget, true)
        XCTAssertEqual(cards.last?.isCollapsed, true)
        XCTAssertEqual(cards.last?.isShortcutTarget, false)
        XCTAssertEqual(surface.activeRequestIds, [first, second])
        XCTAssertTrue(cards.allSatisfy(\.supportsBulkResolve))

        let topVisible = try XCTUnwrap(surface.topVisibleRequestCard)
        XCTAssertEqual(topVisible.id, second)
        XCTAssertEqual(topVisible.sessionId, "second-session")
    }

    func testDismissTopRequestDeniesOverlayCapablePermission() async throws {
        let transport = MockResponseTransport()
        _ = try XCTUnwrap(store.controlInteractionChannel.add(
            event: EventFactory.makePermission(),
            transport: transport
        ))

        surface.dismissTopRequestFromOverlayOrDeny()

        await Task.yield()
        await Task.yield()

        XCTAssertEqual(transport.decisionCalls, [.deny])
        XCTAssertTrue(store.pending.isEmpty)
    }

    func testDismissTopRequestDismissesNativePromptHandoffWithoutDenying() async throws {
        let transport = MockResponseTransport()
        transport.capabilities = [.openTerminal]
        _ = try XCTUnwrap(store.controlInteractionChannel.add(
            event: EventFactory.makePermission(),
            transport: transport
        ))

        surface.dismissTopRequestFromOverlayOrDeny()

        await Task.yield()
        await Task.yield()

        XCTAssertTrue(transport.decisionCalls.isEmpty)
        XCTAssertTrue(store.pending.isEmpty)
    }

    func testToggleTopCollapseCollapsesAndExpandsRequest() throws {
        let id = try XCTUnwrap(store.controlInteractionChannel.add(
            event: EventFactory.makePermission(),
            transport: MockResponseTransport()
        ))

        surface.toggleTopCollapse()
        XCTAssertTrue(surface.isCollapsed(id))

        surface.toggleTopCollapse()
        XCTAssertFalse(surface.isCollapsed(id))
    }

    func testRequestTextInputFocusRoutesThroughStoreHostCallback() {
        var focusCalls = 0
        surface.onRequestTextInputFocus {
            focusCalls += 1
        }

        surface.requestTextInputFocus()

        XCTAssertEqual(focusCalls, 1)
    }

    func testPendingChangeHandlersInstallThroughControlSurface() throws {
        var pendingChangeCalls = 0
        var pendingCountCalls = 0
        var visibleContentChangeCalls = 0
        surface.onActiveRequestsChanged {
            pendingChangeCalls += 1
        }
        surface.onActiveRequestCountChanged {
            pendingCountCalls += 1
        }
        surface.onVisibleContentChanged {
            visibleContentChangeCalls += 1
        }

        _ = try XCTUnwrap(store.controlInteractionChannel.add(
            event: EventFactory.makePermission(),
            transport: MockResponseTransport()
        ))

        XCTAssertEqual(pendingChangeCalls, 1)
        XCTAssertEqual(pendingCountCalls, 1)
        XCTAssertEqual(visibleContentChangeCalls, 1)
    }

    func testVisibleContentChangeHandlersFireForToastVisibility() {
        var visibleContentChangeCalls = 0
        var toastVisibilityChangeCalls = 0
        surface.onVisibleContentChanged {
            visibleContentChangeCalls += 1
        }
        surface.onToastVisibilityChanged {
            toastVisibilityChangeCalls += 1
        }

        store.controlNotificationChannel.showToast(title: "Done", duration: 60)
        let id = store.oldestToastId
        if let id {
            store.controlNotificationChannel.dismissToast(id: id)
        }

        XCTAssertEqual(visibleContentChangeCalls, 2)
        XCTAssertEqual(toastVisibilityChangeCalls, 2)
    }

    func testLifecycleHandlersAreMulticast() throws {
        var firstPendingCalls = 0
        var secondPendingCalls = 0
        var firstFocusCalls = 0
        var secondFocusCalls = 0

        surface.onActiveRequestsChanged {
            firstPendingCalls += 1
        }
        surface.onActiveRequestsChanged {
            secondPendingCalls += 1
        }
        surface.onRequestTextInputFocus {
            firstFocusCalls += 1
        }
        surface.onRequestTextInputFocus {
            secondFocusCalls += 1
        }

        _ = try XCTUnwrap(store.controlInteractionChannel.add(
            event: EventFactory.makePermission(),
            transport: MockResponseTransport()
        ))
        surface.requestTextInputFocus()

        XCTAssertEqual(firstPendingCalls, 1)
        XCTAssertEqual(secondPendingCalls, 1)
        XCTAssertEqual(firstFocusCalls, 1)
        XCTAssertEqual(secondFocusCalls, 1)
    }

    func testRemovedLifecycleHandlerStopsReceivingEvents() throws {
        var pendingCalls = 0
        let token = surface.onActiveRequestsChanged {
            pendingCalls += 1
        }

        surface.removeLifecycleHandler(token)
        _ = try XCTUnwrap(store.controlInteractionChannel.add(
            event: EventFactory.makePermission(),
            transport: MockResponseTransport()
        ))

        XCTAssertEqual(pendingCalls, 0)
    }

    func testResolvedHandlersAreMulticast() async throws {
        var firstResolvedRequestIds: [UUID] = []
        var secondResolvedRequestIds: [UUID] = []
        surface.onResolved { resolution, _ in
            firstResolvedRequestIds.append(resolution.requestId)
        }
        surface.onResolved { resolution, _ in
            secondResolvedRequestIds.append(resolution.requestId)
        }

        let event = EventFactory.makePermission()
        let id = try XCTUnwrap(store.controlInteractionChannel.add(
            event: event,
            transport: MockResponseTransport()
        ))
        store.controlResponseResolver.resolve(id: id, kind: .decision(.allow, isExpired: false))

        await Task.yield()

        XCTAssertEqual(firstResolvedRequestIds, [event.id])
        XCTAssertEqual(secondResolvedRequestIds, [event.id])
    }
}
