import XCTest
@testable import masko

@MainActor
final class AppStoreEnvironmentInputCoordinatorTests: XCTestCase {

    func testEnvironmentInputPublishesThroughBus() async throws {
        let monitor = FakeEnvironmentInputMonitor()
        let bus = FakeMascotInputBus()
        let coordinator = AppStoreEnvironmentInputCoordinator(
            environmentMonitor: monitor,
            bus: bus,
            overlayRuntimeSurface: { nil }
        )

        coordinator.install()

        monitor.emit("activity::isIdle", .bool(true))
        await drainMainActor()

        XCTAssertEqual(bus.publishedInputs, [
            FakeMascotInputBus.Input(stage: .raw, name: "activity::isIdle", value: .bool(true), source: "environment"),
        ])
    }

    func testBusInputForwardsToOverlayRuntimeSurface() async throws {
        let monitor = FakeEnvironmentInputMonitor()
        let bus = FakeMascotInputBus()
        let overlay = FakeMascotOverlayRuntimeSurface()
        let coordinator = AppStoreEnvironmentInputCoordinator(
            environmentMonitor: monitor,
            bus: bus,
            overlayRuntimeSurface: { overlay }
        )

        coordinator.install()

        bus.emit("behavior::working", .bool(true))
        await drainMainActor()

        XCTAssertEqual(overlay.inputs, [
            FakeMascotInputBus.Input(stage: .resolved, name: "behavior::working", value: .bool(true), source: "test"),
        ])
        XCTAssertEqual(Array(bus.publishedInputs.suffix(1)), [
            FakeMascotInputBus.Input(stage: .canvas, name: "behavior::working", value: .bool(true), source: "overlay"),
        ])
    }

    func testRawPlaybackTelemetryIsNotForwardedToOverlayRuntimeSurface() async throws {
        let monitor = FakeEnvironmentInputMonitor()
        let bus = FakeMascotInputBus()
        let overlay = FakeMascotOverlayRuntimeSurface()
        let coordinator = AppStoreEnvironmentInputCoordinator(
            environmentMonitor: monitor,
            bus: bus,
            overlayRuntimeSurface: { overlay }
        )

        coordinator.install()

        bus.emitRaw(MascotRawInput.Mascot.nodeEnteredName("coffee-sip-continuity"), .bool(true))
        await drainMainActor()

        XCTAssertTrue(overlay.inputs.isEmpty)
        XCTAssertFalse(bus.publishedInputs.contains {
            $0.stage == .canvas && $0.name == MascotRawInput.Mascot.nodeEnteredName("coffee-sip-continuity")
        })
    }

    func testBusInputForwardsLoopExitModeToOverlayRuntimeSurface() async throws {
        let monitor = FakeEnvironmentInputMonitor()
        let bus = FakeMascotInputBus()
        let overlay = FakeMascotOverlayRuntimeSurface()
        let coordinator = AppStoreEnvironmentInputCoordinator(
            environmentMonitor: monitor,
            bus: bus,
            overlayRuntimeSurface: { overlay }
        )

        coordinator.install()

        bus.emit(
            "behavior::celebrate",
            .bool(true),
            metadata: ["loopExitMode": MascotBehaviorLoopExitMode.immediate.rawValue]
        )
        await drainMainActor()

        XCTAssertEqual(overlay.loopExitModes, [.immediate])
        XCTAssertEqual(overlay.routingPolicies.last??.delivery, .responsive)
        XCTAssertEqual(overlay.routingPolicies.last??.entry, .followPath)
        XCTAssertEqual(Array(bus.publishedInputs.suffix(1)), [
            FakeMascotInputBus.Input(stage: .canvas, name: "behavior::celebrate", value: .bool(true), source: "overlay"),
        ])
    }

