import Testing
import Foundation
@testable import masko

// MARK: - Capturing test double

@MainActor
private final class CapturingApp: MaskoSystemApp {
    let id = "capturing-app"
    let subscriptions: [MaskoAppSubscription] = []
    private(set) var capturedContext: AppRuntimeContext?

    func isAvailable() -> Bool { true }
    func start(context: AppRuntimeContext) throws {
        capturedContext = context
    }
    func stop() {}
}

// MARK: - MascotContextTests

/// Verifies the behavior, action, and placement channels on ``MascotContext`` are
/// wired correctly through ``AppRuntimeManager`` to the runtime callbacks
/// owned by ``AppStore``.
///
/// This is the integration boundary: an app calls into its
/// ``AppRuntimeContext.mascot`` and the right downstream side-effect fires.
@Suite("MascotContext")
@MainActor
struct MascotContextTests {

    // MARK: - Helpers

    private func makeBus() -> (EventBus, TestSandbox) {
        let sandbox = TestSandbox()
        let notifications = NotificationStore(storageDirectory: sandbox.directory)
        let sessions = SessionStore()
        let bus = ControlSurfaceTestFactory.eventBus(notifications: notifications, sessions: sessions)
        return (bus, sandbox)
    }

    /// Spin up a manager + fake app and return the captured runtime context
    /// plus the recorder the manager was given for placement callbacks.
    private func makeFixture(
        supportsMascotInput: @escaping (String) -> Bool = { _ in true }
    ) throws -> (
        context: AppRuntimeContext,
        bus: EventBus,
        sandbox: TestSandbox,
        placementCalls: () -> [(MascotPlacementPreference, Bool)],
        manager: AppRuntimeManager
    ) {
        let placementRecorder = Recorder<(MascotPlacementPreference, Bool)>()

        let manager = AppRuntimeManager(
            onPlaceMascot: { preference, animated in
                placementRecorder.append((preference, animated))
            },
            onMascotSupportsInput: supportsMascotInput
        )
        let app = CapturingApp()
        manager.register(app)

        let (bus, sandbox) = makeBus()
        try manager.start(bus: bus)

        guard let ctx = app.capturedContext else {
            throw NSError(domain: "MascotContextTests", code: 0, userInfo: [
                NSLocalizedDescriptionKey: "CapturingApp did not receive a context"
            ])
        }

        return (ctx, bus, sandbox, placementRecorder.snapshot, manager)
    }

    // MARK: - 1. placement routes through the placement channel

    @Test("place routes semantic placement preference to runtime callback")
    func placeRoutesPreference() throws {
        let (ctx, bus, sandbox, placementCalls, manager) = try makeFixture()
        defer { manager.stop(); bus.stopAll(); sandbox.cleanup() }

        let requestId = try #require(ctx.mascot.place(.bottomLeft, false))

        let calls = placementCalls()
        #expect(!requestId.isEmpty)
        #expect(calls.count == 1)
        #expect(calls[0].0 == .bottomLeft)
        #expect(calls[0].1 == false)
    }

    // MARK: - 2. behavior/action use the mascot input arbiter and input channel

    @Test("behavior publishes resolved behavior inputs through the bus")
    func behaviorPublishesResolvedInputs() throws {
        let (ctx, bus, sandbox, _, manager) = try makeFixture()
        defer { manager.stop(); bus.stopAll(); sandbox.cleanup() }

        var received: [(String, ConditionValue)] = []
        bus.subscribe(stage: .resolved) { input in
            guard let value = input.value else { return }
            received.append((input.name, value))
        }

        let requestId = try #require(
            ctx.mascot.behavior(.working, priority: 60, mode: .background, dedupeKey: "work")
        )

