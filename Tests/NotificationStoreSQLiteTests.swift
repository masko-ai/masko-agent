import XCTest
import GRDB
@testable import masko

/// Tests for the new SQLite-backed ``NotificationStore``. Covers:
/// - Schema init and reload survival across instances
/// - `add()` dedup (by toolUseId, by signature)
/// - Toast auto-dismiss and typed payload decode
/// - Resolved permissions moving to history
/// - Liveness check removing dead transports
@MainActor
final class NotificationStoreSQLiteTests: XCTestCase {

    private var sandbox: TestSandbox!
    private var database: AppDatabase!
    private var store: NotificationStore!

    override func setUp() async throws {
        sandbox = TestSandbox()
        database = AppDatabase(directory: sandbox.directory)
        store = NotificationStore(database: database)
    }

    override func tearDown() async throws {
        store.stopTimers()
        store = nil
        database = nil
        sandbox.cleanup()
        sandbox = nil
    }

    // MARK: - add (active)

    func testAddWiresTransportAndAppearsInPending() {
        let transport = MockResponseTransport()
        let event = EventFactory.makePermission()
        let baseline = store.pending.count

        let id = store.controlInteractionChannel.add(event: event, transport: transport)
        XCTAssertNotNil(id)
        XCTAssertEqual(store.pending.count, baseline + 1)
        XCTAssertNotNil(store.activeInteractionDisplay(for: id!))
    }

    func testRebindClearsActiveInteractionsFromPreviousDatabase() {
        let transport = MockResponseTransport()
        let id = store.controlInteractionChannel.add(
            event: EventFactory.makePermission(),
            transport: transport
        )

        XCTAssertNotNil(id)
        XCTAssertEqual(store.pending.count, 1)
        XCTAssertEqual(store.activeInteractionRequestCount, 1)

        let nextDirectory = sandbox.directory.appendingPathComponent("next-account", isDirectory: true)
        let nextDatabase = AppDatabase(directory: nextDirectory)
        store.rebind(database: nextDatabase)

        XCTAssertTrue(store.pending.isEmpty)
        XCTAssertEqual(store.activeInteractionRequestCount, 0)
        XCTAssertNil(id.flatMap { store.activeInteractionDisplay(for: $0) })
    }

    func testAddAcceptsInteractionRequestDirectly() throws {
        let transport = MockResponseTransport()
        let request = InteractionRequest(
            id: UUID(),
            sessionId: "session-\(UUID().uuidString)",
            agentId: "agent-1",
            toolName: "Bash",
            toolInput: ["command": AnyCodable("make test")],
            toolUseId: "tool-\(UUID().uuidString)",
            projectName: "masko",
            source: "claude-code",
            assistantDisplayName: "Claude Code"
        )

        let id = try XCTUnwrap(store.controlInteractionChannel.add(request: request, transport: transport))
        let row = try XCTUnwrap(store.pending.first { $0.id == id })
        let payload = try XCTUnwrap(row.decode(ClaudePermissionPayload.self))

        XCTAssertEqual(row.title, "Permission Requested")
        XCTAssertEqual(payload.eventId, request.id)
        XCTAssertEqual(payload.projectName, "masko")
        XCTAssertEqual(payload.toolUseId, request.toolUseId)
    }

    func testInteractionRequestPreservesArbitrarySourceId() throws {
        let request = InteractionRequest(
            id: UUID(),
            sessionId: "session-\(UUID().uuidString)",
            toolName: "Bash",
            toolInput: ["command": AnyCodable("make test")],
            projectName: "masko",
            source: "com.acme.agent",
            assistantDisplayName: "Acme"
        )

        let id = try XCTUnwrap(store.controlInteractionChannel.add(
            request: request,
            transport: MockResponseTransport()
        ))
        let row = try XCTUnwrap(store.pending.first { $0.id == id })

        XCTAssertEqual(row.sourceId, "com.acme.agent")
        XCTAssertEqual(row.source, .unknown)
    }

    func testAddDedupsByCanonicalInputSignature() {
        // Same session + tool + input but no toolUseId falls back to
        // canonical input signature matching.
        let session = "sig-\(UUID().uuidString.prefix(8))"
        let cmd = "echo \(UUID().uuidString)"
        let baseline = store.pending.count

        XCTAssertNotNil(store.controlInteractionChannel.add(
            event: EventFactory.makePermission(toolName: "Bash", command: cmd, sessionId: session, withoutToolUseId: true),
            transport: MockResponseTransport()
        ))
        XCTAssertEqual(store.pending.count, baseline + 1)

        XCTAssertNil(store.controlInteractionChannel.add(
            event: EventFactory.makePermission(toolName: "Bash", command: cmd, sessionId: session, withoutToolUseId: true),
            transport: MockResponseTransport()
        ))
        XCTAssertEqual(store.pending.count, baseline + 1, "Dedup should drop the second identical event")
    }

    func testStopTimersCancelsAndClearsActiveTransports() async throws {
        let transport = MockResponseTransport()
        let id = try XCTUnwrap(store.controlInteractionChannel.add(
            event: EventFactory.makePermission(),
            transport: transport
        ))

        store.stopTimers()

        await Task.yield()
        await Task.yield()

        XCTAssertEqual(transport.cancelCount, 1)
        XCTAssertNil(store.activeInteractionDisplay(for: id))

        let row = try XCTUnwrap(store.notifications.first { $0.id == id })
        XCTAssertEqual(row.resolution, .unknown)
        XCTAssertFalse(row.isActive)
    }