    func testBusInputForwardsRoutingPolicyToOverlayRuntimeSurface() async throws {
        let monitor = FakeEnvironmentInputMonitor()
        let bus = FakeMascotInputBus()
        let overlay = FakeMascotOverlayRuntimeSurface()
        let coordinator = AppStoreEnvironmentInputCoordinator(
            environmentMonitor: monitor,
            bus: bus,
            overlayRuntimeSurface: { overlay }
        )

        coordinator.install()

        bus.emit(
            "behavior::heldContact",
            .bool(true),
            metadata: [
                "routing.delivery": MascotRoutingDelivery.reflex.rawValue,
                "routing.entry": MascotGraphEntryMode.startEntryTransition.rawValue
            ]
        )
        await drainMainActor()

        XCTAssertEqual(overlay.loopExitModes, [.immediate])
        XCTAssertEqual(overlay.routingPolicies.last??.delivery, .reflex)
        XCTAssertEqual(overlay.routingPolicies.last??.entry, .startEntryTransition)
    }

    func testBusInputForwardsMotionPayloadToOverlayRuntimeSurface() async throws {
        let monitor = FakeEnvironmentInputMonitor()
        let bus = FakeMascotInputBus()
        let overlay = FakeMascotOverlayRuntimeSurface()
        let coordinator = AppStoreEnvironmentInputCoordinator(
            environmentMonitor: monitor,
            bus: bus,
            overlayRuntimeSurface: { overlay }
        )

        coordinator.install()

        bus.emit(
            "behavior::rhythm",
            .bool(true),
            metadata: ["motion.speed": "0.85"]
        )
        await drainMainActor()

        XCTAssertEqual(overlay.payloads.last??.motion?.speed, 0.85)
    }

    func testBusInputForwardsInputLifetimeToOverlayRuntimeSurface() async throws {
        let monitor = FakeEnvironmentInputMonitor()
        let bus = FakeMascotInputBus()
        let overlay = FakeMascotOverlayRuntimeSurface()
        let coordinator = AppStoreEnvironmentInputCoordinator(
            environmentMonitor: monitor,
            bus: bus,
            overlayRuntimeSurface: { overlay }
        )

        coordinator.install()

        bus.emit(
            "action::boop",
            .bool(false),
            metadata: ["inputLifetime": MascotInputLifetime.held.rawValue]
        )
        await drainMainActor()

        XCTAssertEqual(overlay.options.last?.inputLifetime, .held)
    }

    func testResolvedFrameForwardsWinningRequestOriginToMascotRuntime() async throws {
        let monitor = FakeEnvironmentInputMonitor()
        let bus = FakeMascotInputBus()
        let overlay = FakeMascotOverlayRuntimeSurface()
        let coordinator = AppStoreEnvironmentInputCoordinator(
            environmentMonitor: monitor,
            bus: bus,
            overlayRuntimeSurface: { overlay }
        )

        coordinator.install()

        let metadata = [
            MascotResolvedFrameMetadata.id: "water-frame",
            MascotResolvedFrameMetadata.evaluationInput: "action::drinkWater",
            MascotResolvedFrameMetadata.winner: "action::drinkWater",
            MascotResolvedFrameMetadata.requestId: "water-request",
            MascotResolvedFrameMetadata.appId: "water",
            MascotResolvedFrameMetadata.inputSource: "water-reminder",
            MascotResolvedFrameMetadata.resolutionId: "water-resolution",
            MascotResolvedFrameMetadata.requestedInput: "behavior::hydrating",
            MascotResolvedFrameMetadata.deliveredInput: "action::drinkWater"
        ]
        bus.emit("action::drinkWater", .bool(true), metadata: metadata)
        await drainMainActor()

        XCTAssertEqual(
            overlay.options.last?.origin,
            MascotInputOrigin(
                requestId: "water-request",
                appId: "water",
                inputSource: "water-reminder",
                resolutionId: "water-resolution",
                requestedInput: "behavior::hydrating",
                deliveredInput: "action::drinkWater"
            )
        )
    }

