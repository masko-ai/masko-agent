import Foundation
import Testing
@testable import masko

@MainActor
struct MascotInputChannelTests {
    @Test func publishResolvedActionEmitsTrueThenClearsWhenWinnerChanges() {
        let recorder = InputRecorder()
        let channel = MascotInputChannel(publish: recorder.publish)

        channel.publishResolvedInputs(actionDecision(name: "wave"))

        #expect(recorder.actionEvents.map(\.name) == ["action::wave"])
        #expect(recorder.actionEvents.map { $0.value.boolValue } == [true])

        channel.publishResolvedInputs(emptyDecision())

        #expect(recorder.actionEvents.map(\.name) == ["action::wave", "action::wave"])
        #expect(recorder.actionEvents.map { $0.value.boolValue } == [true, false])
        #expect(recorder.metadata["action::wave"]?["inputLifetime"] == MascotInputLifetime.held.rawValue)
    }

    @Test func publishResolvedActionClearsPreviousActionWithPreviousMetadata() {
        let recorder = InputRecorder()
        let channel = MascotInputChannel(publish: recorder.publish)

        channel.publishResolvedInputs(actionDecision(name: "wave", inputLifetime: .held))
        channel.publishResolvedInputs(actionDecision(name: "sipCoffee", inputLifetime: .pulse))

        #expect(recorder.actionEvents.map(\.name) == ["action::wave", "action::sipCoffee", "action::wave"])
        #expect(recorder.actionEvents.map { $0.value.boolValue } == [true, true, false])
        #expect(recorder.metadata["action::wave"]?["inputLifetime"] == MascotInputLifetime.held.rawValue)
        #expect(recorder.metadata["action::sipCoffee"]?["inputLifetime"] == MascotInputLifetime.pulse.rawValue)
    }

    @Test func publishResolvedActionDoesNotDoublePrefixActionName() {
        let recorder = InputRecorder()
        let channel = MascotInputChannel(publish: recorder.publish)

        channel.publishResolvedInputs(actionDecision(name: "action::sipCoffee"))
        channel.publishResolvedInputs(emptyDecision())

        #expect(recorder.actionEvents.map(\.name) == ["action::sipCoffee", "action::sipCoffee"])
        #expect(recorder.actionEvents.map { $0.value.boolValue } == [true, false])
    }

    @Test func publishResolvedActionClearsCurrentBehaviorInSameFrame() {
        let recorder = InputRecorder()
        let channel = MascotInputChannel(publish: recorder.publish)
        let behaviorSnapshot = MascotBehaviorResolver.resolve(requestedInputs: [
            MascotRequestedBehaviorInput(family: .working, priority: 60)
        ])

        channel.publishBehaviorInputs(behaviorSnapshot)
        let firstPublishEventCount = recorder.events.count

        channel.publishResolvedInputs(actionDecision(name: "wave"))
        let actionPublishEvents = Array(recorder.events.dropFirst(firstPublishEventCount))

        #expect(actionPublishEvents.contains { $0.name == "action::wave" && $0.value.boolValue })
        #expect(actionPublishEvents.contains { $0.name == "behavior::working" && !$0.value.boolValue })
        #expect(actionPublishEvents.contains { $0.name == "behavior::rest" && $0.value.boolValue })
        #expect(recorder.latest["behavior::working"]?.boolValue == false)
    }

    @Test func mascotInputChannelPublishesBehaviorInputs() {
        let recorder = InputRecorder()
        let channel = MascotInputChannel(publish: recorder.publish)
        let decision = MascotBehaviorResolver.resolve(requestedInputs: [
            MascotRequestedBehaviorInput(family: .attention, priority: 95, mode: .interrupt)
        ])

        channel.publishBehaviorInputs(decision)

        #expect(recorder.latest["behavior::attention"]?.boolValue == true)
        #expect(recorder.latest["behavior::hasActive"]?.boolValue == true)
        #expect(recorder.latest["behavior::priority"]?.doubleValue == 95)
    }