    // MARK: - Silent remove

    func testSilentRemoveClearsPendingWithoutDispatching() {
        let transport = MockResponseTransport()
        let event = EventFactory.makePermission()
        guard let id = store.controlInteractionChannel.add(event: event, transport: transport) else {
            XCTFail("add returned nil"); return
        }
        XCTAssertTrue(store.pending.contains { $0.id == id })

        store.controlResponseResolver.silentRemove(id: id)

        XCTAssertFalse(store.pending.contains { $0.id == id })
        XCTAssertEqual(transport.decisionCalls.count, 0)
    }

    func testNativePromptPreviewReleaseKeepsPendingUntilLifecycleDismissal() {
        let transport = MockResponseTransport()
        transport.capabilities = [.openTerminal]
        let event = EventFactory.makePermission()
        guard let id = store.controlInteractionChannel.add(event: event, transport: transport) else {
            XCTFail("add returned nil"); return
        }

        store.controlResponseResolver.releaseToNativePromptPreview(id: id)
        transport.simulateRemoteClose()

        XCTAssertTrue(store.pending.contains { $0.id == id })
        XCTAssertNotNil(store.activeInteractionDisplay(for: id))
        XCTAssertEqual(transport.decisionCalls.count, 0)
    }

    func testCleanupStaleInteractionsResolvesOrphanedPendingRowsAndPreservesLiveRows() throws {
        let liveTransport = MockResponseTransport()
        let liveId = try XCTUnwrap(store.controlInteractionChannel.add(
            event: EventFactory.makePermission(sessionId: "live-session"),
            transport: liveTransport
        ))

        let orphanId = UUID()
        let orphan = NotificationMessage(
            id: orphanId,
            kind: .request,
            category: .permissionRequest,
            priority: .normal,
            source: .claudeCode,
            sourceId: "claude-code",
            title: "Orphaned permission",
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
        try database.dbQueue.write { db in
            try orphan.insert(db)
        }

        store.cleanupStaleInteractions()

        XCTAssertTrue(
            store.pending.contains { $0.id == liveId },
            "Cleanup must preserve rows backed by a live transport"
        )
        let resolvedOrphan = try XCTUnwrap(store.notifications.first { $0.id == orphanId })
        XCTAssertEqual(resolvedOrphan.resolution, .unknown)
        XCTAssertFalse(resolvedOrphan.isActive)
    }

    // MARK: - Toast lifecycle

    func testShowToastPersistsRowAndCreatesTimerState() {
        let surface = ControlSurfaceTestFactory.interactionSurface(for: store)
        let baselineHud = surface.orderedToasts.count
        let baselineToasts = store.toasts.count

        store.controlNotificationChannel.showToast(
            title: "Hello",
            body: "world",
            sourceId: "test.plugin",
            duration: 60
        )

        XCTAssertEqual(surface.orderedToasts.count, baselineHud + 1)
        XCTAssertEqual(store.toasts.count, baselineToasts + 1)
    }

    func testShowToastRespectsCustomPayloadType() throws {
        let payload = Data("{\"x\":1}".utf8)
        store.controlNotificationChannel.showToast(
            title: "T",
            sourceId: "com.acme.toast",
            payloadType: "custom.type",
            payload: payload,
            duration: 60
        )

        let latest = try XCTUnwrap(store.toasts.values.first { $0.notification.title == "T" })
        XCTAssertEqual(latest.notification.payloadType, "custom.type")
        XCTAssertEqual(latest.notification.payload, payload)
        XCTAssertEqual(latest.notification.sourceId, "com.acme.toast")
    }

    // MARK: - Resolved history

    func testResolvedPermissionsMoveToHistory() {
        // Seed a few resolved permission rows via the classify+ingest path
        // would require publish; instead use add + resolve.
        let t1 = MockResponseTransport()
        let t2 = MockResponseTransport()

        let id1 = store.controlInteractionChannel.add(
            event: EventFactory.makePermission(toolName: "Bash", command: "first-\(UUID())"),
            transport: t1
        )
        let id2 = store.controlInteractionChannel.add(
            event: EventFactory.makePermission(toolName: "Bash", command: "second-\(UUID())"),
            transport: t2
        )
        guard let id1, let id2 else { XCTFail("adds failed"); return }

        store.controlResponseResolver.resolve(id: id1, kind: .decision(.allow, isExpired: false))
        store.controlResponseResolver.resolve(id: id2, kind: .decision(.deny, isExpired: false))

        let ids = store.history.map { $0.id }
        XCTAssertTrue(ids.contains(id1))
        XCTAssertTrue(ids.contains(id2))
    }

    // MARK: - Counts

    func testPendingReflectsActiveRequests() {
        func activeRequests() -> Int { store.pending.filter { $0.category == .permissionRequest }.count }
        let baseline = activeRequests()
        _ = store.controlInteractionChannel.add(event: EventFactory.makePermission(), transport: MockResponseTransport())
        XCTAssertEqual(activeRequests(), baseline + 1)
    }
}