    func testResolvedFrameAppliesToOverlayAsOneBatch() async throws {
        let monitor = FakeEnvironmentInputMonitor()
        let bus = FakeMascotInputBus()
        let overlay = FakeMascotOverlayRuntimeSurface()
        let coordinator = AppStoreEnvironmentInputCoordinator(
            environmentMonitor: monitor,
            bus: bus,
            overlayRuntimeSurface: { overlay }
        )

        coordinator.install()

        let frameId = UUID().uuidString
        let frameMetadata = [
            MascotResolvedFrameMetadata.id: frameId,
            MascotResolvedFrameMetadata.evaluationInput: "behavior::rest"
        ]
        bus.emit("behavior::heldContact", .bool(false), metadata: frameMetadata)
        bus.emit(
            "behavior::rest",
            .bool(true),
            metadata: frameMetadata.merging([
                "routing.delivery": MascotRoutingDelivery.responsive.rawValue,
                "routing.entry": MascotGraphEntryMode.startEntryTransition.rawValue
            ]) { current, _ in current }
        )
        await drainMainActor()

        XCTAssertEqual(overlay.batches.count, 1)
        XCTAssertEqual(overlay.batches.first, [
            FakeMascotInputBus.Input(stage: .resolved, name: "behavior::heldContact", value: .bool(false), source: "test"),
            FakeMascotInputBus.Input(stage: .resolved, name: "behavior::rest", value: .bool(true), source: "test")
        ])
        XCTAssertEqual(overlay.evaluationInputNames, ["behavior::rest"])
        XCTAssertEqual(overlay.routingPolicies.last??.delivery, .responsive)
        XCTAssertEqual(overlay.routingPolicies.last??.entry, .startEntryTransition)
        XCTAssertEqual(
            bus.publishedInputs.filter { $0.stage == .canvas }.map(\.name),
            ["behavior::heldContact", "behavior::rest"]
        )
    }

    func testResolvedFrameCanBatchActionWithBehaviorSnapshot() async throws {
        let monitor = FakeEnvironmentInputMonitor()
        let bus = FakeMascotInputBus()
        let overlay = FakeMascotOverlayRuntimeSurface()
        let coordinator = AppStoreEnvironmentInputCoordinator(
            environmentMonitor: monitor,
            bus: bus,
            overlayRuntimeSurface: { overlay }
        )

        coordinator.install()

        let frameMetadata = [
            MascotResolvedFrameMetadata.id: "boop-frame",
            MascotResolvedFrameMetadata.sequence: "1",
            MascotResolvedFrameMetadata.evaluationInput: "action::boop",
            MascotResolvedFrameMetadata.winner: "action::boop",
            "routing.delivery": MascotRoutingDelivery.reflex.rawValue,
            "routing.entry": MascotGraphEntryMode.startTargetLoop.rawValue,
            "inputLifetime": MascotInputLifetime.pulse.rawValue
        ]

        bus.emit("behavior::focus", .bool(false), metadata: frameMetadata)
        bus.emit("behavior::rest", .bool(true), metadata: frameMetadata)
        bus.emit("action::boop", .bool(true), metadata: frameMetadata)
        await drainMainActor()

        XCTAssertEqual(overlay.batches.count, 1)
        XCTAssertEqual(overlay.evaluationInputNames, ["action::boop"])
        XCTAssertEqual(overlay.batches.first?.map(\.name), ["behavior::focus", "behavior::rest", "action::boop"])
        XCTAssertEqual(overlay.routingPolicies.last??.delivery, .reflex)
        XCTAssertEqual(overlay.routingPolicies.last??.entry, .startTargetLoop)
        XCTAssertEqual(overlay.options.last?.inputLifetime, .pulse)
    }