    @Test func mascotInputChannelPublishesWinnerLoopExitModeMetadata() {
        let recorder = InputRecorder()
        let channel = MascotInputChannel(publish: recorder.publish)
        let decision = MascotBehaviorResolver.resolve(requestedInputs: [
            MascotRequestedBehaviorInput(
                family: .celebrate,
                priority: 95,
                mode: .interrupt,
                loopExitMode: .immediate
            )
        ])

        channel.publishBehaviorInputs(decision)

        #expect(recorder.metadata["behavior::celebrate"]?["loopExitMode"] == "immediate")
    }

    @Test func mascotInputChannelPublishesWinnerMotionSpeedMetadata() {
        let recorder = InputRecorder()
        let channel = MascotInputChannel(publish: recorder.publish)
        let decision = MascotBehaviorResolver.resolve(requestedInputs: [
            MascotRequestedBehaviorInput(
                family: .rhythm,
                priority: 40,
                payload: MascotBehaviorPayload(motion: MascotBehaviorMotion(speed: 0.85))
            )
        ])

        channel.publishBehaviorInputs(decision)

        #expect(recorder.metadata["behavior::rhythm"]?["motion.speed"] == "0.85")
        #expect(recorder.latest["behavior::rhythm"]?.boolValue == true)
    }

    @Test func mascotInputChannelTagsResolvedBehaviorInputsWithResolvedFrameMetadata() {
        let recorder = InputRecorder()
        let channel = MascotInputChannel(publish: recorder.publish)
        let decision = MascotBehaviorResolver.resolve(requestedInputs: [
            MascotRequestedBehaviorInput(family: .working, priority: 60)
        ])

        channel.publishBehaviorInputs(decision)

        let behaviorEvents = recorder.events.filter { $0.name.hasPrefix(MascotCanvasInput.Behavior.prefix) }
        let frameIds = Set(behaviorEvents.compactMap { recorder.metadata[$0.name]?[MascotResolvedFrameMetadata.id] })

        #expect(frameIds.count == 1)
        #expect(recorder.metadata["behavior::working"]?[MascotResolvedFrameMetadata.evaluationInput] == "behavior::working")
        #expect(recorder.metadata["behavior::rest"]?[MascotResolvedFrameMetadata.evaluationInput] == "behavior::working")
        #expect(recorder.metadata["behavior::working"]?[MascotResolvedFrameMetadata.winner] == "behavior::working")
    }

    @Test func resolvedFramePromotesWinningRequestAndAppIdentity() {
        let recorder = InputRecorder()
        let channel = MascotInputChannel(publish: recorder.publish)

        channel.publishResolvedInputs(actionDecision(name: "drinkWater", appId: "water"))

        let metadata = recorder.metadata["action::drinkWater"]
        #expect(metadata?[MascotResolvedFrameMetadata.requestId] == "drinkWater")
        #expect(metadata?[MascotResolvedFrameMetadata.appId] == "water")
        #expect(recorder.appIds["action::drinkWater"] == "water")
    }

    @Test func resolvedFrameCarriesTheCompleteDecisionTrace() {
        let recorder = InputRecorder()
        let channel = MascotInputChannel(publish: recorder.publish)
        let request = MascotRequestedInput(
            id: "working-request",
            source: "focus-app",
            appId: "focus-app",
            target: .action("intenseFireWorking"),
            priority: 82
        )
        channel.publishResolvedInputs(MascotResolvedInputFrame(
            activeRequestedInputs: [request],
            winner: request,
            suppressed: [],
            behaviorSnapshot: MascotBehaviorResolver.resolve(requestedInputs: [])
        ))

        let metadata = recorder.metadata["action::intenseFireWorking"]
        #expect(metadata?[MascotResolvedFrameMetadata.requestId] == "working-request")
        #expect(metadata?[MascotResolvedFrameMetadata.inputSource] == "focus-app")
        // With no rewriting stage, the resolution is the frame itself.
        #expect(metadata?[MascotResolvedFrameMetadata.resolutionId] != nil)
        #expect(metadata?[MascotResolvedFrameMetadata.resolutionId] == metadata?[MascotResolvedFrameMetadata.id])
        #expect(metadata?[MascotResolvedFrameMetadata.requestedInput] == "action::intenseFireWorking")
        #expect(metadata?[MascotResolvedFrameMetadata.deliveredInput] == "action::intenseFireWorking")
        #expect(metadata?.keys.contains { $0.hasPrefix("personality.") } == false)
    }

