import Foundation
import XCTest
@testable import masko

/// Rules of the app runtime: starting, stopping and failing apps, shared
/// connectors, the shared database and expiry on an injected clock.
@MainActor
final class RuntimePropertyTests: PropertySuite {
    private static let inputName = "system::battery"
    private static let connectorId = "prop-connector"

    private func makeBus() -> (EventBus, TestSandbox) { makeTestBus() }

    private func publish(_ bus: EventBus, count: Int) {
        for index in 0..<count {
            bus.publish(MascotInput(stage: .raw, name: Self.inputName, value: .number(Double(index))))
        }
    }

    // RUNTIME-01 (masko-desktop 5d09bd0 / c497811): starting twice registered the same sources twice, so every event was handled twice.
    func testEachAppStartsOnceAndGetsEachEventOnceWhateverTheStartsAndRegistrations() throws {
        forAll(runs: 120, generate: { g in
            (apps: g.int(1...3), registrations: g.array(1...6) { g in g.int(0...2) }, starts: g.int(1...4),
             events: g.int(0...4), stops: g.int(1...3))
        }) { input in
            let (bus, sandbox) = self.makeBus()
            defer { bus.stopAll(); sandbox.cleanup() }
            let manager = AppRuntimeManager()
            let apps = (0..<input.apps).map { PropertyApp(id: "app-\($0)") }
            for index in input.registrations where index < apps.count { manager.register(PropertyApp(id: apps[index].id)) }
            apps.forEach(manager.register)
            let registered = manager.registeredSystemApps.compactMap { $0 as? PropertyApp }
            try expectEqual(Set(registered.map(\.id)).count, registered.count, "duplicate registrations")
            for _ in 0..<input.starts { try manager.start(bus: bus) }
            self.publish(bus, count: input.events)
            for app in registered {
                try expectEqual(app.starts, 1, "starts of \(app.id)")
                try expectEqual(app.received, input.events, "events delivered to \(app.id)")
            }
            for _ in 0..<input.stops { manager.stop() }
            try expect(manager.runningApps.isEmpty && manager.registeredSystemApps.isEmpty, "apps left after stop")
            self.publish(bus, count: 2)
            for app in registered {
                try expectEqual(app.stops, 1, "stops of \(app.id)")
                try expectEqual(app.received, input.events, "events after stop to \(app.id)")
            }
        }
    }

    // RUNTIME-02 (masko-desktop 4ba1ecf / e6cdefb): isAvailable() lived only in an extension, so unavailable apps were started.
    func testAnUnavailableAppIsNeverStartedThroughTheProtocol() throws {
        forAll(runs: 100, generate: { g in g.array(1...5) { g in g.bool() } }) { availability in
            let (bus, sandbox) = self.makeBus()
            defer { bus.stopAll(); sandbox.cleanup() }
            let manager = AppRuntimeManager()
            let apps: [any MaskoSystemApp] = availability.enumerated().map { index, available in
                PropertyApp(id: "app-\(index)", available: available)
            }
            apps.forEach(manager.register)
            try manager.start(bus: bus)
            self.publish(bus, count: 1)
            for (app, available) in zip(apps.compactMap { $0 as? PropertyApp }, availability) {
                try expectEqual(app.starts, available ? 1 : 0, "starts of \(app.id) available=\(available)")
                try expectEqual(app.received, available ? 1 : 0, "events of \(app.id)")
            }
            try expectEqual(manager.runningApps.count, availability.filter { $0 }.count, "running apps")
            manager.stop()
        }
    }