    func testOlderResolvedFrameDoesNotFlushAfterNewerFrameSeen() async throws {
        let monitor = FakeEnvironmentInputMonitor()
        let bus = FakeMascotInputBus()
        let overlay = FakeMascotOverlayRuntimeSurface()
        let coordinator = AppStoreEnvironmentInputCoordinator(
            environmentMonitor: monitor,
            bus: bus,
            overlayRuntimeSurface: { overlay }
        )

        coordinator.install()

        let staleShakeFrame = [
            MascotResolvedFrameMetadata.id: "shake-frame",
            MascotResolvedFrameMetadata.sequence: "1",
            MascotResolvedFrameMetadata.evaluationInput: "behavior::heldShake",
            MascotResolvedFrameMetadata.winner: "behavior::heldShake",
            "routing.delivery": MascotRoutingDelivery.reflex.rawValue,
            "routing.entry": MascotGraphEntryMode.startTargetLoop.rawValue
        ]
        let contactFrame = [
            MascotResolvedFrameMetadata.id: "contact-frame",
            MascotResolvedFrameMetadata.sequence: "2",
            MascotResolvedFrameMetadata.evaluationInput: "behavior::heldContact",
            MascotResolvedFrameMetadata.winner: "behavior::heldContact",
            "routing.delivery": MascotRoutingDelivery.responsive.rawValue,
            "routing.entry": MascotGraphEntryMode.startEntryTransition.rawValue
        ]

        var contactClearFrame = contactFrame
        contactClearFrame.removeValue(forKey: MascotResolvedFrameMetadata.winner)

        bus.emit("behavior::heldShake", .bool(true), metadata: staleShakeFrame)
        bus.emit("behavior::heldContact", .bool(true), metadata: contactFrame)
        bus.emit(
            "behavior::heldShake",
            .bool(false),
            metadata: contactClearFrame
        )
        await drainMainActor()

        XCTAssertEqual(overlay.batches.count, 1)
        XCTAssertEqual(overlay.evaluationInputNames, ["behavior::heldContact"])
        XCTAssertEqual(overlay.batches.first?.map(\.name), ["behavior::heldContact", "behavior::heldShake"])
        XCTAssertEqual(overlay.batches.first?.map { $0.value.boolValue }, [true, false])
        XCTAssertEqual(
            bus.publishedInputs.filter { $0.stage == .canvas }.map(\.name),
            ["behavior::heldContact", "behavior::heldShake"]
        )
    }

    func testActionClearIsNotDroppedWhenNewerBehaviorFrameArrivesBeforeFlush() async throws {
        let monitor = FakeEnvironmentInputMonitor()
        let bus = FakeMascotInputBus()
        let overlay = FakeMascotOverlayRuntimeSurface()
        let coordinator = AppStoreEnvironmentInputCoordinator(
            environmentMonitor: monitor,
            bus: bus,
            overlayRuntimeSurface: { overlay }
        )

        coordinator.install()

        let drinkFrame = [
            MascotResolvedFrameMetadata.id: "drink-frame",
            MascotResolvedFrameMetadata.sequence: "1",
            MascotResolvedFrameMetadata.evaluationInput: "action::drinkWater",
            MascotResolvedFrameMetadata.winner: "action::drinkWater",
            "inputLifetime": MascotInputLifetime.held.rawValue
        ]
        bus.emit("behavior::rest", .bool(true), metadata: drinkFrame)
        bus.emit("action::drinkWater", .bool(true), metadata: drinkFrame)
        await drainMainActor()

        let clearFrame = [
            MascotResolvedFrameMetadata.id: "clear-drink-frame",
            MascotResolvedFrameMetadata.sequence: "2",
            MascotResolvedFrameMetadata.evaluationInput: "behavior::rest",
            "inputLifetime": MascotInputLifetime.held.rawValue
        ]
        let celebrateFrame = [
            MascotResolvedFrameMetadata.id: "celebrate-frame",
            MascotResolvedFrameMetadata.sequence: "3",
            MascotResolvedFrameMetadata.evaluationInput: "behavior::celebrate",
            MascotResolvedFrameMetadata.winner: "behavior::celebrate",
            "routing.delivery": MascotRoutingDelivery.responsive.rawValue,
            "routing.entry": MascotGraphEntryMode.startEntryTransition.rawValue
        ]

        bus.emit("action::drinkWater", .bool(false), metadata: clearFrame)
        bus.emit("behavior::celebrate", .bool(true), metadata: celebrateFrame)
        await drainMainActor()

        let deliveredActionValues = overlay.batches
            .flatMap { $0 }
            .filter { $0.name == "action::drinkWater" }
            .map { $0.value.boolValue }

        XCTAssertEqual(deliveredActionValues, [true, false])
    }

