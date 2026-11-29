import XCTest
@testable import masko

/// The arbiter delivers everything the winning app holds: ranking picks the
/// app, and every active request of that app reaches the canvas together.
@MainActor
final class MascotInputGroupDeliveryTests: XCTestCase {
    func testWorkingAndThinkingFromOneAppAreBothDelivered() {
        let recorder = ResolvedInputRecorder()
        let arbiter = MascotInputArbiter(publish: recorder.publish)

        arbiter.upsert(request("working", source: "claude-code", .behavior(.working), priority: 60))
        arbiter.upsert(request("thinking", source: "claude-code", .action("thinking"), priority: 59))

        XCTAssertEqual(arbiter.resolvedWinner?.id, "working")
        XCTAssertEqual(recorder.latest["behavior::working"]?.boolValue, true)
        XCTAssertEqual(recorder.latest["action::thinking"]?.boolValue, true)
        XCTAssertEqual(recorder.latest["behavior::rest"]?.boolValue, false)
    }

    func testWinningActionKeepsItsAppsBehaviorOn() {
        let recorder = ResolvedInputRecorder()
        let arbiter = MascotInputArbiter(publish: recorder.publish)

        arbiter.upsert(request("working", source: "claude-code", .behavior(.working), priority: 60))
        arbiter.upsert(request("thinking", source: "claude-code", .action("thinking"), priority: 70))

        // Before, "thinking" winning turned "working" off and "rest" on.
        XCTAssertEqual(arbiter.resolvedWinner?.id, "thinking")
        XCTAssertEqual(recorder.latest["action::thinking"]?.boolValue, true)
        XCTAssertEqual(recorder.latest["behavior::working"]?.boolValue, true)
        XCTAssertEqual(recorder.latest["behavior::rest"]?.boolValue, false)
        XCTAssertEqual(recorder.metadata["action::thinking"]?[MascotResolvedFrameMetadata.evaluationInput], "action::thinking")
    }

    func testHigherPriorityAppTakesTheMascotThenGivesItBack() {
        let recorder = ResolvedInputRecorder()
        let arbiter = MascotInputArbiter(publish: recorder.publish)
        arbiter.upsert(request("working", source: "claude-code", .behavior(.working), priority: 60))
        arbiter.upsert(request("reading", source: "claude-code", .action("reading"), priority: 59))

        arbiter.upsert(request("drink", source: "water", .action("drinkWater"), priority: 82))

        XCTAssertEqual(arbiter.resolvedWinner?.id, "drink")
        XCTAssertEqual(recorder.latest["action::drinkWater"]?.boolValue, true)
        XCTAssertEqual(recorder.latest["action::reading"]?.boolValue, false)
        XCTAssertEqual(recorder.latest["behavior::working"]?.boolValue, false)
        XCTAssertEqual(recorder.latest["behavior::rest"]?.boolValue, true)

        arbiter.clear(id: "drink")

        XCTAssertEqual(arbiter.resolvedWinner?.id, "working")
        XCTAssertEqual(recorder.latest["action::drinkWater"]?.boolValue, false)
        XCTAssertEqual(recorder.latest["action::reading"]?.boolValue, true)
        XCTAssertEqual(recorder.latest["behavior::working"]?.boolValue, true)
    }

    func testActionsThatLeaveTheSetArePublishedFalse() {
        let recorder = ResolvedInputRecorder()
        let arbiter = MascotInputArbiter(publish: recorder.publish)
        arbiter.upsert(request("working", source: "claude-code", .behavior(.working), priority: 60))
        arbiter.upsert(request("reading", source: "claude-code", .action("reading"), priority: 59))

        arbiter.apply({
            var transaction = MascotInputTransaction(source: "claude-code")
            transaction.clear("reading")
            transaction.action("thinking", priority: 59, mode: .background, key: "activity.detail")
            return transaction
        }())

        XCTAssertEqual(recorder.values("action::reading"), [true, false])
        XCTAssertEqual(recorder.latest["action::thinking"]?.boolValue, true)
        XCTAssertEqual(recorder.latest["behavior::working"]?.boolValue, true)

        arbiter.clear(source: "claude-code")

        XCTAssertEqual(recorder.latest["action::thinking"]?.boolValue, false)
        XCTAssertEqual(recorder.latest["behavior::working"]?.boolValue, false)
        XCTAssertEqual(recorder.latest["behavior::rest"]?.boolValue, true)
    }