        #expect(!requestId.isEmpty)
        #expect(received.contains { $0.0 == "behavior::working" && $0.1.boolValue })
        #expect(received.contains { $0.0 == "behavior::hasActive" && $0.1.boolValue })
        #expect(received.contains { $0.0 == "behavior::priority" && $0.1.doubleValue == 60 })
        #expect(!received.map(\.0).contains { $0.hasPrefix("agent::") })
    }

    @Test("clear removes a behavior request and republishes rest state")
    func clearBehaviorRequestPublishesRestState() throws {
        let (ctx, bus, sandbox, _, manager) = try makeFixture()
        defer { manager.stop(); bus.stopAll(); sandbox.cleanup() }

        var latest: [String: ConditionValue] = [:]
        bus.subscribe(stage: .resolved) { input in
            guard let value = input.value else { return }
            latest[input.name] = value
        }

        let requestId = try #require(
            ctx.mascot.behavior(.working, priority: 60, mode: .background, dedupeKey: "work")
        )
        #expect(latest["behavior::working"]?.boolValue == true)

        ctx.mascot.clear(requestId)

        #expect(latest["behavior::working"]?.boolValue == false)
        #expect(latest["behavior::rest"]?.boolValue == true)
        #expect(latest["behavior::ambient"]?.boolValue == false)
        #expect(latest["behavior::priority"]?.doubleValue == 0)
    }

    @Test("action stays active until cleared")
    func actionStaysActiveUntilCleared() throws {
        let (ctx, bus, sandbox, placementCalls, manager) = try makeFixture(
            supportsMascotInput: { $0 == "action::wave" }
        )
        defer { manager.stop(); bus.stopAll(); sandbox.cleanup() }

        var received: [(String, ConditionValue)] = []
        bus.subscribe(stage: .resolved) { input in
            guard let value = input.value else { return }
            received.append((input.name, value))
        }

        let requestId = try #require(ctx.mascot.action("wave", priority: 50))
        ctx.mascot.clear(requestId)

        #expect(!requestId.isEmpty)
        let actionOnlyReceived = received.filter { $0.0.hasPrefix(MascotCanvasInput.Action.prefix) }
        #expect(actionOnlyReceived.map(\.0) == ["action::wave", "action::wave"])
        #expect(actionOnlyReceived.map { $0.1.boolValue } == [true, false])
        #expect(placementCalls().isEmpty)
    }

    @Test("unsupported action is dropped instead of publishing another input")
    func unsupportedActionIsDropped() throws {
        let (ctx, bus, sandbox, _, manager) = try makeFixture(
            supportsMascotInput: { $0 == "behavior::celebrate" }
        )
        defer { manager.stop(); bus.stopAll(); sandbox.cleanup() }

        var latest: [String: ConditionValue] = [:]
        var received: [(String, ConditionValue)] = []
        bus.subscribe(stage: .resolved) { input in
            guard let value = input.value else { return }
            latest[input.name] = value
            received.append((input.name, value))
        }

        let requestId = try #require(
            ctx.mascot.action("wave", priority: 50)
        )

        #expect(!requestId.isEmpty)
        #expect(!received.contains { $0.0 == "action::wave" })
        #expect(latest["behavior::celebrate"]?.boolValue == false)
    }

    @Test("behavior request reaches the player")
    func requestedBehaviorInputReachesThePlayer() throws {
        let (ctx, bus, sandbox, _, manager) = try makeFixture()
        defer { manager.stop(); bus.stopAll(); sandbox.cleanup() }

        let config = try loadBehaviorTestCanvas()
        var document = MascotDeliveryDocument.wrapping(config)
        document.applyMacUpgrades()
        let cache = VideoCache(
            cacheDir: sandbox.directory.appendingPathComponent("player-cache"),
            downloader: ContextNoDownloads(),
            validateVideo: { _ in true }
        )
        let prepared = MascotPlayableDelivery(
            config: config,
            document: document,
            source: nil,
            mascotKey: "config:\(config.name)"
        ).prepared(cache: cache)
        let player = FakeMascotPlayer()
        let runtime = MascotPlayerRuntime(
            prepared: prepared,
            presenter: nil,
            bus: nil,
            cache: cache,
            makePlayer: { _, _ in player }
        )
        bus.subscribe(stage: .resolved) { input in
            guard let value = input.value else { return }
            runtime.setResolvedInput(
                name: input.name,
                value: value,
                loopExitMode: .afterLoop,
                routingPolicy: nil,
                payload: nil,
                options: MascotOverlayInputOptions()
            )
        }

        #expect(!player.calls.contains("set behavior::working true"))

        _ = ctx.mascot.behavior(.working, priority: 60, mode: .background, dedupeKey: "work")

        #expect(player.calls.contains("set behavior::working true"))
    }

    private func loadBehaviorTestCanvas() throws -> MaskoAnimationConfig {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("EventBusTests/Fixtures/test-canvas.json")
        let data = try Data(contentsOf: url)
        return MascotConfigUpgrader.upgrade(
            try JSONDecoder().decode(MaskoAnimationConfig.self, from: data)
        )
    }

}

// MARK: - Recorder

/// Tiny `[T]`-backed recorder that survives capture in escaping closures.
@MainActor
private final class Recorder<T> {
    private var items: [T] = []
    func append(_ item: T) { items.append(item) }
    func snapshot() -> [T] { items }
}

private struct ContextNoDownloads: VideoDownloading {
    func download(
        from url: URL,
        to stagingURL: URL,
        progress: @escaping @Sendable (Int64, Int64?) -> Void
    ) async throws -> VideoDownloadResponse {
        throw URLError(.notConnectedToInternet)
    }
}
