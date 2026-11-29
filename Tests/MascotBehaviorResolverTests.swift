import Foundation
import Testing
@testable import masko

@MainActor
struct MascotBehaviorResolverTests {
    @Test func interruptAttentionSuppressesBackgroundWork() {
        let decision = MascotBehaviorResolver.resolve(requestedInputs: [
            MascotRequestedBehaviorInput(family: .working, priority: 60, mode: .background),
            MascotRequestedBehaviorInput(family: .attention, priority: 95, mode: .interrupt)
        ])

        #expect(decision.winner?.family == .attention)
        #expect(decision.suppressed.map(\.family) == [.working])
        #expect(decision.inputs["behavior::attention"]?.boolValue == true)
        #expect(decision.inputs["behavior::working"]?.boolValue == false)
        #expect(decision.inputs["behavior::exclusive"]?.boolValue == true)
        #expect(decision.inputs["behavior::priority"]?.doubleValue == 95)
    }

    @Test func backgroundRequestsCanWinWhenNoExclusiveOrInterruptExists() {
        let decision = MascotBehaviorResolver.resolve(requestedInputs: [
            MascotRequestedBehaviorInput(family: .ambient, priority: 20, mode: .background),
            MascotRequestedBehaviorInput(family: .working, priority: 60, mode: .background)
        ])

        #expect(decision.winner?.family == .working)
        #expect(decision.inputs["behavior::working"]?.boolValue == true)
        #expect(decision.inputs["behavior::ambient"]?.boolValue == false)
        #expect(decision.inputs["behavior::hasActive"]?.boolValue == true)
        #expect(decision.inputs["behavior::exclusive"]?.boolValue == false)
    }

    @Test func completionCelebrateBeatsDropReleaseCleanup() {
        let decision = MascotBehaviorResolver.resolve(requestedInputs: [
            MascotRequestedBehaviorInput(family: .celebrate, priority: 90, mode: .interrupt),
            MascotRequestedBehaviorInput(family: .rest, priority: 70, mode: .exclusive)
        ])

        #expect(decision.winner?.family == .celebrate)
        #expect(decision.suppressed.map(\.family) == [.rest])
        #expect(decision.inputs["behavior::rest"]?.boolValue == false)
        #expect(decision.inputs["behavior::celebrate"]?.boolValue == true)
        #expect(decision.inputs["behavior::exclusive"]?.boolValue == true)
        #expect(decision.inputs["behavior::priority"]?.doubleValue == 90)
    }

    @Test func priorityIsResolvedFromRequestWithoutFamilyCaps() {
        let decision = MascotBehaviorResolver.resolve(requestedInputs: [
            MascotRequestedBehaviorInput(family: .ambient, priority: 999, mode: .background),
            MascotRequestedBehaviorInput(family: .working, priority: 60, mode: .background)
        ])

        #expect(decision.activeRequestedInputs.first { $0.family == .ambient }?.priority == 999)
        #expect(decision.winner?.family == .ambient)
        #expect(decision.inputs["behavior::priority"]?.doubleValue == 999)
    }

    @Test func routingPolicyIsCanonicalForLegacyLoopExitMode() {
        let request = MascotRequestedBehaviorInput(
            family: .heldContact,
            priority: 64,
            loopExitMode: .afterLoop,
            routingPolicy: MascotRoutingPolicy(delivery: .reflex, entry: .startTargetLoop)
        )

        #expect(request.loopExitMode == .immediate)
        #expect(request.routingPolicy.delivery == .reflex)
        #expect(request.routingPolicy.entry == .startTargetLoop)
    }

    @Test func expiredRequestsAreDroppedBeforeArbitration() {
        let now = Date()
        let decision = MascotBehaviorResolver.resolve(
            requestedInputs: [
                MascotRequestedBehaviorInput(
                    family: .attention,
                    priority: 95,
                    mode: .interrupt,
                    expiresAt: now.addingTimeInterval(-1)
                ),
                MascotRequestedBehaviorInput(
                    family: .working,
                    priority: 60,
                    mode: .background,
                    expiresAt: now.addingTimeInterval(10)
                )
            ],
            now: now
        )

        #expect(decision.activeRequestedInputs.map(\.family) == [.working])
        #expect(decision.winner?.family == .working)
        #expect(decision.inputs["behavior::attention"]?.boolValue == false)
        #expect(decision.inputs["behavior::working"]?.boolValue == true)
    }

    @Test func noActiveRequestEmitsRestOnly() {
        let decision = MascotBehaviorResolver.resolve(requestedInputs: [])

        #expect(decision.winner == nil)
        #expect(decision.inputs["behavior::hasActive"]?.boolValue == false)
        #expect(decision.inputs["behavior::rest"]?.boolValue == true)
        #expect(decision.inputs["behavior::ambient"]?.boolValue == false)
        #expect(decision.inputs["behavior::priority"]?.doubleValue == 0)
    }
}