    @Test func mascotInputChannelIncrementsResolvedFrameSequence() {
        let recorder = InputRecorder()
        let channel = MascotInputChannel(publish: recorder.publish)

        channel.publishBehaviorInputs(MascotBehaviorResolver.resolve(requestedInputs: [
            MascotRequestedBehaviorInput(family: .heldShake, priority: 74)
        ]))
        let firstSequence = recorder.metadata["behavior::heldShake"]?[MascotResolvedFrameMetadata.sequence]

        channel.publishBehaviorInputs(MascotBehaviorResolver.resolve(requestedInputs: [
            MascotRequestedBehaviorInput(family: .heldContact, priority: 64)
        ]))
        let secondSequence = recorder.metadata["behavior::heldContact"]?[MascotResolvedFrameMetadata.sequence]

        #expect(firstSequence == "1")
        #expect(secondSequence == "2")
    }

    @Test func behaviorResolverCarriesOnlyWinningPayload() {
        let decision = MascotBehaviorResolver.resolve(requestedInputs: [
            MascotRequestedBehaviorInput(
                family: .working,
                priority: 60,
                payload: MascotBehaviorPayload(motion: MascotBehaviorMotion(speed: 1.25))
            ),
            MascotRequestedBehaviorInput(
                family: .rhythm,
                priority: 40,
                payload: MascotBehaviorPayload(motion: MascotBehaviorMotion(speed: 0.75))
            )
        ])

        #expect(decision.winner?.family == .working)
        #expect(decision.winner?.payload?.motion?.speed == 1.25)
    }

    @Test func mascotInputChannelPublishesCompleteBehaviorSnapshotOnSubsequentPublish() {
        let recorder = InputRecorder()
        let channel = MascotInputChannel(publish: recorder.publish)

        channel.publishBehaviorInputs(MascotBehaviorResolver.resolve(requestedInputs: [
            MascotRequestedBehaviorInput(family: .ambient, priority: 20)
        ]))
        let firstPublishEventCount = recorder.events.count

        channel.publishBehaviorInputs(MascotBehaviorResolver.resolve(requestedInputs: [
            MascotRequestedBehaviorInput(family: .working, priority: 60)
        ]))
        let secondPublishEvents = Array(recorder.events.dropFirst(firstPublishEventCount))

        #expect(secondPublishEvents.contains { $0.name == "behavior::ambient" && $0.value.boolValue == false })
        #expect(secondPublishEvents.contains { $0.name == "behavior::attention" && $0.value.boolValue == false })
        #expect(secondPublishEvents.contains { $0.name == "behavior::focus" && $0.value.boolValue == false })
        #expect(recorder.latest["behavior::working"]?.boolValue == true)
    }

    @Test func sameChannelIdlePublishClearsPreviousTrueBehavior() {
        let recorder = InputRecorder()
        let channel = MascotInputChannel(publish: recorder.publish)

        channel.publishBehaviorInputs(MascotBehaviorResolver.resolve(requestedInputs: [
            MascotRequestedBehaviorInput(family: .working, priority: 60)
        ]))
        channel.publishBehaviorInputs(MascotBehaviorResolver.resolve(requestedInputs: []))

        #expect(recorder.latest["behavior::working"]?.boolValue == false)
        #expect(recorder.latest["behavior::rest"]?.boolValue == true)
        #expect(recorder.latest["behavior::hasActive"]?.boolValue == false)
        #expect(recorder.latest["behavior::priority"]?.doubleValue == 0)
    }