    // RUNTIME-03 (masko-desktop 4b35e22, v0.32.2): a shared connector stopped when one app paused; a failed start still held it.
    func testASharedConnectorRunsExactlyWhileItHasOwners() {
        enum Step { case acquire(Int), release(Int), replace }
        forAll(runs: 300, generate: { g in
            (steps: g.array(1...16) { g -> Step in
                switch g.int(0..<9) {
                case 0...3: return .acquire(g.int(0...2))
                case 4...7: return .release(g.int(0...2))
                default: return .replace
                }
            }, failures: g.array(0...16) { g in g.bool(0.25) })
        }) { input in
            let registry = ConnectorRegistry()
            let connector = PropertyConnector(id: Self.connectorId, failures: input.failures)
            registry.register(connector)
            var owners: Set<Int> = []
            var active = false
            var starts = 0
            var stops = 0
            for step in input.steps {
                switch step {
                case let .acquire(owner):
                    registry.acquire(connectorId: Self.connectorId, ownerId: "o\(owner)")
                    owners.insert(owner)
                    if !active {
                        starts += 1
                        active = !connector.failed(attempt: starts)
                    }
                case let .release(owner):
                    registry.release(ConnectorLease(connectorId: Self.connectorId, ownerId: "o\(owner)"))
                    if owners.remove(owner) != nil, owners.isEmpty, active {
                        active = false
                        stops += 1
                    }
                case .replace:
                    registry.register(PropertyConnector(id: Self.connectorId, failures: []))
                    let kept = registry.connector(id: Self.connectorId) === connector
                    if !owners.isEmpty || active { try expect(kept, "a demanded connector was replaced") }
                    if !kept { return }
                }
                try expectEqual(registry.isActive(connectorId: Self.connectorId), active, "running after \(input.steps)")
                try expectEqual(registry.ownerCount(connectorId: Self.connectorId), owners.count, "owners after \(input.steps)")
                try expectEqual(connector.starts, starts, "starts after \(input.steps)")
                try expectEqual(connector.stops, stops, "stops after \(input.steps)")
                if active { try expect(!owners.isEmpty, "running without an owner") }
            }
        }
    }

    // RUNTIME-04 (masko-desktop 8e5099f, 47c07b3, v0.23.1, 8af7ddf snapshot): after a failed start or a stop an app still got events and held requests.
    func testAFailedOrStoppedAppGetsNoEventsAndHoldsNothing() throws {
        forAll(runs: 100, generate: { g in
            g.array(1...4) { g in (fails: g.bool(0.4), requests: g.bool()) }
        }) { specs in
            let (bus, sandbox) = self.makeBus()
            defer { bus.stopAll(); sandbox.cleanup() }
            let registry = ConnectorRegistry()
            let connector = PropertyConnector(id: Self.connectorId, failures: [])
            registry.register(connector)
            let manager = AppRuntimeManager(connectorRegistry: registry)
            // Apps that start come first: a failing app stops the start loop.
            let ordered = specs.sorted { !$0.fails && $1.fails }
            let apps = ordered.enumerated().map { index, spec in
                PropertyApp(id: "app-\(index)", failsToStart: spec.fails, requestsOnStart: spec.requests,
                            subscriptions: [.input(Self.inputName), .connector(Self.connectorId)])
            }
            apps.forEach(manager.register)
            // A later failure meets the apps already running.
            do { try manager.start(bus: bus) } catch {}
            self.publish(bus, count: 1)
            connector.onEvent?(AgentEvent(hookEventName: "Notification", sessionId: "s"))
            let running = Set(manager.runningApps.map(\.id))
            for app in apps {
                let isRunning = running.contains(app.id)
                try expectEqual(isRunning, !app.failsToStart, "\(app.id) running")
                try expectEqual(app.received, isRunning ? 1 : 0, "inputs of \(app.id)")
                try expectEqual(app.connectorEvents, isRunning ? 1 : 0, "connector events of \(app.id)")
                if !isRunning {
                    try expect(!manager.activeMascotRequests.contains { $0.source == app.id }, "failed \(app.id) holds a mascot request")
                }
            }
            try expectEqual(registry.ownerCount(connectorId: Self.connectorId), running.count, "connector owners")
            manager.stop()
            self.publish(bus, count: 1)
            connector.onEvent?(AgentEvent(hookEventName: "Notification", sessionId: "s"))
            for app in apps {
                let wasRunning = running.contains(app.id)
                try expectEqual(app.received, wasRunning ? 1 : 0, "inputs of \(app.id) after stop")
                try expectEqual(app.connectorEvents, wasRunning ? 1 : 0, "connector events of \(app.id) after stop")
            }
            try expect(manager.activeMascotRequests.isEmpty, "mascot requests after stop")
            try expectEqual(registry.ownerCount(connectorId: Self.connectorId), 0, "connector owners after stop")
        }
    }

