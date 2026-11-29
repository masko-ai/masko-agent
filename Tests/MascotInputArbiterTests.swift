import Foundation
import Testing
@testable import masko

@MainActor
struct MascotInputArbiterTests {
    @Test func attentionRequestSuppressesWorkingThenClearRestoresWorking() {
        let recorder = InputRecorder()
        let arbiter = MascotInputArbiter(publish: recorder.publish)

        arbiter.upsert(
            MascotRequestedInput(
                id: "work",
                source: "agent",
                target: .behavior(.working),
                priority: 60
            )
        )
        #expect(recorder.latest["behavior::working"]?.boolValue == true)

        arbiter.upsert(
            MascotRequestedInput(
                id: "attention",
                source: "agent",
                target: .behavior(.attention),
                mode: .interrupt,
                priority: 95
            )
        )
        #expect(recorder.latest["behavior::attention"]?.boolValue == true)
        #expect(recorder.latest["behavior::working"]?.boolValue == false)
        #expect(recorder.latest["behavior::exclusive"]?.boolValue == true)

        arbiter.clear(id: "attention")

        #expect(recorder.latest["behavior::attention"]?.boolValue == false)
        #expect(recorder.latest["behavior::working"]?.boolValue == true)
        #expect(recorder.latest["behavior::priority"]?.doubleValue == 60)
    }

    @Test func interruptActionBeatsHigherPriorityBackgroundBehavior() {
        let recorder = InputRecorder()
        let arbiter = capabilityAwareArbiter(
            recorder: recorder,
            supportsInput: { $0 == "behavior::celebrate" || $0 == "action::boop" }
        )

        arbiter.upsert(
            MascotRequestedInput(
                id: "celebrate",
                source: "codex",
                target: .behavior(.celebrate),
                priority: 90
            )
        )
        #expect(recorder.latest["behavior::celebrate"]?.boolValue == true)

        arbiter.upsert(
            MascotRequestedInput(
                id: "boop",
                source: "masko-core",
                target: .action("boop"),
                mode: .interrupt,
                priority: 86,
                inputLifetime: .held
            )
        )

        #expect(recorder.latest["action::boop"]?.boolValue == true)
    }

    @Test func sourceDedupeKeyReplacesPreviousRequest() {
        let recorder = InputRecorder()
        let arbiter = MascotInputArbiter(publish: recorder.publish)

        arbiter.upsert(
            MascotRequestedInput(
                id: "first",
                source: "pomodoro",
                target: .behavior(.focus),
                mode: .exclusive,
                priority: 80,
                dedupeKey: "timer"
            )
        )
        arbiter.upsert(
            MascotRequestedInput(
                id: "second",
                source: "pomodoro",
                target: .behavior(.ambient),
                priority: 20,
                dedupeKey: "timer"
            )
        )

        #expect(Set(arbiter.activeRequestedInputs.map(\.id)) == ["second"])
        #expect(recorder.latest["behavior::focus"]?.boolValue == false)
        #expect(recorder.latest["behavior::ambient"]?.boolValue == true)
    }

    @Test func targetEqualityDistinguishesKindAndName() {
        #expect(MascotInputTarget.behavior(.working) == .behavior(.working))
        #expect(MascotInputTarget.behavior(.working) != .behavior(.focus))
        #expect(MascotInputTarget.action("wave") == .action("wave"))
        #expect(MascotInputTarget.action("wave") != .action("boop"))
        #expect(MascotInputTarget.behavior(.focus) != .action("focus"))
    }

    @Test func requestedInputMetadataUsesRoutingPolicyLoopExitMode() {
        let request = MascotRequestedInput(
            source: "test",
            target: .behavior(.heldContact),
            loopExitMode: .afterLoop,
            routingPolicy: MascotRoutingPolicy(delivery: .reflex, entry: .startTargetLoop),
            priority: 64
        )

        #expect(request.loopExitMode == .immediate)
        #expect(request.inputMetadata["loopExitMode"] == "immediate")
        #expect(request.inputMetadata["routing.delivery"] == "reflex")
        #expect(request.inputMetadata["routing.entry"] == "startTargetLoop")
    }

