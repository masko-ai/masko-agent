import Testing
import Foundation
@testable import masko

@Suite("AppRuntimeMascotControl")
@MainActor
struct AppRuntimeMascotControlTests {
    @Test("context behavior routes through mascot input arbiter")
    func behaviorRoutesThroughArbiter() throws {
        var inputs: [String: ConditionValue] = [:]
        let control = AppRuntimeMascotControl(
            publish: { input in
                if let value = input.value {
                    inputs[input.name] = value
                }
            },
            placeMascot: { _, _ in },
            supportsInput: { _ in true }
        )

        let requestId = try #require(control.context(for: "test-app")
            .behavior(.working, priority: 60, mode: .background, dedupeKey: "work"))

        #expect(!requestId.isEmpty)
        #expect(inputs["behavior::working"]?.boolValue == true)
        #expect(inputs["behavior::hasActive"]?.boolValue == true)
        #expect(inputs["behavior::priority"]?.doubleValue == 60)
    }

    @Test("runtime commit reprojects a held behavior against the new capabilities")
    func runtimeCommitReprojectsHeldBehavior() throws {
        var supportsWorking = false
        var unsupported: [MascotRequestedInput] = []
        var workingValues: [Bool] = []
        let control = AppRuntimeMascotControl(
            publish: { input in
                if input.name == "behavior::working",
                   let value = input.value?.boolValue {
                    workingValues.append(value)
                }
            },
            placeMascot: { _, _ in },
            supportsInput: { name in
                name == "behavior::working" && supportsWorking
            },
            onUnsupportedPerformance: { unsupported.append($0) }
        )

        _ = try #require(control.context(for: "codex")
            .behavior(.working, priority: 60, mode: .background, dedupeKey: "work"))
        #expect(unsupported.count == 1)
        #expect(workingValues.last != true)

        supportsWorking = true
        control.runtimeMascotDidCommit()

        #expect(unsupported.count == 1)
        #expect(workingValues.last == true)
    }

    @Test("context behavior clamps motion speed at request boundary")
    func behaviorClampsMotionSpeedAtRequestBoundary() {
        var requestedMetadata: [[String: String]] = []
        let control = AppRuntimeMascotControl(
            publish: { input in
                if input.stage == .requested {
                    requestedMetadata.append(input.metadata)
                }
            },
            placeMascot: { _, _ in },
            supportsInput: { _ in true }
        )
        let mascot = control.context(for: "test-app")

        _ = mascot.behavior(
            .rhythm,
            priority: 40,
            mode: .background,
            payload: MascotBehaviorPayload(motion: MascotBehaviorMotion(speed: 0.01)),
            key: "slow"
        )
        _ = mascot.behavior(
            .rhythm,
            priority: 40,
            mode: .background,
            payload: MascotBehaviorPayload(motion: MascotBehaviorMotion(speed: 8)),
            key: "fast"
        )

        #expect(requestedMetadata[0]["motion.speed"] == "0.2")
        #expect(requestedMetadata[1]["motion.speed"] == "4.0")
    }

    @Test("context behavior publishes routing policy metadata")
    func behaviorPublishesRoutingPolicyMetadata() {
        var requestedMetadata: [[String: String]] = []
        let control = AppRuntimeMascotControl(
            publish: { input in
                if input.stage == .requested {
                    requestedMetadata.append(input.metadata)
                }
            },
            placeMascot: { _, _ in },
            supportsInput: { _ in true }
        )

        _ = control.context(for: "test-app").behavior(
            .heldContact,
            priority: 90,
            mode: .interrupt,
            routingPolicy: MascotRoutingPolicy(delivery: .reflex, entry: .startEntryTransition),
            key: "grab"
        )

        #expect(requestedMetadata.last?["routing.delivery"] == "reflex")
        #expect(requestedMetadata.last?["routing.entry"] == "startEntryTransition")
        #expect(requestedMetadata.last?["loopExitMode"] == "immediate")
    }

    @Test("context action stays active until cleared")
    func actionStaysActiveUntilCleared() throws {
        var actionInputs: [(String, ConditionValue)] = []
        let control = AppRuntimeMascotControl(
            publish: { input in
                if let value = input.value {
                    actionInputs.append((input.name, value))
                }
            },
            placeMascot: { _, _ in },
            supportsInput: { $0 == "action::wave" }
        )

        let requestId = try #require(
            control.context(for: "test-app").action("wave", priority: 50)
        )

        #expect(!requestId.isEmpty)
        let actionOnlyInputs = actionInputs.filter { $0.0.hasPrefix(MascotCanvasInput.Action.prefix) }
        #expect(actionOnlyInputs.map(\.0) == ["action::wave"])
        #expect(actionOnlyInputs.map { $0.1.boolValue } == [true])
    }

    @Test("keyed action clear removes only the owning app request")
    func keyedActionClearIsAppScoped() throws {
        let control = AppRuntimeMascotControl(
            publish: { _ in },
            placeMascot: { _, _ in },
            supportsInput: { _ in true }
        )
        let firstApp = control.context(for: "first-app")
        let secondApp = control.context(for: "second-app")

        _ = firstApp.action("drinkWater", priority: 60, key: "shared-key")
        _ = secondApp.action("wave", priority: 50, key: "shared-key")

        #expect(control.activeRequests.count == 2)
        firstApp.clearBehavior(key: "shared-key")

        let remaining = try #require(control.activeRequests.first)
        #expect(control.activeRequests.count == 1)
        #expect(remaining.source == "second-app")
        #expect(remaining.target == .action("wave"))
    }

    @Test("transaction clears held action and requests behavior in one resolved frame")
    func transactionClearsActionAndRequestsBehaviorInOneFrame() throws {
        var resolvedInputs: [MascotInput] = []
        let control = AppRuntimeMascotControl(
            publish: { input in
                if input.stage == .resolved {
                    resolvedInputs.append(input)
                }
            },
            placeMascot: { _, _ in },
            supportsInput: { _ in true }
        )
        let mascot = control.context(for: "water")
        let drinkId = try #require(
            mascot.action("drinkWater", priority: 82)
        )
        resolvedInputs.removeAll()

        mascot.transaction { transaction in
            transaction.clear(drinkId)
            _ = transaction.behavior(.celebrate, priority: 86, mode: .interrupt, ttl: 4, key: "reaction")
        }

        let drinkClear = try #require(resolvedInputs.first { input in
            input.name == "action::drinkWater" && input.value?.boolValue == false
        })
        let celebrate = try #require(resolvedInputs.first { input in
            input.name == "behavior::celebrate" && input.value?.boolValue == true
        })
        #expect(drinkClear.metadata[MascotResolvedFrameMetadata.id] == celebrate.metadata[MascotResolvedFrameMetadata.id])
    }

    @Test("deduped held actions replace in one resolved frame")
    func dedupedHeldActionsReplaceInOneResolvedFrame() throws {
        var resolvedInputs: [MascotInput] = []
        let control = AppRuntimeMascotControl(
            publish: { input in
                if input.stage == .resolved {
                    resolvedInputs.append(input)
                }
            },
            placeMascot: { _, _ in },
            supportsInput: { $0 == "action::idleStretch" || $0 == "action::idleCoffeeSip" }
        )
        let mascot = control.context(for: "ko")
        _ = mascot.action(
            "idleStretch",
            priority: 32,
            dedupeKey: "held-ambient"
        )
        resolvedInputs.removeAll()

        _ = mascot.action(
            "idleCoffeeSip",
            priority: 33,
            dedupeKey: "held-ambient"
        )

        let stretchClear = try #require(resolvedInputs.first { input in
            input.name == "action::idleStretch" && input.value?.boolValue == false
        })
        let coffeeSip = try #require(resolvedInputs.first { input in
            input.name == "action::idleCoffeeSip" && input.value?.boolValue == true
        })
        #expect(stretchClear.metadata[MascotResolvedFrameMetadata.id] == coffeeSip.metadata[MascotResolvedFrameMetadata.id])
    }

    @Test("context routed action publishes routing policy metadata")
    func routedActionPublishesRoutingPolicyMetadata() {
        var requestedMetadata: [[String: String]] = []
        let control = AppRuntimeMascotControl(
            publish: { input in
                if input.stage == .requested {
                    requestedMetadata.append(input.metadata)
                }
            },
            placeMascot: { _, _ in },
            supportsInput: { $0 == "action::boop" }
        )

        _ = control.context(for: "test-app").action(
            "boop",
            priority: 86,
            routing: MascotRoutingPolicy(delivery: .reflex, entry: .startEntryTransition),
            lifetime: .pulse
        )

        #expect(requestedMetadata.last?["routing.delivery"] == "reflex")
        #expect(requestedMetadata.last?["routing.entry"] == "startEntryTransition")
        #expect(requestedMetadata.last?["loopExitMode"] == "immediate")
        #expect(requestedMetadata.last?["inputLifetime"] == "pulse")
    }

    @Test("behavior and action publish the same explicit lifetime metadata")
    func behaviorAndActionShareLifetimeMetadata() {
        var requestedMetadata: [String: [String: String]] = [:]
        let control = AppRuntimeMascotControl(
            publish: { input in
                if input.stage == .requested {
                    requestedMetadata[input.name] = input.metadata
                }
            },
            placeMascot: { _, _ in },
            supportsInput: { $0 == "behavior::working" || $0 == "action::workPose" }
        )
        let mascot = control.context(for: "test-app")

        _ = mascot.behavior(
            .working,
            priority: 70,
            mode: .interrupt,
            lifetime: .pulse,
            ttl: 4,
            dedupeKey: "portable-work"
        )
        _ = mascot.action(
            "workPose",
            priority: 70,
            mode: .interrupt,
            lifetime: .pulse,
            ttl: 4,
            dedupeKey: "specific-work"
        )

        #expect(requestedMetadata["behavior::working"]?["inputLifetime"] == "pulse")
        #expect(requestedMetadata["action::workPose"]?["inputLifetime"] == "pulse")
        #expect(requestedMetadata["behavior::working"]?["mode"] == requestedMetadata["action::workPose"]?["mode"])
        #expect(requestedMetadata["behavior::working"]?["priority"] == requestedMetadata["action::workPose"]?["priority"])
    }

    @Test("action without explicit lifetime or routing requests held on the settled path")
    func actionDefaultsToHeldSettledPath() {
        var requestedMetadata: [[String: String]] = []
        let control = AppRuntimeMascotControl(
            publish: { input in
                if input.stage == .requested {
                    requestedMetadata.append(input.metadata)
                }
            },
            placeMascot: { _, _ in },
            supportsInput: { $0 == "action::wave" }
        )

        _ = control.context(for: "test-app").action("wave", priority: 50)

        #expect(requestedMetadata.last?["type"] == "action")
        #expect(requestedMetadata.last?["inputLifetime"] == "held")
        #expect(requestedMetadata.last?["routing.delivery"] == "settled")
        #expect(requestedMetadata.last?["routing.entry"] == "followPath")
    }

    @Test("deduped routed action refreshes pulse TTL")
    func dedupedRoutedActionRefreshesPulseTTL() throws {
        var actionValues: [Bool] = []
        var expiryFires: [String: @MainActor () -> Void] = [:]
        let control = AppRuntimeMascotControl(
            publish: { input in
                if input.name == "action::boop", let value = input.value {
                    actionValues.append(value.boolValue)
                }
            },
            placeMascot: { _, _ in },
            supportsInput: { $0 == "action::boop" },
            expiryScheduler: { id, _, fire in
                expiryFires[id] = fire
                return Task {}
            }
        )
        let mascot = control.context(for: "test-app")

        let first = try #require(mascot.action(
            "boop",
            priority: 86,
            routing: MascotRoutingPolicy(delivery: .reflex, entry: .startTargetLoop),
            mode: .interrupt,
            lifetime: .pulse,
            ttl: 1,
            dedupeKey: "boop"
        ))
        let second = try #require(mascot.action(
            "boop",
            priority: 86,
            routing: MascotRoutingPolicy(delivery: .reflex, entry: .startTargetLoop),
            mode: .interrupt,
            lifetime: .pulse,
            ttl: 1,
            dedupeKey: "boop"
        ))

        #expect(first != second)
        expiryFires[first]?()
        #expect(actionValues.last == true)

        expiryFires[second]?()
        #expect(actionValues.last == false)
    }

    @Test("context exposes active mascot graph support")
    func contextExposesActiveMascotGraphSupport() {
        let control = AppRuntimeMascotControl(
            publish: { _ in },
            placeMascot: { _, _ in },
            supportsInput: { $0 == "behavior::heldContact" || $0 == "action::boop" }
        )
        let context = control.context(for: "test-app")

        #expect(context.supportsBehavior(.heldContact))
        #expect(!context.supportsBehavior(.heldShake))
        #expect(context.supportsAction("boop"))
        #expect(!context.supportsAction("noticeHover"))
    }

    @Test("context placement routes through placement channel with app source")
    func placementRoutesThroughChannel() throws {
        var placements: [(MascotPlacementPreference, Bool)] = []
        let control = AppRuntimeMascotControl(
            publish: { _ in },
            placeMascot: { preference, animated in placements.append((preference, animated)) },
            supportsInput: { _ in true }
        )

        let requestId = try #require(
            control.context(for: "test-app").place(.topRight, true)
        )

        #expect(!requestId.isEmpty)
        #expect(placements.count == 1)
        #expect(placements.first?.0 == .topRight)
        #expect(placements.first?.1 == true)
    }

    @Test("context speech routes through speech surface and linked behavior")
    func speechRoutesThroughSurfaceAndLinkedBehavior() {
        var inputs: [String: ConditionValue] = [:]
        let speechSurface = MascotSpeechSurface()
        let control = AppRuntimeMascotControl(
            publish: { input in
                if let value = input.value {
                    inputs[input.name] = value
                }
            },
            placeMascot: { _, _ in },
            speechSurface: speechSurface,
            supportsInput: { _ in true }
        )

        let speechId = control.context(for: "test-app").say(
            "Hello from Masko",
            priority: 70,
            ttl: 5,
            linkedBehavior: .attention,
            key: "intro"
        )

        #expect(!speechId.isEmpty)
        #expect(speechSurface.current?.text == "Hello from Masko")
        #expect(speechSurface.current?.typing == true)
        #expect(speechSurface.current?.linkedBehavior == .attention)
        #expect(inputs["behavior::attention"]?.boolValue == true)
    }

    @Test("linked error speech enters the target loop immediately")
    func linkedErrorSpeechUsesReflexTargetLoopRouting() {
        var requestedMetadata: [[String: String]] = []
        let speechSurface = MascotSpeechSurface()
        let control = AppRuntimeMascotControl(
            publish: { input in
                if input.stage == .requested, input.name == "behavior::error" {
                    requestedMetadata.append(input.metadata)
                }
            },
            placeMascot: { _, _ in },
            speechSurface: speechSurface,
            supportsInput: { _ in true }
        )

        _ = control.context(for: "test-app").say(
            "Battery is critical.",
            priority: 94,
            ttl: 8,
            linkedBehavior: .error,
            key: "battery-critical"
        )

        #expect(requestedMetadata.last?["routing.delivery"] == "reflex")
        #expect(requestedMetadata.last?["routing.entry"] == "startTargetLoop")
        #expect(requestedMetadata.last?["loopExitMode"] == "immediate")
    }

    @Test("clear source removes app-owned behavior requests")
    func clearSourceRemovesBehaviorRequests() {
        var inputs: [String: ConditionValue] = [:]
        let control = AppRuntimeMascotControl(
            publish: { input in
                if let value = input.value {
                    inputs[input.name] = value
                }
            },
            placeMascot: { _, _ in },
            supportsInput: { _ in true }
        )

        _ = control.context(for: "test-app").behavior(.working, priority: 60, mode: .background, dedupeKey: "work")
        #expect(inputs["behavior::working"]?.boolValue == true)

        control.clear(source: "test-app")

        #expect(inputs["behavior::working"]?.boolValue == false)
        #expect(inputs["behavior::rest"]?.boolValue == true)
        #expect(inputs["behavior::ambient"]?.boolValue == false)
    }

    @Test("clear source removes app-owned speech requests")
    func clearSourceRemovesSpeechRequests() {
        let speechSurface = MascotSpeechSurface()
        let control = AppRuntimeMascotControl(
            publish: { _ in },
            placeMascot: { _, _ in },
            speechSurface: speechSurface,
            supportsInput: { _ in true }
        )

        _ = control.context(for: "test-app").say(
            "Hello from Masko",
            priority: 70,
            ttl: nil,
            linkedBehavior: nil,
            key: "intro"
        )

        #expect(speechSurface.current?.text == "Hello from Masko")

        control.clear(source: "test-app")

        #expect(speechSurface.current == nil)
    }

    @Test("clear source promotes speech from another app")
    func clearSourcePromotesSpeechFromAnotherApp() {
        let speechSurface = MascotSpeechSurface()
        let control = AppRuntimeMascotControl(
            publish: { _ in },
            placeMascot: { _, _ in },
            speechSurface: speechSurface,
            supportsInput: { _ in true }
        )

        _ = control.context(for: "app-a").say(
            "App A",
            priority: 80,
            ttl: nil,
            linkedBehavior: nil,
            key: "status"
        )
        _ = control.context(for: "app-b").say(
            "App B",
            priority: 70,
            ttl: nil,
            linkedBehavior: nil,
            key: "status"
        )

        #expect(speechSurface.current?.text == "App A")

        control.clear(source: "app-a")

        #expect(speechSurface.current?.text == "App B")
    }

    @Test("keyed behavior replaces previous request and clears by key scope")
    func keyedBehaviorReplacesAndClearsByScope() {
        var inputs: [String: ConditionValue] = [:]
        let control = AppRuntimeMascotControl(
            publish: { input in
                if let value = input.value {
                    inputs[input.name] = value
                }
            },
            placeMascot: { _, _ in },
            supportsInput: { _ in true }
        )
        let mascot = control.context(for: "test-app")

        _ = mascot.behavior(.waiting, priority: 64, mode: .background, key: "activity", scope: .session("s1"))
        #expect(inputs["behavior::waiting"]?.boolValue == true)

        _ = mascot.behavior(.working, priority: 60, mode: .background, key: "activity", scope: .session("s1"))
        #expect(inputs["behavior::waiting"]?.boolValue == false)
        #expect(inputs["behavior::working"]?.boolValue == true)

        mascot.clearBehavior(key: "activity", scope: .session("s1"))

        #expect(inputs["behavior::working"]?.boolValue == false)
        #expect(inputs["behavior::rest"]?.boolValue == true)
        #expect(inputs["behavior::ambient"]?.boolValue == false)
    }
}