    // RUNTIME-05 (masko-desktop 188639e, 416f4d0, 16849fa): two queues on one SQLite file made inserts fail silently.
    func testStoresOnOneDatabaseShareItsQueueAndEveryWriteIsReadBack() throws {
        let sandbox = TestSandbox()
        defer { sandbox.cleanup() }
        forAll(runs: 25, generate: { g in g.array(1...12) { g in (toast: g.bool(), tokens: g.int(1...500)) } }) { writes in
            let database = AppDatabase(directory: sandbox.directory.appendingPathComponent(UUID().uuidString))
            let notifications = NotificationStore(database: database)
            defer { notifications.stopTimers() }
            let ledger = TokenLedger(database: database)
            let session = "s-\(UUID().uuidString.prefix(6))"
            for write in writes {
                if write.toast {
                    notifications.controlNotificationChannel.showToast(title: "Done", sourceId: "claude-code", duration: 30)
                } else {
                    ledger.record(event: AgentEvent(hookEventName: "Stop", sessionId: session, source: "test", inputTokens: write.tokens, outputTokens: 1))
                }
            }
            let toasts = writes.filter(\.toast).count
            let tokens = writes.filter { !$0.toast }.map { $0.tokens + 1 }.reduce(0, +)
            let rows = try database.dbQueue.read { db in
                (try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM notifications") ?? 0,
                 try Int.fetchOne(db, sql: "SELECT COALESCE(SUM(input_tokens + output_tokens), 0) FROM token_events WHERE session_id = ?", arguments: [session]) ?? 0)
            }
            try expectEqual(rows.0, toasts, "notification rows in the shared database")
            try expectEqual(rows.1, tokens, "token rows in the shared database")
            try expectEqual(ledger.tokensForSession(session), tokens, "tokens read back")
            try expectEqual(TokenLedger(database: database).tokensForSession(session), tokens, "tokens read by a second ledger")
        }
    }

    // RUNTIME-06 (masko-desktop b70ec0a, 9f5845b, efe8dbb, 468daf7, 7e8c746): toast expiry depended on real time.
    func testWithAnInjectedClockEveryToastExpiresOnceAtItsLifetimeAndNeverBefore() {
        enum Step { case show(duration: Int, key: Int?), dismiss(Int), wait(Int) }
        forAll(runs: 300, generate: { g in
            g.array(1...14) { g -> Step in
                switch g.int(0..<6) {
                case 0, 1, 2: return .show(duration: g.int(1...10), key: g.optional(0.3) { $0.int(0...1) })
                case 3: return .dismiss(g.int(0...6))
                default: return .wait(g.int(1...6))
                }
            }
        }) { steps in
            var now = Date(timeIntervalSince1970: 50_000)
            var timers: [(deadline: Date, fire: () -> Void, cancelled: Bool)] = []
            let registry = ToastRuntimeRegistry(now: { now }, scheduleExpiry: { delay, fire in
                let index = timers.count
                timers.append((now.addingTimeInterval(delay), fire, false))
                return { timers[index].cancelled = true }
            })
            var expired: [UUID: Date] = [:]
            var shown: [(id: UUID, at: Date, duration: Double)] = []
            var ended: Set<UUID> = []
            func advance(to target: Date) throws {
                while let next = timers.indices.filter({ !timers[$0].cancelled && timers[$0].deadline <= target })
                    .min(by: { timers[$0].deadline < timers[$1].deadline }) {
                    timers[next].cancelled = true
                    now = timers[next].deadline
                    timers[next].fire()
                }
                now = target
            }
            for step in steps {
                switch step {
                case let .show(duration, key):
                    let id = UUID()
                    let before = Set(registry.toasts.keys)
                    registry.show(Self.toast(id: id, duration: Double(duration), key: key.map { "k\($0)" })) { expiredId in
                        XCTAssertNil(expired[expiredId], "toast expired twice")
                        expired[expiredId] = now
                        _ = registry.dismiss(id: expiredId)
                    }
                    ended.formUnion(before.subtracting(registry.toasts.keys))
                    shown.append((id, now, Double(duration)))
                    let state = try XCTUnwrap(registry.toasts[id])
                    try expectEqual(state.expiresAt, now.addingTimeInterval(Double(duration)), "expiry time")
                case let .dismiss(index):
                    guard !shown.isEmpty else { continue }
                    let id = shown[index % shown.count].id
                    if registry.dismiss(id: id) { ended.insert(id) }
                case let .wait(seconds):
                    try advance(to: now.addingTimeInterval(Double(seconds)))
                }
            }
            try advance(to: now.addingTimeInterval(20))
            for toast in shown {
                if ended.contains(toast.id) {
                    try expect(expired[toast.id] == nil, "a dismissed or replaced toast expired")
                } else {
                    let at = try XCTUnwrap(expired[toast.id], "toast never expired")
                    try expectEqual(at, toast.at.addingTimeInterval(toast.duration), "expired at the wrong time")
                }
            }
            try expect(registry.toasts.isEmpty, "toasts left after every lifetime")
        }
    }