    @Test func expiredRequestPublishesFallbackRestState() {
        let now = Date()
        let recorder = InputRecorder()
        let arbiter = MascotInputArbiter(publish: recorder.publish)

        arbiter.upsert(
            MascotRequestedInput(
                id: "attention",
                source: "agent",
                target: .behavior(.attention),
                mode: .interrupt,
                priority: 95,
                expiresAt: now.addingTimeInterval(1)
            ),
            now: now
        )
        #expect(recorder.latest["behavior::attention"]?.boolValue == true)

        arbiter.expire(now: now.addingTimeInterval(2))
        arbiter.publishResolved(now: now.addingTimeInterval(2))

        #expect(arbiter.activeRequestedInputs.isEmpty)
        #expect(recorder.latest["behavior::attention"]?.boolValue == false)
        #expect(recorder.latest["behavior::rest"]?.boolValue == true)
        #expect(recorder.latest["behavior::ambient"]?.boolValue == false)
        #expect(recorder.latest["behavior::priority"]?.doubleValue == 0)
    }

    @Test func actionRequestPublishesTrueThenFalseOnce() {
        let recorder = InputRecorder()
        let channel = MascotInputChannel(
            publish: recorder.publish,
            supportsInput: { $0 == "action::wave" }
        )
        var scheduledExpiry: (@MainActor () -> Void)?
        let arbiter = MascotInputArbiter(
            resolvedInputSink: channel,
            expiryScheduler: { _, _, fire in
                scheduledExpiry = fire
                return Task {}
            }
        )
        let now = Date()

        arbiter.upsert(
            MascotRequestedInput(
                id: "wave",
                source: "test",
                target: .action("wave"),
                priority: 50,
                expiresAt: now.addingTimeInterval(0.35)
            ),
            now: now
        )
        scheduledExpiry?()

        #expect(recorder.actionEvents.map(\.name) == ["action::wave", "action::wave"])
        #expect(recorder.actionEvents.map { $0.value.boolValue } == [true, false])
        #expect(arbiter.activeRequestedInputs.isEmpty)
    }

    @Test func clearingActionsForMascotSwitchPreservesPortableBehaviors() {
        let recorder = InputRecorder()
        let channel = MascotInputChannel(
            publish: recorder.publish,
            supportsInput: { $0 == "action::wave" || $0 == "behavior::working" }
        )
        let arbiter = MascotInputArbiter(resolvedInputSink: channel)

        arbiter.upsert(MascotRequestedInput(
            id: "work",
            source: "agent",
            target: .behavior(.working),
            priority: 60
        ))
        arbiter.upsert(MascotRequestedInput(
            id: "wave",
            source: "water",
            target: .action("wave"),
            mode: .interrupt,
            priority: 80
        ))

        arbiter.runtimeMascotDidCommit()

        #expect(arbiter.activeRequestedInputs.map(\.id) == ["work"])
        #expect(recorder.latest["action::wave"]?.boolValue == false)
        #expect(recorder.latest["behavior::working"]?.boolValue == true)
    }

    @Test func arbiterDelegatesInputDeliveryToChannel() {
        let recorder = InputRecorder()
        let channel = MascotInputChannel(
            publish: recorder.publish,
            supportsInput: { $0 == "action::wave" }
        )
        let arbiter = MascotInputArbiter(resolvedInputSink: channel)

        arbiter.upsert(
            MascotRequestedInput(
                id: "wave",
                source: "test",
                target: .action("wave"),
                priority: 50
            )
        )

        #expect(recorder.actionEvents.map(\.name) == ["action::wave"])
    }

    @Test func lowerPriorityActionDoesNotSuppressCurrentBehavior() {
        let recorder = InputRecorder()
        let channel = MascotInputChannel(
            publish: recorder.publish,
            supportsInput: { $0 == "action::wave" || $0 == "behavior::working" || $0 == "behavior::rest" }
        )
        let arbiter = MascotInputArbiter(resolvedInputSink: channel)

        arbiter.upsert(
            MascotRequestedInput(
                id: "work",
                source: "agent",
                target: .behavior(.working),
                priority: 60
            )
        )
        arbiter.upsert(
            MascotRequestedInput(
                id: "wave",
                source: "test",
                target: .action("wave"),
                priority: 50
            )
        )

        #expect(!recorder.events.contains { $0.name == "action::wave" })
        #expect(recorder.latest["behavior::working"]?.boolValue == true)
    }

