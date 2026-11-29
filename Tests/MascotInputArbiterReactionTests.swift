import XCTest
@testable import masko

/// One-off requests and the player: a reaction the person did not cause
/// waits for the loop on screen to end, so its request stays until the
/// player says the reaction is done.
@MainActor
final class MascotInputArbiterReactionTests: XCTestCase {
    func testAOneOffStaysPastItsTimeWhileItsReactionWaits() {
        let fixture = makeArbiter(pending: ["celebrate"])

        fixture.arbiter.upsert(celebrate(expiresIn: 4, from: fixture.now), now: fixture.now)
        fixture.scheduler.fireNext()

        XCTAssertTrue(fixture.activeIds.contains("celebrate"))
        XCTAssertEqual(fixture.recorder.latest["behavior::celebrate"]?.boolValue, true)
        XCTAssertEqual(fixture.scheduler.intervals, [4, MascotInputArbiter.reactionHoldLimit])
    }

    func testAOneOffEndsWhenItsReactionIsDoneEvenBeforeItsTime() {
        let fixture = makeArbiter(pending: ["celebrate"])
        fixture.arbiter.upsert(celebrate(expiresIn: 4, from: fixture.now), now: fixture.now)

        fixture.pending.remove("celebrate")
        fixture.arbiter.reactionFinished(requestIds: ["celebrate"], now: fixture.now)

        XCTAssertEqual(fixture.activeIds, ["work"])
        XCTAssertEqual(fixture.recorder.latest["behavior::celebrate"]?.boolValue, false)
        XCTAssertEqual(fixture.recorder.latest["behavior::working"]?.boolValue, true)
    }

    func testWithoutAPendingReactionAOneOffEndsAtItsTimeAsBefore() {
        let fixture = makeArbiter(pending: [])

        fixture.arbiter.upsert(celebrate(expiresIn: 4, from: fixture.now), now: fixture.now)
        fixture.scheduler.fireNext()

        XCTAssertEqual(fixture.activeIds, ["work"])
        XCTAssertEqual(fixture.recorder.latest["behavior::working"]?.boolValue, true)
    }

    func testAReactionThatNeverReportsBackIsDroppedAfterTheHoldLimit() {
        let fixture = makeArbiter(pending: ["celebrate"])
        fixture.arbiter.upsert(celebrate(expiresIn: 4, from: fixture.now), now: fixture.now)

        fixture.scheduler.fireNext()
        fixture.scheduler.fireNext()

        XCTAssertEqual(fixture.activeIds, ["work"])
    }

    func testReactionFinishedIgnoresHeldRequests() {
        let fixture = makeArbiter(pending: [])

        fixture.arbiter.reactionFinished(requestIds: ["work"], now: fixture.now)

        XCTAssertEqual(fixture.arbiter.activeRequestedInputs.map(\.id), ["work"])
    }

    // MARK: - Fixture

    private final class PendingSet {
        var ids: Set<String>
        init(_ ids: Set<String>) { self.ids = ids }
        func remove(_ id: String) { ids.remove(id) }
    }

    private final class Scheduler {
        private(set) var intervals: [TimeInterval] = []
        private var fires: [@MainActor () -> Void] = []

        func schedule(_ id: String, _ interval: TimeInterval, _ fire: @escaping @MainActor () -> Void) -> Task<Void, Never> {
            intervals.append(interval)
            fires.append(fire)
            return Task {}
        }

        @MainActor
        func fireNext() {
            guard !fires.isEmpty else { return }
            fires.removeFirst()()
        }
    }

    private final class Recorder {
        private(set) var latest: [String: ConditionValue] = [:]

        func publish(_ input: MascotInput) {
            if let value = input.value { latest[input.name] = value }
        }
    }

    @MainActor
    private struct Fixture {
        let arbiter: MascotInputArbiter
        let pending: PendingSet
        let scheduler: Scheduler
        let recorder: Recorder
        let now: Date

        var activeIds: Set<String> {
            Set(arbiter.activeRequestedInputs.map(\.id))
        }
    }

    private func makeArbiter(pending ids: Set<String>) -> Fixture {
        let pending = PendingSet(ids)
        let scheduler = Scheduler()
        let recorder = Recorder()
        let now = Date()
        let arbiter = MascotInputArbiter(
            publish: recorder.publish,
            expiryScheduler: scheduler.schedule
        )
        arbiter.isReactionPending = { pending.ids.contains($0) }
        arbiter.upsert(
            MascotRequestedInput(id: "work", source: "agent", target: .behavior(.working), priority: 60),
            now: now
        )
        return Fixture(arbiter: arbiter, pending: pending, scheduler: scheduler, recorder: recorder, now: now)
    }

    private func celebrate(expiresIn seconds: TimeInterval, from now: Date) -> MascotRequestedInput {
        MascotRequestedInput(
            id: "celebrate",
            source: "agent-lifecycle",
            target: .behavior(.celebrate),
            mode: .interrupt,
            priority: 90,
            expiresAt: now.addingTimeInterval(seconds),
            inputLifetime: .pulse
        )
    }
}