    private static func toast(id: UUID, duration: Double, key: String?) -> ToastNotificationDelivery {
        ToastNotificationDelivery(
            message: NotificationMessage(
                id: id, kind: .toast, category: .pluginNotification, priority: .normal, source: .unknown,
                sourceId: "prop", title: "t", body: nil, createdAt: Date(), isRead: true, readAt: Date(),
                resolution: .allowed, resolvedAt: Date(), snoozedUntil: nil, archivedAt: nil, isActive: false,
                payloadType: PayloadType.toast, payload: nil
            ),
            sessionId: nil, duration: duration, dedupeKey: key, lifecycleIdentity: nil
        )
    }
}

/// A system app that counts what reaches it.
@MainActor
private final class PropertyApp: MaskoSystemApp {
    let id: String
    let subscriptions: [MaskoAppSubscription]
    let failsToStart: Bool
    private let available: Bool
    private let requestsOnStart: Bool
    private(set) var starts = 0
    private(set) var stops = 0
    private(set) var received = 0
    private(set) var connectorEvents = 0

    init(
        id: String,
        available: Bool = true,
        failsToStart: Bool = false,
        requestsOnStart: Bool = false,
        subscriptions: [MaskoAppSubscription] = [.input("system::battery")]
    ) {
        self.id = id
        self.available = available
        self.failsToStart = failsToStart
        self.requestsOnStart = requestsOnStart
        self.subscriptions = subscriptions
    }

    func isAvailable() -> Bool { available }

    func start(context: AppRuntimeContext) throws {
        starts += 1
        if requestsOnStart {
            context.mascot.behavior(.working, priority: 50, mode: .background, dedupeKey: "work")
        }
        if failsToStart { throw PropertyFailure(message: "start failed") }
    }

    func stop() { stops += 1 }

    func onInput(_ name: String, value: ConditionValue, context: AppRuntimeContext) { received += 1 }

    func onConnectorEvent(_ event: AgentEvent, from connectorId: String, context: AppRuntimeContext) { connectorEvents += 1 }
}

/// A connector whose start fails on the given attempts.
@MainActor
private final class PropertyConnector: AgentEventConnector, InteractionConnector {
    let id: String
    var onEvent: ((AgentEvent) -> Void)?
    var onInteraction: ((ConnectorInteraction) async -> Void)?
    private let failures: [Bool]
    private(set) var starts = 0
    private(set) var stops = 0

    init(id: String, failures: [Bool]) {
        self.id = id
        self.failures = failures
    }

    func failed(attempt: Int) -> Bool {
        attempt - 1 < failures.count && failures[attempt - 1]
    }

    func start() throws {
        starts += 1
        if failed(attempt: starts) { throw PropertyFailure(message: "connector start failed") }
    }

    func stop() { stops += 1 }
}