    @Test func higherPriorityActionSuppressesCurrentBehaviorUntilItClears() {
        let recorder = InputRecorder()
        let channel = MascotInputChannel(
            publish: recorder.publish,
            supportsInput: { $0 == "action::wave" || $0 == "behavior::working" || $0 == "behavior::rest" }
        )
        var scheduledExpiry: (@MainActor () -> Void)?
        let arbiter = MascotInputArbiter(
            resolvedInputSink: channel,
            expiryScheduler: { _, _, fire in
                scheduledExpiry = fire
                return Task {}
            }
        )
        let now = Date()

        arbiter.upsert(
            MascotRequestedInput(
                id: "work",
                source: "agent",
                target: .behavior(.working),
                priority: 60
            )
        )
        arbiter.upsert(
            MascotRequestedInput(
                id: "wave",
                source: "test",
                target: .action("wave"),
                priority: 70,
                expiresAt: now.addingTimeInterval(0.35)
            ),
            now: now
        )

        #expect(recorder.latest["action::wave"]?.boolValue == true)
        #expect(recorder.latest["behavior::working"]?.boolValue == false)
        #expect(recorder.latest["behavior::rest"]?.boolValue == true)

        scheduledExpiry?()

        #expect(recorder.latest["action::wave"]?.boolValue == false)
        #expect(recorder.latest["behavior::working"]?.boolValue == true)
    }

    @Test func heldActionStaysActiveUntilAppClearsRequest() {
        let recorder = InputRecorder()
        let channel = MascotInputChannel(
            publish: recorder.publish,
            supportsInput: { $0 == "action::idleHandstand" }
        )
        let arbiter = MascotInputArbiter(resolvedInputSink: channel)

        arbiter.upsert(
            MascotRequestedInput(
                id: "handstand",
                source: "ko",
                target: .action("idleHandstand"),
                priority: 29,
                inputLifetime: .held
            )
        )

        #expect(arbiter.activeRequestedInputs.map(\.id) == ["handstand"])
        #expect(recorder.latest["action::idleHandstand"]?.boolValue == true)

        arbiter.clear(id: "handstand")

        #expect(arbiter.activeRequestedInputs.isEmpty)
        #expect(recorder.latest["action::idleHandstand"]?.boolValue == false)
    }

    @Test func heldActionSuppressesBehaviorUntilActionClears() {
        let recorder = InputRecorder()
        let channel = MascotInputChannel(
            publish: recorder.publish,
            supportsInput: { $0 == "action::idleHandstand" || $0 == "behavior::working" || $0 == "behavior::rest" }
        )
        let arbiter = MascotInputArbiter(resolvedInputSink: channel)

        arbiter.upsert(
            MascotRequestedInput(
                id: "work",
                source: "agent",
                target: .behavior(.working),
                priority: 60
            )
        )
        arbiter.upsert(
            MascotRequestedInput(
                id: "handstand",
                source: "ko",
                target: .action("idleHandstand"),
                priority: 70,
                inputLifetime: .held
            )
        )

        #expect(recorder.latest["action::idleHandstand"]?.boolValue == true)
        #expect(recorder.latest["behavior::working"]?.boolValue == false)
        #expect(recorder.latest["behavior::rest"]?.boolValue == true)

        arbiter.clear(id: "work")

        #expect(recorder.latest["behavior::working"]?.boolValue == false)
        #expect(recorder.latest["behavior::rest"]?.boolValue == true)
        #expect(recorder.latest["action::idleHandstand"]?.boolValue == true)

        arbiter.clear(id: "handstand")

        #expect(recorder.latest["action::idleHandstand"]?.boolValue == false)
        #expect(recorder.latest["behavior::rest"]?.boolValue == true)
    }

    @Test func unsupportedActionIsDroppedLikeUnsupportedBehavior() {
        let recorder = InputRecorder()
        var unsupported: [MascotRequestedInput] = []
        let arbiter = capabilityAwareArbiter(
            recorder: recorder,
            supportsInput: { $0 == "behavior::celebrate" || $0 == "behavior::rest" },
            onUnsupportedPerformance: { unsupported.append($0) }
        )

        arbiter.upsert(
            MascotRequestedInput(
                id: "wave",
                source: "test",
                target: .action("wave"),
                priority: 50,
                inputLifetime: .pulse
            )
        )

        #expect(!recorder.events.contains { $0.name == "action::wave" })
        #expect(recorder.latest["behavior::celebrate"]?.boolValue == false)
        #expect(recorder.latest["behavior::rest"]?.boolValue == true)
        #expect(arbiter.activeRequestedInputs.map(\.id) == ["wave"])
        #expect(arbiter.resolvedWinner?.actionName == "wave")
        #expect(arbiter.activeRequestedInputs.first?.family == nil)
        #expect(arbiter.activeRequestedInputs.first?.inputLifetime == .pulse)
        #expect(unsupported.map(\.id) == ["wave"])
    }