    @Test func recreatedChannelClearsUnknownPreviousBehaviorInputsOnFirstPublish() {
        let recorder = InputRecorder()
        recorder.seed(name: "behavior::working", value: .bool(true))
        let recreatedChannel = MascotInputChannel(publish: recorder.publish)

        recreatedChannel.publishBehaviorInputs(MascotBehaviorResolver.resolve(requestedInputs: []))

        #expect(recorder.latest["behavior::working"]?.boolValue == false)
        #expect(recorder.latest["behavior::rest"]?.boolValue == true)
        #expect(recorder.latest["behavior::hasActive"]?.boolValue == false)
        #expect(recorder.latest["behavior::priority"]?.doubleValue == 0)
        #expect(recorder.events.contains { $0.name == "behavior::working" && $0.value.boolValue == false })
    }

    @Test func mascotInputChannelPublishesActionOnlyWhenSupported() {
        let recorder = InputRecorder()
        let channel = MascotInputChannel(
            publish: recorder.publish,
            supportsInput: { $0 == "action::wave" }
        )

        #expect(channel.supportsAction(named: "wave"))
        #expect(!channel.supportsAction(named: "dance"))

        channel.publishResolvedInputs(actionDecision(name: "wave"))
        channel.publishResolvedInputs(emptyDecision())

        #expect(recorder.actionEvents.map(\.name) == ["action::wave", "action::wave"])
        #expect(recorder.actionEvents.map { $0.value.boolValue } == [true, false])
    }

    @Test func missingCapabilityIsObservedOnlyAfterItIsTheSelectedWinner() {
        let recorder = InputRecorder()
        var observed: [MascotRequestedInput] = []
        let channel = MascotInputChannel(
            publish: recorder.publish,
            supportsInput: { $0 == "behavior::rest" || $0 == "action::wave" },
            onUnsupportedPerformance: { observed.append($0) }
        )
        let missing = MascotRequestedInput(
            id: "drink",
            source: "water",
            appId: "water",
            target: .action("drinkWater"),
            priority: 82
        )
        let supported = MascotRequestedInput(
            id: "wave",
            source: "social",
            target: .action("wave"),
            priority: 90
        )

        channel.publishResolvedInputs(MascotResolvedInputFrame(
            activeRequestedInputs: [missing, supported],
            winner: supported,
            suppressed: [missing],
            behaviorSnapshot: MascotBehaviorResolver.resolve(requestedInputs: [])
        ))
        #expect(observed.isEmpty)

        channel.publishResolvedInputs(MascotResolvedInputFrame(
            activeRequestedInputs: [missing],
            winner: missing,
            suppressed: [],
            behaviorSnapshot: MascotBehaviorResolver.resolve(requestedInputs: [])
        ))

        #expect(observed.map(\.id) == ["drink"])
        #expect(recorder.actionEvents.filter { $0.name == "action::drinkWater" }.isEmpty)
        #expect(recorder.latest["behavior::rest"]?.boolValue == true)
    }

    // Bug c: a reminder asking for an animation the mascot lacks used to
    // blank the mascot to rest and hide the agent's working pose.
    @Test func missingWinnerYieldsToTheNextSupportedRequest() {
        let recorder = InputRecorder()
        var observed: [MascotRequestedInput] = []
        let channel = MascotInputChannel(
            publish: recorder.publish,
            supportsInput: { $0 != "action::drinkWater" },
            onUnsupportedPerformance: { observed.append($0) }
        )
        let drink = MascotRequestedInput(
            id: "drink",
            source: "water",
            appId: "water",
            target: .action("drinkWater"),
            priority: 82
        )
        let working = MascotRequestedInput(
            id: "working",
            source: "claude-code",
            appId: "claude-code",
            target: .behavior(.working),
            priority: 60
        )

        channel.publishResolvedInputs(MascotResolvedInputFrame(
            activeRequestedInputs: [drink, working],
            winner: drink,
            suppressed: [working],
            behaviorSnapshot: MascotBehaviorResolver.resolve(requestedInputs: [])
        ))

        #expect(observed.map(\.id) == ["drink"])
        #expect(recorder.actionEvents.filter { $0.name == "action::drinkWater" }.isEmpty)
        #expect(recorder.latest["behavior::working"]?.boolValue == true)
        #expect(recorder.latest["behavior::rest"]?.boolValue == false)
        #expect(recorder.appIds["behavior::working"] == "claude-code")
        #expect(recorder.metadata["behavior::working"]?[MascotResolvedFrameMetadata.requestId] == "working")
    }

