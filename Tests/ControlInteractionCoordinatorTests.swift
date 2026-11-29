import XCTest
@testable import masko

@MainActor
final class ControlInteractionCoordinatorTests: XCTestCase {
    private var sandbox: TestSandbox!
    private var store: NotificationStore!
    private var coordinator: ControlInteractionCoordinator!

    override func setUp() async throws {
        sandbox = TestSandbox()
        store = NotificationStore(storageDirectory: sandbox.directory)
        coordinator = ControlInteractionCoordinator(
            interactionAdder: store.controlInteractionChannel,
            nativePromptPreviewReleaser: store.controlResponseResolver,
            lifecycleEvents: store.controlInteractionLifecycleEvents
        )
    }

    override func tearDown() async throws {
        coordinator.resumeAll()
        store.stopTimers()
        coordinator = nil
        store = nil
        sandbox.cleanup()
        sandbox = nil
    }

    func testResolvedPermissionResumesParkedInteraction() async throws {
        let transport = MockResponseTransport()
        let event = EventFactory.makePermission()
        let task = Task { @MainActor in
            await coordinator.interact(
                request: InteractionRequest(agentEvent: event),
                transport: transport,
                responseHandler: TestInteractionResponseHandler(transport: transport)
            )
        }

        await waitForPending()
        let id = try XCTUnwrap(store.pending.first?.id)

        store.controlResponseResolver.resolve(id: id, kind: .decision(.allow, isExpired: false))

        await task.value
        await Task.yield()
        await Task.yield()

        XCTAssertEqual(transport.decisionCalls, [.allow])
    }

    func testDuplicateInteractionResumesImmediately() async throws {
        let sessionId = "session-\(UUID().uuidString)"
        let toolUseId = "tool-\(UUID().uuidString)"
        let firstEvent = EventFactory.makePermission(toolUseId: toolUseId, sessionId: sessionId)
        let firstTransport = MockResponseTransport()
        let parked = Task { @MainActor in
            await coordinator.interact(
                request: InteractionRequest(agentEvent: firstEvent),
                transport: firstTransport,
                responseHandler: TestInteractionResponseHandler(transport: firstTransport)
            )
        }

        await waitForPending()
        let pendingCount = store.pending.count

        let duplicateEvent = EventFactory.makePermission(toolUseId: toolUseId, sessionId: sessionId)
        let duplicateTransport = MockResponseTransport()
        await coordinator.interact(
            request: InteractionRequest(agentEvent: duplicateEvent),
            transport: duplicateTransport,
            responseHandler: TestInteractionResponseHandler(transport: duplicateTransport)
        )

        await Task.yield()
        await Task.yield()

        XCTAssertEqual(duplicateTransport.decisionCalls, [.deny])
        XCTAssertEqual(store.pending.count, pendingCount)

        coordinator.resumeAll()
        await parked.value
    }

    func testResumeAllUnblocksParkedInteraction() async throws {
        let transport = MockResponseTransport()
        let event = EventFactory.makePermission()
        let task = Task { @MainActor in
            await coordinator.interact(
                request: InteractionRequest(agentEvent: event),
                transport: transport,
                responseHandler: TestInteractionResponseHandler(transport: transport)
            )
        }

        await waitForPending()

        coordinator.resumeAll()

        await task.value
    }

    private func waitForPending(maxYields: Int = 100) async {
        var attempts = 0
        while store.pending.isEmpty && attempts < maxYields {
            await Task.yield()
            attempts += 1
        }
    }
}