    func testOnlyOtherAppsAreSuppressed() {
        let sink = FrameSink()
        let arbiter = MascotInputArbiter(resolvedInputSink: sink)
        arbiter.upsert(request("working", source: "claude-code", .behavior(.working), priority: 60))
        arbiter.upsert(request("thinking", source: "claude-code", .action("thinking"), priority: 59))
        arbiter.upsert(request("music", source: "music", .behavior(.rhythm), priority: 40))

        let frame = sink.frames.last
        XCTAssertEqual(frame?.winner?.id, "working")
        XCTAssertEqual(frame?.deliveredRequests.map(\.id), ["working", "thinking"])
        XCTAssertEqual(frame?.suppressed.map(\.id), ["music"])
        XCTAssertEqual(frame?.behaviorSnapshot.winner?.family, .working)
    }

    func testPermissionInOneSessionBeatsReadingInAnother() {
        let recorder = ResolvedInputRecorder()
        let arbiter = MascotInputArbiter(publish: recorder.publish)

        // Session B reads files, as AgentSessionBehaviorController holds it.
        arbiter.apply({
            var transaction = MascotInputTransaction(source: "claude-code")
            transaction.behavior(
                .working,
                priority: 60,
                mode: .background,
                key: "activity",
                scope: .session("B")
            )
            transaction.action(
                "reading",
                priority: 59,
                mode: .background,
                key: "activity.detail",
                scope: .session("B")
            )
            return transaction
        }())
        // Session A waits for permission, as the Claude Code AgentSystemApp asks for it.
        arbiter.upsert(request(
            "permission-A",
            source: "claude-code",
            .behavior(.attention),
            priority: 95,
            mode: .interrupt
        ))

        XCTAssertEqual(arbiter.resolvedWinner?.id, "permission-A")
        XCTAssertEqual(
            MascotResolvedInputFrame.deliveredRequests(
                winner: arbiter.resolvedWinner,
                in: arbiter.activeRequestedInputs
            ).map(\.id),
            ["permission-A"]
        )
        XCTAssertEqual(recorder.latest["behavior::attention"]?.boolValue, true)
        XCTAssertEqual(recorder.latest["action::reading"]?.boolValue, false)
        XCTAssertEqual(recorder.latest["behavior::working"]?.boolValue, false)

        // Session B keeps reading while A still waits: the mascot stays on A.
        arbiter.apply({
            var transaction = MascotInputTransaction(source: "claude-code")
            transaction.clearBehavior(key: "activity.detail", scope: .session("B"))
            transaction.action(
                "thinking",
                priority: 59,
                mode: .background,
                key: "activity.detail",
                scope: .session("B")
            )
            return transaction
        }())

        XCTAssertEqual(arbiter.resolvedWinner?.id, "permission-A")
        XCTAssertEqual(recorder.latest["behavior::attention"]?.boolValue, true)
        XCTAssertNotEqual(recorder.latest["action::thinking"]?.boolValue, true)

        // A answers: B's working and thinking come back together.
        arbiter.clear(id: "permission-A")

        XCTAssertEqual(recorder.latest["behavior::attention"]?.boolValue, false)
        XCTAssertEqual(recorder.latest["behavior::working"]?.boolValue, true)
        XCTAssertEqual(recorder.latest["action::thinking"]?.boolValue, true)
    }

    func testTransactionActionBuilderKeysTheRequestToItsApp() {
        var transaction = MascotInputTransaction(source: "codex")
        transaction.action(
            "reading",
            priority: 59,
            mode: .background,
            key: "activity.detail",
            scope: .session("s1")
        )

        let request = transaction.requestedInputs.first
        XCTAssertEqual(request?.target, .action("reading"))
        XCTAssertEqual(request?.name, "action::reading")
        XCTAssertEqual(request?.source, "codex")
        XCTAssertEqual(request?.appId, "codex")
        XCTAssertEqual(request?.dedupeKey, "session:s1:activity.detail")
        XCTAssertEqual(request?.inputLifetime, .held)
    }

    private func request(
        _ id: String,
        source: String,
        _ target: MascotInputTarget,
        priority: Double,
        mode: MascotInputMode = .background
    ) -> MascotRequestedInput {
        MascotRequestedInput(
            id: id,
            source: source,
            appId: source,
            target: target,
            mode: mode,
            priority: priority
        )
    }
}

@MainActor
private final class ResolvedInputRecorder {
    private(set) var events: [(name: String, value: ConditionValue)] = []
    private(set) var latest: [String: ConditionValue] = [:]
    private(set) var metadata: [String: [String: String]] = [:]

    func publish(_ input: MascotInput) {
        guard let value = input.value else { return }
        events.append((name: input.name, value: value))
        latest[input.name] = value
        metadata[input.name] = input.metadata
    }

    func values(_ name: String) -> [Bool] {
        events.filter { $0.name == name }.map { $0.value.boolValue }
    }
}

@MainActor
private final class FrameSink: MascotResolvedInputSink {
    private(set) var frames: [MascotResolvedInputFrame] = []

    func publishResolvedInputs(_ frame: MascotResolvedInputFrame) {
        frames.append(frame)
    }
}