    @Test func unsupportedActionRemainsObservableForMissingPerformanceWork() {
        let recorder = InputRecorder()
        var unsupported: [MascotRequestedInput] = []
        let arbiter = capabilityAwareArbiter(
            recorder: recorder,
            supportsInput: { $0 == "behavior::working" },
            onUnsupportedPerformance: { unsupported.append($0) }
        )

        arbiter.upsert(
            MascotRequestedInput(
                id: "boop",
                source: "masko-core",
                target: .action("boop"),
                priority: 86
            )
        )

        #expect(recorder.actionEvents.isEmpty)
        #expect(arbiter.activeRequestedInputs.map(\.id) == ["boop"])
        #expect(arbiter.resolvedWinner?.actionName == "boop")
        #expect(unsupported.map(\.id) == ["boop"])
    }

    @Test func unsupportedBehaviorDoesNotSuppressRest() {
        let recorder = InputRecorder()
        var unsupported: [MascotRequestedInput] = []
        let arbiter = capabilityAwareArbiter(
            recorder: recorder,
            supportsInput: { $0 != "behavior::waiting" },
            onUnsupportedPerformance: { unsupported.append($0) }
        )

        arbiter.upsert(
            MascotRequestedInput(
                id: "compact",
                source: "agent",
                target: .behavior(.waiting),
                priority: 64
            )
        )

        #expect(arbiter.activeRequestedInputs.map(\.id) == ["compact"])
        #expect(arbiter.resolvedWinner?.id == "compact")
        #expect(unsupported.map(\.id) == ["compact"])
        #expect(recorder.latest["behavior::waiting"] == nil)
        #expect(recorder.latest["behavior::rest"]?.boolValue == true)
        #expect(recorder.latest["behavior::ambient"]?.boolValue == false)
        #expect(recorder.latest["behavior::hasActive"]?.boolValue == false)
        #expect(recorder.latest["behavior::priority"]?.doubleValue == 0)
    }

    @Test func unsupportedFocusAndAmbientRequestsAreProjectedToRestAfterArbitration() {
        let recorder = InputRecorder()
        let arbiter = capabilityAwareArbiter(
            recorder: recorder,
            supportsInput: { inputName in
                inputName != "behavior::focus" && inputName != "behavior::ambient"
            }
        )

        arbiter.upsert(
            MascotRequestedInput(
                id: "focus",
                source: "focus-system",
                target: .behavior(.focus),
                priority: 50
            )
        )
        arbiter.upsert(
            MascotRequestedInput(
                id: "ambient",
                source: "focus-system",
                target: .behavior(.ambient),
                priority: 30
            )
        )

        #expect(Set(arbiter.activeRequestedInputs.map(\.id)) == ["focus", "ambient"])
        #expect(Set(arbiter.activeRequestedInputs.compactMap(\.family)) == [.focus, .ambient])
        #expect(arbiter.resolvedWinner?.id == "focus")
        #expect(recorder.latest["behavior::focus"] == nil)
        #expect(recorder.latest["behavior::ambient"] == nil)
        #expect(recorder.latest["behavior::rest"]?.boolValue == true)
        #expect(recorder.latest["behavior::hasActive"]?.boolValue == false)
        #expect(recorder.latest["behavior::priority"]?.doubleValue == 0)
    }

    @Test func supportedFocusAndAmbientRequestsAreDeliveredWhenCanvasSupportsThem() {
        let recorder = InputRecorder()
        let arbiter = capabilityAwareArbiter(
            recorder: recorder,
            supportsInput: { inputName in
                inputName == "behavior::focus" || inputName == "behavior::ambient"
            }
        )

        arbiter.upsert(
            MascotRequestedInput(
                id: "ambient",
                source: "focus-system",
                target: .behavior(.ambient),
                priority: 30
            )
        )
        arbiter.upsert(
            MascotRequestedInput(
                id: "focus",
                source: "focus-system",
                target: .behavior(.focus),
                priority: 50
            )
        )

        #expect(Set(arbiter.activeRequestedInputs.compactMap(\.family)) == [.focus, .ambient])
        #expect(recorder.latest["behavior::ambient"]?.boolValue == false)
        #expect(recorder.latest["behavior::focus"]?.boolValue == true)
        #expect(recorder.latest["behavior::hasActive"]?.boolValue == true)
        #expect(recorder.latest["behavior::priority"]?.doubleValue == 50)
    }