    @Test func missingInterruptYieldsByTheSameRankingAsTheArbiter() {
        let recorder = InputRecorder()
        let channel = MascotInputChannel(
            publish: recorder.publish,
            supportsInput: { $0 != "behavior::celebrate" }
        )
        let cheer = MascotRequestedInput(
            id: "cheer",
            source: "work-with-me",
            target: .behavior(.celebrate),
            mode: .interrupt,
            priority: 86
        )
        let focus = MascotRequestedInput(
            id: "focus",
            source: "break",
            target: .behavior(.focus),
            mode: .interrupt,
            priority: 50
        )
        let activity = MascotRequestedInput(
            id: "activity",
            source: "work-with-me",
            target: .action("relaxedLaptopTyping"),
            priority: 70
        )

        channel.publishResolvedInputs(MascotResolvedInputFrame(
            activeRequestedInputs: [cheer, activity, focus],
            winner: cheer,
            suppressed: [activity, focus],
            behaviorSnapshot: MascotBehaviorResolver.resolve(requestedInputs: [])
        ))

        // A foreground request still beats a higher background one.
        #expect(recorder.latest["behavior::focus"]?.boolValue == true)
        #expect(recorder.actionEvents.isEmpty)

        channel.publishResolvedInputs(MascotResolvedInputFrame(
            activeRequestedInputs: [cheer, activity],
            winner: cheer,
            suppressed: [activity],
            behaviorSnapshot: MascotBehaviorResolver.resolve(requestedInputs: [])
        ))

        #expect(recorder.actionEvents.map(\.name) == ["action::relaxedLaptopTyping"])
        #expect(recorder.latest["behavior::focus"]?.boolValue == false)
    }

    @Test func repeatedDeliveryOfSameMissingWinnerDoesNotRepeatObservation() {
        let recorder = InputRecorder()
        var observed: [MascotRequestedInput] = []
        let channel = MascotInputChannel(
            publish: recorder.publish,
            supportsInput: { $0 == "behavior::rest" },
            onUnsupportedPerformance: { observed.append($0) }
        )
        let decision = actionDecision(name: "drinkWater", appId: "water")

        channel.publishResolvedInputs(decision)
        channel.publishResolvedInputs(decision)

        #expect(observed.map(\.id) == ["drinkWater"])
    }
}

@MainActor
private final class InputRecorder {
    private(set) var events: [(name: String, value: ConditionValue)] = []
    private(set) var latest: [String: ConditionValue] = [:]
    private(set) var metadata: [String: [String: String]] = [:]
    private(set) var appIds: [String: String] = [:]

    var actionEvents: [(name: String, value: ConditionValue)] {
        events.filter { $0.name.hasPrefix(MascotCanvasInput.Action.prefix) }
    }

    func seed(name: String, value: ConditionValue) {
        latest[name] = value
    }

    func publish(_ input: MascotInput) {
        guard let value = input.value else { return }
        events.append((name: input.name, value: value))
        latest[input.name] = value
        metadata[input.name] = input.metadata
        appIds[input.name] = input.appId
    }
}

@MainActor
private func actionDecision(
    name: String,
    appId: String? = nil,
    inputLifetime: MascotInputLifetime = .held,
    behaviorSnapshot: MascotResolvedBehaviorInputs? = nil
) -> MascotResolvedInputFrame {
    let request = MascotRequestedInput(
        id: name,
        source: "test",
        appId: appId,
        target: .action(name),
        priority: 50,
        inputLifetime: inputLifetime
    )
    return MascotResolvedInputFrame(
        activeRequestedInputs: [request],
        winner: request,
        suppressed: [],
        behaviorSnapshot: behaviorSnapshot ?? MascotBehaviorResolver.resolve(requestedInputs: [])
    )
}

@MainActor
private func emptyDecision() -> MascotResolvedInputFrame {
    MascotResolvedInputFrame(
        activeRequestedInputs: [],
        winner: nil,
        suppressed: [],
        behaviorSnapshot: MascotBehaviorResolver.resolve(requestedInputs: [])
    )
}