    func testStaleActionClearIsDroppedWhenNewerActionValueWasSeen() async throws {
        let monitor = FakeEnvironmentInputMonitor()
        let bus = FakeMascotInputBus()
        let overlay = FakeMascotOverlayRuntimeSurface()
        let coordinator = AppStoreEnvironmentInputCoordinator(
            environmentMonitor: monitor,
            bus: bus,
            overlayRuntimeSurface: { overlay }
        )

        coordinator.install()

        let staleClearFrame = [
            MascotResolvedFrameMetadata.id: "stale-clear-frame",
            MascotResolvedFrameMetadata.sequence: "1",
            MascotResolvedFrameMetadata.evaluationInput: "action::boop",
            "inputLifetime": MascotInputLifetime.held.rawValue
        ]
        let newerActionFrame = [
            MascotResolvedFrameMetadata.id: "newer-action-frame",
            MascotResolvedFrameMetadata.sequence: "2",
            MascotResolvedFrameMetadata.evaluationInput: "action::boop",
            MascotResolvedFrameMetadata.winner: "action::boop",
            "inputLifetime": MascotInputLifetime.held.rawValue
        ]

        bus.emit("action::boop", .bool(false), metadata: staleClearFrame)
        bus.emit("action::boop", .bool(true), metadata: newerActionFrame)
        await drainMainActor()

        let deliveredActionValues = overlay.batches
            .flatMap { $0 }
            .filter { $0.name == "action::boop" }
            .map { $0.value.boolValue }

        XCTAssertEqual(deliveredActionValues, [true])
    }

    func testStartAndStopOwnMonitorLifecycleAndSubscription() {
        let monitor = FakeEnvironmentInputMonitor()
        let bus = FakeMascotInputBus()
        let coordinator = AppStoreEnvironmentInputCoordinator(
            environmentMonitor: monitor,
            bus: bus,
            overlayRuntimeSurface: { nil }
        )

        coordinator.install()
        coordinator.start()

        XCTAssertEqual(monitor.startCount, 1)
        XCTAssertEqual(bus.subscriptions.count, 1)
        XCTAssertNotNil(monitor.onInputChanged)

        coordinator.stop()

        XCTAssertEqual(monitor.stopCount, 1)
        XCTAssertNil(monitor.onInputChanged)
        XCTAssertTrue(bus.subscriptions.isEmpty)
    }

    func testInstallIsIdempotent() {
        let monitor = FakeEnvironmentInputMonitor()
        let bus = FakeMascotInputBus()
        let coordinator = AppStoreEnvironmentInputCoordinator(
            environmentMonitor: monitor,
            bus: bus,
            overlayRuntimeSurface: { nil }
        )

        coordinator.install()
        coordinator.install()

        XCTAssertEqual(bus.subscriptions.count, 1)
    }

    private func drainMainActor() async {
        await Task.yield()
        try? await Task.sleep(nanoseconds: 20_000_000)
        await Task.yield()
    }
}

@MainActor
private final class FakeEnvironmentInputMonitor: EnvironmentInputMonitoring {
    var onInputChanged: ((String, ConditionValue) -> Void)?
    var startCount = 0
    var stopCount = 0

    func start() {
        startCount += 1
    }

    func stop() {
        stopCount += 1
    }

    func emit(_ name: String, _ value: ConditionValue) {
        onInputChanged?(name, value)
    }
}

@MainActor
private final class FakeMascotInputBus: MascotInputBus {
    struct Input: Equatable {
        let stage: MascotInputStage
        let name: String
        let value: ConditionValue
        let source: String?