    @Test func ttlActivelyExpiresWithoutCallerDrivenPublish() async throws {
        let recorder = InputRecorder()
        var scheduledExpiry: (@MainActor () -> Void)?
        let arbiter = MascotInputArbiter(
            publish: recorder.publish,
            expiryScheduler: { _, _, fire in
                scheduledExpiry = fire
                return Task {}
            }
        )

        arbiter.upsert(
            MascotRequestedInput(
                id: "focus",
                source: "timer",
                target: .behavior(.focus),
                mode: .exclusive,
                priority: 80,
                expiresAt: Date().addingTimeInterval(0.03)
            )
        )
        #expect(recorder.latest["behavior::focus"]?.boolValue == true)

        scheduledExpiry?()

        #expect(arbiter.activeRequestedInputs.isEmpty)
        #expect(recorder.latest["behavior::focus"]?.boolValue == false)
        #expect(recorder.latest["behavior::rest"]?.boolValue == true)
    }

    @Test func clearBySourceAndDedupeKeyPublishesResolvedState() {
        let recorder = InputRecorder()
        let arbiter = MascotInputArbiter(publish: recorder.publish)

        arbiter.upsert(
            MascotRequestedInput(
                id: "focus",
                source: "pomodoro",
                target: .behavior(.focus),
                mode: .exclusive,
                priority: 80,
                dedupeKey: "timer"
            )
        )
        #expect(recorder.latest["behavior::focus"]?.boolValue == true)

        arbiter.clear(source: "pomodoro", dedupeKey: "timer")

        #expect(arbiter.activeRequestedInputs.isEmpty)
        #expect(recorder.latest["behavior::focus"]?.boolValue == false)
        #expect(recorder.latest["behavior::rest"]?.boolValue == true)
    }

    @Test func clearSourceRemovesAllSourceRequestsAndPublishesNextWinner() {
        let recorder = InputRecorder()
        let arbiter = MascotInputArbiter(publish: recorder.publish)

        arbiter.upsert(
            MascotRequestedInput(
                id: "focus",
                source: "pomodoro",
                target: .behavior(.focus),
                mode: .exclusive,
                priority: 80
            )
        )
        arbiter.upsert(
            MascotRequestedInput(
                id: "work",
                source: "agent",
                target: .behavior(.working),
                priority: 60
            )
        )
        #expect(recorder.latest["behavior::focus"]?.boolValue == true)

        arbiter.clear(source: "pomodoro")

        #expect(Set(arbiter.activeRequestedInputs.map(\.id)) == ["work"])
        #expect(recorder.latest["behavior::focus"]?.boolValue == false)
        #expect(recorder.latest["behavior::working"]?.boolValue == true)
        #expect(recorder.latest["behavior::priority"]?.doubleValue == 60)
    }
}

@MainActor
private func capabilityAwareArbiter(
    recorder: InputRecorder,
    supportsInput: @escaping (String) -> Bool,
    onUnsupportedPerformance: @escaping (MascotRequestedInput) -> Void = { _ in }
) -> MascotInputArbiter {
    let channel = MascotInputChannel(
        publish: recorder.publish,
        supportsInput: supportsInput,
        onUnsupportedPerformance: onUnsupportedPerformance
    )
    return MascotInputArbiter(resolvedInputSink: channel)
}

@MainActor
private final class InputRecorder {
    private(set) var events: [(name: String, value: ConditionValue)] = []
    private(set) var latest: [String: ConditionValue] = [:]

    var actionEvents: [(name: String, value: ConditionValue)] {
        events.filter { $0.name.hasPrefix(MascotCanvasInput.Action.prefix) }
    }

    func publish(_ input: MascotInput) {
        guard let value = input.value else { return }
        events.append((name: input.name, value: value))
        latest[input.name] = value
    }
}
