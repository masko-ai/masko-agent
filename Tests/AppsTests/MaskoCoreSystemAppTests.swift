import Foundation
import Testing
@testable import masko

@Suite("MaskoCoreSystemApp")
@MainActor
struct MaskoCoreSystemAppTests {
    @Test("desktop interactions subscribe to every touch input")
    func subscribesToDesktopInteractionInputs() {
        let app = MaskoCoreSystemApp()

        #expect(app.subscriptions == [
            .input(MaskoCoreSystemApp.grabbingInputName),
            .input(MaskoCoreSystemApp.droppedInputName),
            .input(MaskoCoreSystemApp.pickedUpInputName),
            .input(MaskoCoreSystemApp.hoveringInputName),
            .input(MaskoCoreSystemApp.heldShakingInputName),
        ])
    }

    private func makeContext(
        onHaptic: @escaping (HapticFeedbackStyle, String?) -> Void = { _, _ in }
    ) -> AppRuntimeContext {
        AppRuntimeContext(
            mascot: MascotContext(),
            interactions: .noop,
            haptics: HapticsContext(_play: { style, key in
                onHaptic(style, key)
                return true
            }),
            agent: .noop
        )
    }

    private func makeBus() -> (EventBus, TestSandbox) {
        let sandbox = TestSandbox()
        let notifications = NotificationStore(storageDirectory: sandbox.directory)
        let sessions = SessionStore()
        let bus = ControlSurfaceTestFactory.eventBus(notifications: notifications, sessions: sessions)
        return (bus, sandbox)
    }

    private func waitUntil(
        // Generous deadline: the app's settle-delay Tasks (50ms) can lag far
        // behind wall-clock when the full suite runs in parallel. Passing
        // tests return early, so only genuine failures pay the wait.
        timeoutNanoseconds: UInt64 = 10_000_000_000,
        _ predicate: @escaping @MainActor () -> Bool
    ) async {
        let deadline = ContinuousClock.now + .nanoseconds(Int64(timeoutNanoseconds))
        while ContinuousClock.now < deadline {
            if predicate() { return }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
    }

    @Test("grabbing raw input immediately requests held contact when graph supports it")
    func grabbingImmediatelyRequestsHeldContactWhenSupported() throws {
        let app = MaskoCoreSystemApp()
        let manager = AppRuntimeManager(onMascotSupportsInput: { name in
            name == MascotBehaviorFamily.heldContact.inputName ||
                name == MascotBehaviorFamily.rest.inputName
        })
        manager.register(app)

        let (bus, sandbox) = makeBus()
        defer { bus.stopAll(); sandbox.cleanup() }

        var latest: [String: ConditionValue] = [:]
        var latestMetadata: [String: [String: String]] = [:]
        bus.subscribe(stage: .resolved, name: nil) { input in
            guard let value = input.value else { return }
            latest[input.name] = value
            latestMetadata[input.name] = input.metadata
        }

        try manager.start(bus: bus)

        bus.publish(MascotInput(
            stage: .raw,
            name: MaskoCoreSystemApp.grabbingInputName,
            value: .bool(true),
            source: "environment"
        ))

        #expect(latest["behavior::heldContact"]?.boolValue == true)
        #expect(latest["behavior::interact"] == nil)
        #expect(latestMetadata["behavior::heldContact"]?["routing.delivery"] == "reflex")
        #expect(latestMetadata["behavior::heldContact"]?["routing.entry"] == "startTargetLoop")
        #expect(latest["behavior::priority"]?.doubleValue == 64)
    }

    @Test("picked up raw input requests held contact when graph supports it")
    func pickedUpRequestsHeldContactWhenSupported() throws {
        let app = MaskoCoreSystemApp()
        let manager = AppRuntimeManager(onMascotSupportsInput: { name in
            name == MascotBehaviorFamily.heldContact.inputName ||
                name == MascotBehaviorFamily.rest.inputName
        })
        manager.register(app)

        let (bus, sandbox) = makeBus()
        defer { bus.stopAll(); sandbox.cleanup() }

        var latest: [String: ConditionValue] = [:]
        var latestMetadata: [String: [String: String]] = [:]
        bus.subscribe(stage: .resolved, name: nil) { input in
            guard let value = input.value else { return }
            latest[input.name] = value
            latestMetadata[input.name] = input.metadata
        }

        try manager.start(bus: bus)

        bus.publish(MascotInput(
            stage: .raw,
            name: MaskoCoreSystemApp.grabbingInputName,
            value: .bool(true),
            source: "environment"
        ))

        #expect(latest["behavior::heldContact"]?.boolValue == true)
        #expect(latest["behavior::interact"] == nil)
        #expect(latestMetadata["behavior::heldContact"]?["loopExitMode"] == "immediate")
        #expect(latestMetadata["behavior::heldContact"]?["routing.delivery"] == "reflex")
        #expect(latestMetadata["behavior::heldContact"]?["routing.entry"] == "startTargetLoop")
        #expect(latest["behavior::exclusive"]?.boolValue == true)
        #expect(latest["behavior::priority"]?.doubleValue == 64)
    }

    @Test("picked up raw input still requests held contact when graph is missing it")
    func pickedUpRequestsMissingHeldContactForSuggestion() throws {
        let app = MaskoCoreSystemApp()
        var unsupported: [MascotRequestedInput] = []
        let manager = AppRuntimeManager(
            onMascotSupportsInput: { name in
                name == MascotBehaviorFamily.rest.inputName
            },
            onUnsupportedMascotPerformance: { request, _ in
                unsupported.append(request)
            }
        )
        manager.register(app)

        let (bus, sandbox) = makeBus()
        defer { bus.stopAll(); sandbox.cleanup() }

        try manager.start(bus: bus)

        bus.publish(MascotInput(
            stage: .raw,
            name: MaskoCoreSystemApp.pickedUpInputName,
            value: .bool(true),
            source: "environment"
        ))

        #expect(unsupported.map(\.name) == ["behavior::heldContact"])
        #expect(unsupported.first?.appId == "masko-core")
        #expect(unsupported.first?.inputLifetime == .held)
    }

    @Test("releasing grab clears held contact behavior")
    func releaseClearsHeldContactBehavior() throws {
        let app = MaskoCoreSystemApp()
        let manager = AppRuntimeManager(onMascotSupportsInput: { name in
            name == MascotBehaviorFamily.heldContact.inputName ||
                name == MascotBehaviorFamily.rest.inputName
        })
        manager.register(app)

        let (bus, sandbox) = makeBus()
        defer { bus.stopAll(); sandbox.cleanup() }

        var latest: [String: ConditionValue] = [:]
        var latestMetadata: [String: [String: String]] = [:]
        bus.subscribe(stage: .resolved, name: nil) { input in
            guard let value = input.value else { return }
            latest[input.name] = value
            latestMetadata[input.name] = input.metadata
        }

        try manager.start(bus: bus)

        bus.publish(MascotInput(
            stage: .raw,
            name: MaskoCoreSystemApp.pickedUpInputName,
            value: .bool(true),
            source: "environment"
        ))
        bus.publish(MascotInput(
            stage: .raw,
            name: MaskoCoreSystemApp.grabbingInputName,
            value: .bool(false),
            source: "environment"
        ))

        #expect(latest["behavior::heldContact"]?.boolValue == false)
        #expect(latest["behavior::rest"]?.boolValue == true)
        #expect(latest["behavior::exclusive"]?.boolValue == true)
        #expect(latest["behavior::priority"]?.doubleValue == 70)
    }

    @Test("drop without pickup does not request rest transition")
    func dropWithoutPickupDoesNotRequestRestTransition() throws {
        let app = MaskoCoreSystemApp()
        let manager = AppRuntimeManager()
        manager.register(app)

        let (bus, sandbox) = makeBus()
        defer { bus.stopAll(); sandbox.cleanup() }

        var latest: [String: ConditionValue] = [:]
        var latestMetadata: [String: [String: String]] = [:]
        bus.subscribe(stage: .resolved, name: nil) { input in
            guard let value = input.value else { return }
            latest[input.name] = value
            latestMetadata[input.name] = input.metadata
        }

        try manager.start(bus: bus)

        bus.publish(MascotInput(
            stage: .raw,
            name: MaskoCoreSystemApp.droppedInputName,
            value: .bool(true),
            source: "environment"
        ))

        #expect(latest["behavior::rest"] == nil)
        #expect(latest["behavior::priority"] == nil)
    }

    @Test("dropping picked up mascot requests cleanup rest transition")
    func dropAfterPickupRequestsReflexRestTransition() throws {
        let app = MaskoCoreSystemApp()
        let manager = AppRuntimeManager(onMascotSupportsInput: { name in
            name == MascotBehaviorFamily.heldContact.inputName ||
                name == MascotBehaviorFamily.rest.inputName
        })
        manager.register(app)

        let (bus, sandbox) = makeBus()
        defer { bus.stopAll(); sandbox.cleanup() }

        var latest: [String: ConditionValue] = [:]
        var latestMetadata: [String: [String: String]] = [:]
        bus.subscribe(stage: .resolved, name: nil) { input in
            guard let value = input.value else { return }
            latest[input.name] = value
            latestMetadata[input.name] = input.metadata
        }

        try manager.start(bus: bus)

        bus.publish(MascotInput(
            stage: .raw,
            name: MaskoCoreSystemApp.pickedUpInputName,
            value: .bool(true),
            source: "environment"
        ))
        bus.publish(MascotInput(
            stage: .raw,
            name: MaskoCoreSystemApp.droppedInputName,
            value: .bool(true),
            source: "environment"
        ))

        #expect(latest["behavior::rest"]?.boolValue == true)
        #expect(latestMetadata["behavior::rest"]?["loopExitMode"] == "immediate")
        #expect(latestMetadata["behavior::rest"]?["routing.delivery"] == "responsive")
        #expect(latestMetadata["behavior::rest"]?["routing.entry"] == "followPath")
        #expect(latest["behavior::exclusive"]?.boolValue == true)
        #expect(latest["behavior::priority"]?.doubleValue == 70)
    }

    @Test("drop release wins while clearing active grab")
    func dropReleaseWinsWhileClearingActiveGrab() throws {
        let app = MaskoCoreSystemApp()
        let manager = AppRuntimeManager(onMascotSupportsInput: { name in
            name == MascotBehaviorFamily.heldContact.inputName ||
                name == MascotBehaviorFamily.rest.inputName
        })
        manager.register(app)

        let (bus, sandbox) = makeBus()
        defer { bus.stopAll(); sandbox.cleanup() }

        var latest: [String: ConditionValue] = [:]
        var latestMetadata: [String: [String: String]] = [:]
        var resolvedInputs: [MascotInput] = []
        bus.subscribe(stage: .resolved, name: nil) { input in
            guard let value = input.value else { return }
            resolvedInputs.append(input)
            latest[input.name] = value
            latestMetadata[input.name] = input.metadata
        }

        try manager.start(bus: bus)

        bus.publish(MascotInput(
            stage: .raw,
            name: MaskoCoreSystemApp.pickedUpInputName,
            value: .bool(true),
            source: "environment"
        ))
        bus.publish(MascotInput(
            stage: .raw,
            name: MaskoCoreSystemApp.droppedInputName,
            value: .bool(true),
            source: "environment"
        ))

        #expect(latest["behavior::heldContact"]?.boolValue == false)
        #expect(latest["behavior::rest"]?.boolValue == true)
        let heldContactClear = try #require(resolvedInputs.first { input in
            input.name == "behavior::heldContact" && input.value?.boolValue == false
        })
        let releaseRest = try #require(resolvedInputs.first { input in
            input.name == "behavior::rest" && input.value?.boolValue == true
        })
        #expect(heldContactClear.metadata[MascotResolvedFrameMetadata.id] == releaseRest.metadata[MascotResolvedFrameMetadata.id])
        #expect(latestMetadata["behavior::rest"]?["routing.delivery"] == "responsive")
        #expect(latestMetadata["behavior::rest"]?["routing.entry"] == "followPath")
        #expect(latest["behavior::exclusive"]?.boolValue == true)
    }

    @Test("held shaking requests held shake above held contact")
    func heldShakingRequestsHeldShakeAboveHeldContact() throws {
        let app = MaskoCoreSystemApp()
        let manager = AppRuntimeManager(onMascotSupportsInput: { name in
            name == MascotBehaviorFamily.heldContact.inputName ||
                name == MascotBehaviorFamily.heldShake.inputName ||
                name == MascotBehaviorFamily.rest.inputName
        })
        manager.register(app)

        let (bus, sandbox) = makeBus()
        defer { bus.stopAll(); sandbox.cleanup() }

        var latest: [String: ConditionValue] = [:]
        var latestMetadata: [String: [String: String]] = [:]
        bus.subscribe(stage: .resolved, name: nil) { input in
            guard let value = input.value else { return }
            latest[input.name] = value
            latestMetadata[input.name] = input.metadata
        }

        try manager.start(bus: bus)

        bus.publish(MascotInput(
            stage: .raw,
            name: MaskoCoreSystemApp.grabbingInputName,
            value: .bool(true),
            source: "environment"
        ))
        bus.publish(MascotInput(
            stage: .raw,
            name: MaskoCoreSystemApp.heldShakingInputName,
            value: .bool(true),
            source: "environment"
        ))

        #expect(latest["behavior::heldShake"]?.boolValue == true)
        #expect(latest["behavior::heldContact"]?.boolValue == false)
        #expect(latestMetadata["behavior::heldShake"]?["routing.delivery"] == "reflex")
        #expect(latestMetadata["behavior::heldShake"]?["routing.entry"] == "startTargetLoop")
        #expect(latest["behavior::priority"]?.doubleValue == 74)
    }

    @Test("missing held shake is observed after its request wins")
    func missingHeldShakeReachesDownstreamSuggestionBoundary() throws {
        let app = MaskoCoreSystemApp()
        var unsupported: [MascotRequestedInput] = []
        let manager = AppRuntimeManager(
            onMascotSupportsInput: { name in
                name == MascotBehaviorFamily.heldContact.inputName ||
                    name == MascotBehaviorFamily.rest.inputName
            },
            onUnsupportedMascotPerformance: { request, _ in
                unsupported.append(request)
            }
        )
        manager.register(app)

        let (bus, sandbox) = makeBus()
        defer { bus.stopAll(); sandbox.cleanup() }
        try manager.start(bus: bus)

        bus.publish(MascotInput(
            stage: .raw,
            name: MaskoCoreSystemApp.grabbingInputName,
            value: .bool(true),
            source: "environment"
        ))
        bus.publish(MascotInput(
            stage: .raw,
            name: MaskoCoreSystemApp.heldShakingInputName,
            value: .bool(true),
            source: "environment"
        ))

        #expect(unsupported.map(\.name) == ["behavior::heldShake"])
        #expect(unsupported.first?.appId == "masko-core")
    }

    @Test("held shaking is ignored before a grab is active")
    func heldShakingIgnoredBeforeGrabIsActive() throws {
        let app = MaskoCoreSystemApp()
        let manager = AppRuntimeManager(onMascotSupportsInput: { name in
            name == MascotBehaviorFamily.heldShake.inputName
        })
        manager.register(app)

        let (bus, sandbox) = makeBus()
        defer { bus.stopAll(); sandbox.cleanup() }

        var latest: [String: ConditionValue] = [:]
        bus.subscribe(stage: .resolved, name: nil) { input in
            guard let value = input.value else { return }
            latest[input.name] = value
        }

        try manager.start(bus: bus)

        bus.publish(MascotInput(
            stage: .raw,
            name: MaskoCoreSystemApp.heldShakingInputName,
            value: .bool(true),
            source: "environment"
        ))

        #expect(latest["behavior::heldShake"] == nil)
    }

    @Test("held shaking false returns to held contact while still grabbed")
    func heldShakingFalseReturnsToHeldContact() async throws {
        let app = MaskoCoreSystemApp()
        let manager = AppRuntimeManager(onMascotSupportsInput: { name in
            name == MascotBehaviorFamily.heldContact.inputName ||
                name == MascotBehaviorFamily.heldShake.inputName ||
                name == MascotBehaviorFamily.rest.inputName
        })
        manager.register(app)

        let (bus, sandbox) = makeBus()
        defer { bus.stopAll(); sandbox.cleanup() }

        var latest: [String: ConditionValue] = [:]
        var latestMetadata: [String: [String: String]] = [:]
        bus.subscribe(stage: .resolved, name: nil) { input in
            guard let value = input.value else { return }
            latest[input.name] = value
            latestMetadata[input.name] = input.metadata
        }

        try manager.start(bus: bus)

        bus.publish(MascotInput(
            stage: .raw,
            name: MaskoCoreSystemApp.grabbingInputName,
            value: .bool(true),
            source: "environment"
        ))
        bus.publish(MascotInput(
            stage: .raw,
            name: MaskoCoreSystemApp.heldShakingInputName,
            value: .bool(true),
            source: "environment"
        ))
        bus.publish(MascotInput(
            stage: .raw,
            name: MaskoCoreSystemApp.heldShakingInputName,
            value: .bool(false),
            source: "environment"
        ))

        await waitUntil {
            latest["behavior::heldShake"]?.boolValue == false &&
                latest["behavior::heldContact"]?.boolValue == true &&
                latestMetadata["behavior::heldContact"]?["routing.delivery"] == "responsive"
        }

        #expect(latest["behavior::heldShake"]?.boolValue == false)
        #expect(latest["behavior::heldContact"]?.boolValue == true)
        #expect(latestMetadata["behavior::heldContact"]?["routing.delivery"] == "responsive")
        #expect(latestMetadata["behavior::heldContact"]?["routing.entry"] == "startEntryTransition")
    }

    @Test("release during held shake end cancels held contact return")
    func releaseDuringHeldShakeEndCancelsHeldContactReturn() async throws {
        let app = MaskoCoreSystemApp()
        let manager = AppRuntimeManager(onMascotSupportsInput: { name in
            name == MascotBehaviorFamily.heldContact.inputName ||
                name == MascotBehaviorFamily.heldShake.inputName ||
                name == MascotBehaviorFamily.rest.inputName
        })
        manager.register(app)

        let (bus, sandbox) = makeBus()
        defer { bus.stopAll(); sandbox.cleanup() }

        var heldContactEvents: [Bool] = []
        var latest: [String: ConditionValue] = [:]
        bus.subscribe(stage: .resolved, name: nil) { input in
            guard let value = input.value else { return }
            latest[input.name] = value
            if input.name == MascotBehaviorFamily.heldContact.inputName {
                heldContactEvents.append(value.boolValue)
            }
        }

        try manager.start(bus: bus)

        bus.publish(MascotInput(
            stage: .raw,
            name: MaskoCoreSystemApp.grabbingInputName,
            value: .bool(true),
            source: "environment"
        ))
        bus.publish(MascotInput(
            stage: .raw,
            name: MaskoCoreSystemApp.heldShakingInputName,
            value: .bool(true),
            source: "environment"
        ))
        bus.publish(MascotInput(
            stage: .raw,
            name: MaskoCoreSystemApp.heldShakingInputName,
            value: .bool(false),
            source: "environment"
        ))
        bus.publish(MascotInput(
            stage: .raw,
            name: MaskoCoreSystemApp.grabbingInputName,
            value: .bool(false),
            source: "environment"
        ))

        try await Task.sleep(nanoseconds: 80_000_000)

        #expect(latest["behavior::rest"]?.boolValue == true)
        #expect(latest["behavior::heldShake"]?.boolValue == false)
        #expect(latest["behavior::heldContact"]?.boolValue == false)
        #expect(heldContactEvents.first == true)
        #expect(heldContactEvents.dropFirst().allSatisfy { $0 == false })
    }

    @Test("hover requests sustained pointer hover behavior")
    func hoverRequestsSustainedPointerHoverBehavior() throws {
        let app = MaskoCoreSystemApp()
        let manager = AppRuntimeManager(onMascotSupportsInput: { name in
            name == MascotBehaviorFamily.pointerHover.inputName ||
                name == MascotBehaviorFamily.rest.inputName
        })
        manager.register(app)

        let (bus, sandbox) = makeBus()
        defer { bus.stopAll(); sandbox.cleanup() }

        var latest: [String: ConditionValue] = [:]
        var latestMetadata: [String: [String: String]] = [:]
        bus.subscribe(stage: .resolved, name: nil) { input in
            guard let value = input.value else { return }
            latest[input.name] = value
            latestMetadata[input.name] = input.metadata
        }

        try manager.start(bus: bus)

        bus.publish(MascotInput(
            stage: .raw,
            name: MaskoCoreSystemApp.hoveringInputName,
            value: .bool(true),
            source: "environment"
        ))

        #expect(latest["behavior::pointerHover"]?.boolValue == true)
        #expect(latestMetadata["behavior::pointerHover"]?["routing.delivery"] == "responsive")
        #expect(latestMetadata["behavior::pointerHover"]?["routing.entry"] == "followPath")
        #expect(latestMetadata["behavior::pointerHover"]?["loopExitMode"] == "immediate")
        #expect(latest["behavior::exclusive"]?.boolValue == true)
        #expect(latest["behavior::priority"]?.doubleValue == 62)

        bus.publish(MascotInput(
            stage: .raw,
            name: MaskoCoreSystemApp.hoveringInputName,
            value: .bool(false),
            source: "environment"
        ))

        #expect(latest["behavior::pointerHover"]?.boolValue == false)
        #expect(latest["behavior::rest"]?.boolValue == true)
    }

    @Test("hover falls back to held notice hover action for legacy graphs")
    func hoverFallsBackToHeldNoticeHoverAction() throws {
        let app = MaskoCoreSystemApp()
        let manager = AppRuntimeManager(onMascotSupportsInput: { name in
            name == "action::noticeHover"
        })
        manager.register(app)

        let (bus, sandbox) = makeBus()
        defer { bus.stopAll(); sandbox.cleanup() }

        var latest: [String: ConditionValue] = [:]
        var latestMetadata: [String: [String: String]] = [:]
        bus.subscribe(stage: .resolved, name: nil) { input in
            guard let value = input.value else { return }
            latest[input.name] = value
            latestMetadata[input.name] = input.metadata
        }

        try manager.start(bus: bus)

        bus.publish(MascotInput(
            stage: .raw,
            name: MaskoCoreSystemApp.hoveringInputName,
            value: .bool(true),
            source: "environment"
        ))

        #expect(latest["action::noticeHover"]?.boolValue == true)
        #expect(latestMetadata["action::noticeHover"]?["routing.delivery"] == "responsive")
        #expect(latestMetadata["action::noticeHover"]?["routing.entry"] == "followPath")
        #expect(latestMetadata["action::noticeHover"]?["priority"] == "62.0")
        #expect(latestMetadata["action::noticeHover"]?["inputLifetime"] == "held")

        bus.publish(MascotInput(
            stage: .raw,
            name: MaskoCoreSystemApp.hoveringInputName,
            value: .bool(false),
            source: "environment"
        ))

        #expect(latest["action::noticeHover"]?.boolValue == false)
    }

    @Test("pickup raw input plays one haptic by default")
    func pickupPlaysOneHapticByDefault() async throws {
        let app = MaskoCoreSystemApp(hapticRepeatInterval: 0.02)
        var haptics: [(HapticFeedbackStyle, String?)] = []
        let context = makeContext { style, key in haptics.append((style, key)) }

        app.onInput(MaskoCoreSystemApp.grabbingInputName, value: .bool(true), context: context)
        try await Task.sleep(nanoseconds: 120_000_000)

        #expect(haptics.count == 1)
        #expect(haptics.first?.0 == .confirm)
        #expect(haptics.first?.1 == "pickup-threshold")
    }

    @Test("continuous grab haptics repeat until release when enabled")
    func continuousGrabHapticsRepeatUntilReleaseWhenEnabled() async throws {
        let app = MaskoCoreSystemApp(
            hapticRepeatInterval: 0.02,
            isContinuousGrabHapticsEnabled: { true },
            makeHapticRepeatTask: { _, haptics in
                haptics.play(.confirm, key: "pickup-hold")
                return Task {
                    while !Task.isCancelled {
                        try? await Task.sleep(nanoseconds: 1_000_000_000)
                    }
                }
            }
        )
        var haptics: [(HapticFeedbackStyle, String?)] = []
        let context = makeContext { style, key in haptics.append((style, key)) }

        app.onInput(MaskoCoreSystemApp.grabbingInputName, value: .bool(true), context: context)

        #expect(haptics.count >= 2)
        #expect(haptics.first?.0 == .confirm)
        #expect(haptics.first?.1 == "pickup-threshold")
        #expect(haptics.contains { $0.0 == .confirm && $0.1 == "pickup-hold" })

        app.onInput(MaskoCoreSystemApp.grabbingInputName, value: .bool(false), context: context)
        let countAfterRelease = haptics.count
        try await Task.sleep(nanoseconds: 35_000_000)

        #expect(haptics.count == countAfterRelease)
    }
}