        static func == (lhs: Input, rhs: Input) -> Bool {
            guard lhs.stage == rhs.stage, lhs.name == rhs.name, lhs.source == rhs.source else { return false }
            switch (lhs.value, rhs.value) {
            case (.bool(let lhs), .bool(let rhs)):
                return lhs == rhs
            case (.number(let lhs), .number(let rhs)):
                return lhs == rhs
            default:
                return false
            }
        }
    }

    private(set) var publishedInputs: [Input] = []
    private(set) var subscriptions: [MascotInputSubscription: (MascotInput) -> Void] = [:]

    func publish(_ input: MascotInput) {
        if let value = input.value {
            publishedInputs.append(Input(stage: input.stage, name: input.name, value: value, source: input.source))
        }
        for (subscription, handler) in subscriptions {
            let stageMatches = subscription.stage == nil || subscription.stage == input.stage
            let nameMatches = subscription.name == nil || subscription.name == input.name
            if stageMatches && nameMatches {
                handler(input)
            }
        }
    }

    func subscribe(
        stage: MascotInputStage?,
        name: String?,
        onInput: @escaping (MascotInput) -> Void
    ) -> MascotInputSubscription {
        let subscription = MascotInputSubscription(stage: stage, name: name)
        subscriptions[subscription] = onInput
        return subscription
    }

    func unsubscribe(_ subscription: MascotInputSubscription) {
        subscriptions[subscription] = nil
    }

    func emit(_ name: String, _ value: ConditionValue) {
        publish(MascotInput(stage: .resolved, name: name, value: value, source: "test"))
    }

    func emitRaw(_ name: String, _ value: ConditionValue) {
        publish(MascotInput(stage: .raw, name: name, value: value, source: "test"))
    }

    func emit(_ name: String, _ value: ConditionValue, metadata: [String: String]) {
        publish(MascotInput(stage: .resolved, name: name, value: value, source: "test", metadata: metadata))
    }
}

@MainActor
private final class FakeMascotOverlayRuntimeSurface: MascotOverlayRuntimeSurface {
    private(set) var inputs: [FakeMascotInputBus.Input] = []
    private(set) var batches: [[FakeMascotInputBus.Input]] = []
    private(set) var evaluationInputNames: [String] = []
    private(set) var loopExitModes: [MascotBehaviorLoopExitMode] = []
    private(set) var routingPolicies: [MascotRoutingPolicy?] = []
    private(set) var payloads: [MascotBehaviorPayload?] = []
    private(set) var options: [MascotOverlayInputOptions] = []

    func handleEventTrigger(_ trigger: MascotRuntimeEventTrigger) {}

    func setMascotInput(
        name: String,
        value: ConditionValue,
        loopExitMode: MascotBehaviorLoopExitMode,
        routingPolicy: MascotRoutingPolicy?,
        payload: MascotBehaviorPayload?,
        options: MascotOverlayInputOptions
    ) {
        inputs.append(FakeMascotInputBus.Input(stage: .resolved, name: name, value: value, source: "test"))
        loopExitModes.append(loopExitMode)
        routingPolicies.append(routingPolicy)
        payloads.append(payload)
        self.options.append(options)
    }

    func setMascotInputs(
        _ updates: [MascotOverlayInputUpdate],
        evaluationInputName: String,
        loopExitMode: MascotBehaviorLoopExitMode,
        routingPolicy: MascotRoutingPolicy?,
        payload: MascotBehaviorPayload?,
        options: MascotOverlayInputOptions
    ) {
        batches.append(updates.map {
            FakeMascotInputBus.Input(stage: .resolved, name: $0.name, value: $0.value, source: "test")
        })
        evaluationInputNames.append(evaluationInputName)
        loopExitModes.append(loopExitMode)
        routingPolicies.append(routingPolicy)
        payloads.append(payload)
        self.options.append(options)
    }

    func refreshMascotInputSnapshot() {}

    func supportsMascotInput(_ name: String) -> Bool {
        false
    }
}
