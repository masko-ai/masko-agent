import Foundation
import MaskoPlayer
import XCTest
@testable import masko

/// Invariants I11 to I15 (the mascot input pipeline): the arbiter's
/// structure and determinism, the player input line protocol, what the
/// channel publishes, and what an agent app holds in the arbiter. All on
/// the real MascotInputArbiter, MascotInputChannel, MascotPlayerInputLine
/// and AgentSessionBehaviorController.
@MainActor
final class MascotInputInvariantTests: PropertySuite {
    private final class FrameRecorder: MascotResolvedInputSink {
        var frames: [MascotResolvedInputFrame] = []
        func publishResolvedInputs(_ frame: MascotResolvedInputFrame) { frames.append(frame) }
    }

    /// A clock the test moves, with the arbiter's timers fired in time order.
    private final class ManualClock {
        struct Timer {
            let at: Date
            let fire: @MainActor () -> Void
            let task: Task<Void, Never>
        }

        var now = Date(timeIntervalSince1970: 1_000_000)
        var timers: [Timer] = []

        func schedule(_ interval: TimeInterval, _ fire: @escaping @MainActor () -> Void) -> Task<Void, Never> {
            // The arbiter cancels the task; the test reads that flag.
            let task = Task<Void, Never> { try? await Task.sleep(nanoseconds: 3_600_000_000_000) }
            timers.append(Timer(at: now.addingTimeInterval(interval), fire: fire, task: task))
            return task
        }

        @MainActor
        func advance(by seconds: TimeInterval) {
            let target = now.addingTimeInterval(seconds)
            while let index = timers.indices
                .filter({ !timers[$0].task.isCancelled && timers[$0].at <= target })
                .min(by: { timers[$0].at < timers[$1].at }) {
                let timer = timers.remove(at: index)
                now = max(now, timer.at)
                timer.fire()
            }
            now = target
            timers.removeAll { $0.task.isCancelled }
        }

        func stop() {
            timers.forEach { $0.task.cancel() }
            timers = []
        }
    }

    // MARK: - I11: arbiter structure

    private enum ArbiterStep: CustomStringConvertible {
        case held(id: Int, source: Int, key: Int, ttl: Double?, action: Bool, foreground: Bool)
        case pulse(id: Int, source: Int, key: Int, ttl: Double)
        case swap(source: Int, key: Int, clearFirst: Bool)
        case clearId(Int)
        case clearSource(Int)
        case markPending(Int)
        case reactionFinished(Int)
        case commit
        case advance(Double)

        var description: String {
            switch self {
            case let .held(id, source, key, ttl, action, foreground):
                return "held(r\(id) s\(source) k\(key) ttl \(ttl.map { "\($0)" } ?? "-")\(action ? " action" : "")\(foreground ? " fg" : ""))"
            case let .pulse(id, source, key, ttl): return "pulse(r\(id) s\(source) k\(key) ttl \(ttl))"
            case let .swap(source, key, clearFirst): return "swap(s\(source) k\(key) \(clearFirst ? "clear,submit" : "submit,clear"))"
            case let .clearId(id): return "clear(r\(id))"
            case let .clearSource(source): return "clear(s\(source))"
            case let .markPending(id): return "pending(r\(id))"
            case let .reactionFinished(id): return "done(r\(id))"
            case .commit: return "commit"
            case let .advance(seconds): return "+\(seconds)s"
            }
        }
    }

    private static func arbiterStep(_ g: inout Gen) -> ArbiterStep {
        switch g.int(0..<10) {
        case 0, 1:
            return .held(id: g.int(0...3), source: g.int(0...2), key: g.int(0...1),
                         ttl: g.optional(0.4) { $0.pick([-1, 0.5, 4]) }, action: g.bool(0.3), foreground: g.bool(0.2))
        case 2, 3: return .pulse(id: g.int(0...3), source: g.int(0...2), key: g.int(0...1), ttl: g.pick([-1, 0.5, 4]))
        case 4: return .swap(source: g.int(0...2), key: g.int(0...1), clearFirst: g.bool())
        case 5: return g.bool() ? .clearId(g.int(0...3)) : .clearSource(g.int(0...2))
        case 6: return .markPending(g.int(0...3))
        case 7: return .reactionFinished(g.int(0...3))
        case 8: return .commit
        default: return .advance(g.pick([0.3, 1, 5, 31]))
        }
    }

    private func runArbiter(_ steps: [ArbiterStep]) throws {
        let clock = ManualClock()
        defer { clock.stop() }
        let recorder = FrameRecorder()
        let arbiter = MascotInputArbiter(resolvedInputSink: recorder, expiryScheduler: { _, interval, fire in
            clock.schedule(interval, fire)
        })
        var pending: Set<String> = []
        arbiter.isReactionPending = { pending.contains($0) }
        var swapCount = 0
        for step in steps {
            switch step {
            case let .held(id, source, key, ttl, action, foreground):
                arbiter.upsert(MascotRequestedInput(
                    id: "r\(id)", source: "s\(source)", target: action ? .action("wave") : .behavior(.working),
                    mode: foreground ? .interrupt : .background, priority: Double(40 + id),
                    expiresAt: ttl.map { clock.now.addingTimeInterval($0) }, dedupeKey: "app:k\(key)"
                ), now: clock.now)
            case let .pulse(id, source, key, ttl):
                arbiter.upsert(MascotRequestedInput(
                    id: "r\(id)", source: "s\(source)", target: .behavior(.celebrate), priority: Double(50 + id),
                    expiresAt: clock.now.addingTimeInterval(ttl), dedupeKey: "app:k\(key)", inputLifetime: .pulse
                ), now: clock.now)
            case let .swap(source, key, clearFirst):
                swapCount += 1
                var transaction = MascotInputTransaction(source: "s\(source)")
                let request = MascotRequestedInput(id: "swap\(swapCount)", source: "s\(source)", target: .behavior(.focus),
                                                   priority: 45, dedupeKey: "app:k\(key)")
                if clearFirst {
                    transaction.clearBehavior(key: "k\(key)")
                    transaction.submit(request)
                } else {
                    transaction.submit(request)
                    transaction.clearBehavior(key: "k\(key)")
                }
                arbiter.apply(transaction, now: clock.now)
                try expect(arbiter.activeRequestedInputs.contains { $0.id == request.id },
                           "a transaction's clear undid its own submit: \(steps)")
            case let .clearId(id): arbiter.clear(id: "r\(id)", now: clock.now)
            case let .clearSource(source): arbiter.clear(source: "s\(source)", now: clock.now)
            case let .markPending(id): pending.insert("r\(id)")
            case let .reactionFinished(id):
                pending.remove("r\(id)")
                arbiter.reactionFinished(requestIds: ["r\(id)"], now: clock.now)
            case .commit: arbiter.runtimeMascotDidCommit(now: clock.now)
            case let .advance(seconds): clock.advance(by: seconds)
            }
            try checkArbiter(arbiter, recorder, steps, now: clock.now)
        }
        // Long after every time and hold limit, nothing past its time stays.
        clock.advance(by: 4 + MascotInputArbiter.reactionHoldLimit + 60)
        for request in arbiter.activeRequestedInputs {
            if let expiresAt = request.expiresAt {
                try expect(expiresAt > clock.now, "\(request.id) outlived its time and hold limit after \(steps)")
            }
        }
    }

    private func checkArbiter(_ arbiter: MascotInputArbiter, _ recorder: FrameRecorder, _ steps: [ArbiterStep], now: Date) throws {
        let stored = arbiter.activeRequestedInputs
        var keys = Set<String>()
        for request in stored {
            if let key = request.dedupeKey {
                try expect(keys.insert("\(request.source)|\(key)").inserted, "two requests for \(request.source) \(key) after \(steps)")
            }
        }
        let ids = Set(stored.map(\.id))
        try expect(arbiter.pendingExpiryIds.isSubset(of: ids), "a timer for a request that is gone after \(steps)")
        for request in stored where request.expiresAt != nil {
            try expect(arbiter.pendingExpiryIds.contains(request.id), "\(request.id) has a time but no timer after \(steps)")
        }
        guard let frame = recorder.frames.last else { return }
        let active = Set(frame.activeRequestedInputs.map(\.id))
        if let winner = frame.winner {
            try expect(active.contains(winner.id), "the winner is not active after \(steps)")
            if winner.mode != .background {
                try expectEqual(frame.deliveredRequests.map(\.id), [winner.id], "a foreground winner was not delivered alone after \(steps)")
            }
        }
        let delivered = Set(frame.deliveredRequests.map(\.id))
        let suppressed = Set(frame.suppressed.map(\.id))
        try expect(delivered.isDisjoint(with: suppressed), "delivered and suppressed overlap after \(steps)")
        try expectEqual(delivered.union(suppressed), active, "delivered + suppressed != active after \(steps)")
    }

    /// HELD on 600 random runs of 1 to 8 steps over upsert (held, pulse with
    /// ttl -1, 0.5 or 4), transactions that clear and submit one key in
    /// either order, clears, reactions, mascot commits and clock moves, for
    /// 3 sources x 2 keys x 4 request ids.
    func testI11_ArbiterStructure_randomSequences() {
        forAll(runs: 600, generate: { g in g.array(1...8) { Self.arbiterStep(&$0) } }) { steps in
            try self.runArbiter(steps)
        }
    }

    /// COUNTEREXAMPLE (fixed), minimal: [pending(r0), pulse(r0 ttl -1)]. A
    /// pulse past its time while its reaction waits was kept with no timer,
    /// so it stayed (and could keep winning) until some unrelated change.
    func testI11_APastPulseHeldForItsReactionStillEnds() throws {
        try runArbiter([.markPending(0), .pulse(id: 0, source: 0, key: 0, ttl: -1)])
        try runArbiter([.pulse(id: 0, source: 0, key: 0, ttl: 4), .markPending(0), .pulse(id: 0, source: 0, key: 0, ttl: -1), .advance(31)])
    }

    // MARK: - I12: the winner does not depend on dictionary order

    /// HELD on 200 random id pairs: two equal background requests (Claude
    /// Code and Codex "working" at 60) keep the same winner while 50
    /// unrelated low-priority requests come and go.
    func testI12_EqualRequestsKeepTheSameWinnerWhateverElseChanges() {
        forAll(runs: 200, generate: { g in
            (a: g.string(32...32, from: Array("0123456789ABCDEF")), b: g.string(32...32, from: Array("0123456789ABCDEF")), churn: g.array(50...50) { g in (id: g.int(0...9), add: g.bool(0.6)) })
        }) { input in
            let arbiter = MascotInputArbiter(resolvedInputSink: FrameRecorder(), expiryScheduler: { _, _, _ in Task {} })
            arbiter.upsert(MascotRequestedInput(id: input.a, source: "claude-code", target: .behavior(.working), priority: 60))
            arbiter.upsert(MascotRequestedInput(id: input.b, source: "codex", target: .behavior(.working), priority: 60))
            let winner = try XCTUnwrap(arbiter.resolvedWinner?.id)
            for step in input.churn {
                if step.add {
                    arbiter.upsert(MascotRequestedInput(id: "x\(step.id)", source: "reminder", target: .action("nudge"), priority: 10))
                } else {
                    arbiter.clear(id: "x\(step.id)")
                }
                try expectEqual(arbiter.resolvedWinner?.id, winner, "the tie flipped after \(step)")
            }
        }
    }

    // MARK: - I13: the player input line protocol

    private enum LineStep: CustomStringConvertible {
        /// celebrate: 0 off, 1 on for r1, 2 on for r2.
        case frame(working: Bool, attention: Bool, celebrate: Int)
        case first, done, abandon

        static let all: [LineStep] = [false, true].flatMap { working in
            [false, true].flatMap { attention in (0...2).map { LineStep.frame(working: working, attention: attention, celebrate: $0) } }
        } + [.first, .done, .abandon]

        var description: String {
            switch self {
            case let .frame(working, attention, celebrate):
                return "frame(\(working ? "W" : "w")\(attention ? "A" : "a")\(celebrate == 0 ? "c" : "C\(celebrate)"))"
            case .first: return "first"
            case .done: return "done"
            case .abandon: return "abandon"
            }
        }
    }

    private final class SilentPlayer: MascotPlayerDriving {
        var onEvent: ((MaskoPlayer.Event) -> Void)?
        var sound = false
        func set(_ name: String, _ value: Bool, instant: Bool) {}
        func set(_ name: String, _ value: Double, instant: Bool) {}
        func fire(_ name: String, instant: Bool) {}
        func updateDelivery(_ json: Data) -> Bool { true }
        func destroy() {}
    }

    private static let working = MascotBehaviorFamily.working.inputName
    private static let attention = MascotBehaviorFamily.attention.inputName
    private static let celebrate = MascotBehaviorFamily.celebrate.inputName

    /// Checks the call shapes; returns whether a pulse that already left the
    /// frame fired at the first frame (the open case below).
    @discardableResult
    private func checkLine(_ steps: [LineStep]) throws -> Bool {
        let player = SilentPlayer()
        let line = MascotPlayerInputLine(player: player, readNames: [], speedInputs: [])
        var calls: [MascotPlayerInputLine.Call] = []
        line.onCall = { calls.append($0) }
        var started = false
        var inFlight = 0
        var lastHeld: [String: Bool] = [:]
        var celebrateOn = false
        var leftBeforeStartFired = false
        for step in steps {
            let before = calls.count
            switch step {
            case let .frame(working, attention, celebrate):
                celebrateOn = celebrate != 0
                line.apply([
                    .init(name: Self.working, value: .bool(working)),
                    .init(name: Self.attention, value: .bool(attention)),
                    .init(name: Self.celebrate, value: .bool(celebrate != 0), lifetime: .pulse,
                          requestId: celebrate == 0 ? nil : "r\(celebrate)"),
                ])
            case .first:
                started = true
                line.firstFrameShown()
            case .done:
                // The player answers only fires it was sent, so never
                // before the first frame. (A done before it, with a pulse
                // turned on, off and on again, would let two queued fires out.)
                if started { line.reactionDone(Self.celebrate) }
            case .abandon:
                _ = line.abandonPendingFires()
            }
            for call in calls[before...] {
                switch call {
                case let .setBool(name, value, _):
                    try expect(name != Self.celebrate, "a fired name was set \(value): \(steps)")
                    try expect(lastHeld[name, default: false] != value, "\(name) set \(value) twice in a row: \(steps)")
                    lastHeld[name] = value
                case .fire:
                    try expect(started, "a fire before the first frame: \(steps)")
                    inFlight += 1
                    try expect(inFlight <= 1, "two fires of one name in flight: \(steps)")
                    if case .first = step, !celebrateOn { leftBeforeStartFired = true }
                case .setNumber:
                    break
                }
            }
            switch step {
            case .done where started:
                inFlight = 0
                try expect(!line.isPending(requestId: "r1") && !line.isPending(requestId: "r2"), "a request still pending after its reaction: \(steps)")
            case .abandon:
                inFlight = 0
            default:
                break
            }
        }
        return leftBeforeStartFired
    }

    /// PROVED up to bound: every sequence of at most 4 steps over the 12
    /// frames (working and attention held, celebrate off or on for r1 or r2)
    /// plus first frame, reaction done and teardown (54 240 sequences).
    func testI13_PlayerLineProtocol_exhaustiveUpTo4Steps() throws {
        var layer: [[LineStep]] = [[]]
        for _ in 0..<4 {
            layer = layer.flatMap { prefix in LineStep.all.map { prefix + [$0] } }
            for steps in layer { try checkLine(steps) }
        }
    }

    /// HELD on 600 random runs of 5 to 9 steps.
    func testI13_PlayerLineProtocol_randomLonger() {
        forAll(runs: 600, generate: { g in g.array(5...9) { $0.pick(LineStep.all) } }) { steps in
            try self.checkLine(steps)
        }
    }

    /// FIXED, minimal: [frame(C1), frame(c), first]. The pulse left the
    /// frame before the first frame, so its queued fire is dropped and its
    /// request ends at the first frame. Was: the queued fire played at the
    /// first frame.
    func testI13_APulseThatLeftBeforeTheFirstFrameDoesNotFire() throws {
        let fired = try checkLine([.frame(working: false, attention: false, celebrate: 1),
                                   .frame(working: false, attention: false, celebrate: 0), .first])
        XCTAssertFalse(fired)
        let line = MascotPlayerInputLine(player: SilentPlayer(), readNames: [], speedInputs: [])
        line.apply([.init(name: Self.celebrate, value: .bool(true), lifetime: .pulse, requestId: "r1")])
        line.apply([.init(name: Self.celebrate, value: .bool(false), lifetime: .pulse)])
        XCTAssertEqual(line.firstFrameShown(), ["r1"])
        XCTAssertFalse(line.isPending(requestId: "r1"))
    }

    /// FIXED, minimal: [first, frame(C1), frame(c), frame(C2)] with no
    /// reactionDone from the player for the first fire. Within
    /// `fireAnswerLimit` the name still waits (one fire in flight); after it
    /// the unanswered fire is given up and C2 fires. Was: the name stayed
    /// pending, so celebrate was dead until the mascot restarted.
    func testI13_AFireThePlayerNeverAnswersIsGivenUpAfterTheLimit() {
        let player = SilentPlayer()
        let line = MascotPlayerInputLine(player: player, readNames: [], speedInputs: [])
        var clock = Date(timeIntervalSince1970: 1_000_000)
        line.now = { clock }
        var fires = 0
        line.onCall = { if case .fire = $0 { fires += 1 } }
        line.firstFrameShown()
        func pulse(_ celebrate: Int) {
            line.apply([.init(name: Self.celebrate, value: .bool(celebrate != 0), lifetime: .pulse,
                              requestId: celebrate == 0 ? nil : "r\(celebrate)")])
        }
        for celebrate in [1, 0, 2] { pulse(celebrate) }
        XCTAssertEqual(fires, 1, "a second fire while the first may still play")
        XCTAssertTrue(line.isPending(requestId: "r1"))
        clock = clock.addingTimeInterval(MascotPlayerInputLine.fireAnswerLimit + 1)
        XCTAssertFalse(line.isPending(requestId: "r1"), "an unanswered fire still holds its request")
        for celebrate in [0, 2] { pulse(celebrate) }
        XCTAssertEqual(fires, 2)
        XCTAssertEqual(line.reactionDone(Self.celebrate), ["r2"])
    }

    // MARK: - I14: what the canvas receives

    /// PROVED for every winner (none, or each of the 13 families x 3 modes):
    /// exactly one behavior family input is true, rest is true exactly when
    /// nothing (or rest) wins, and hasActive, exclusive and priority match.
    func testI14_TheResolverIsOneHotOverFamilies_exhaustive() {
        var winners: [MascotRequestedBehaviorInput?] = [nil]
        for family in MascotBehaviorFamily.allCases {
            for mode in [MascotInputMode.background, .exclusive, .interrupt] {
                winners.append(MascotRequestedBehaviorInput(family: family, priority: 42, mode: mode))
            }
        }
        for winner in winners {
            let inputs = MascotBehaviorResolver.resolve(requestedInputs: winner.map { [$0] } ?? []).inputs
            let on = MascotBehaviorFamily.allCases.filter { inputs[$0.inputName]?.boolValue == true }
            XCTAssertEqual(on, [winner?.family ?? .rest], "\(String(describing: winner))")
            for family in MascotBehaviorFamily.allCases {
                XCTAssertNotNil(inputs[family.inputName], "\(family) not sent")
            }
            XCTAssertEqual(inputs[MascotCanvasInput.Behavior.hasActive]?.boolValue, winner != nil)
            XCTAssertEqual(inputs[MascotCanvasInput.Behavior.exclusive]?.boolValue, winner.map { $0.mode != .background } ?? false)
            XCTAssertEqual(inputs[MascotCanvasInput.Behavior.priority]?.doubleValue, winner?.priority ?? 0)
        }
    }

    private struct ChannelRequest {
        let id: String
        let source: String
        let target: MascotInputTarget
        let mode: MascotInputMode
        let priority: Double

        var requested: MascotRequestedInput {
            MascotRequestedInput(id: id, source: source, appId: source, target: target, mode: mode, priority: priority)
        }
    }

    /// The actions a frame should turn on, said plainly: the mascot plays the
    /// best request it can play (the winner, else the best other one it
    /// supports); a background one brings every supported action of its app,
    /// a foreground one only itself.
    private static func expectedActions(_ active: [MascotRequestedInput], supports: (String) -> Bool) -> Set<String> {
        let sorted = active.sorted { $0.id < $1.id }
        guard let winner = MascotRequestRanking.winner(in: sorted) else { return [] }
        let playing = supports(winner.name)
            ? winner
            : MascotRequestRanking.winner(in: sorted.filter { $0.id != winner.id && supports($0.name) })
        guard let playing else { return [] }
        let group = playing.mode == .background
            ? sorted.filter { $0.source == playing.source }
            : [playing]
        return Set(group.filter { $0.id != winner.id || playing.id == winner.id }
            .filter { $0.actionName != nil && supports($0.name) }
            .map(\.name))
    }

    /// HELD on 400 random runs of 1 to 6 steps over 4 requests (2 behaviors,
    /// 2 actions, from 2 apps) coming and going, with the mascot's supported
    /// inputs changing between frames: the actions whose last published
    /// value is true are those of the played app's delivered group, an
    /// action is turned off only once and only after it was on, and a frame
    /// turns at most one behavior on.
    func testI14_PublishedActionsFollowTheDeliveredGroup() {
        let names = [MascotBehaviorFamily.working.inputName, MascotBehaviorFamily.attention.inputName,
                     MascotBehaviorFamily.rest.inputName, "action::reading", "action::wave"]
        forAll(runs: 400, generate: { g -> (requests: [ChannelRequest], steps: [(toggle: Int?, supported: Set<String>)]) in
            let targets: [MascotInputTarget] = [.behavior(.working), .behavior(.attention), .action("reading"), .action("wave")]
            let requests = targets.enumerated().map { index, target in
                ChannelRequest(id: "q\(index)", source: g.pick(["a", "b"]), target: target,
                               mode: g.pick([.background, .background, .interrupt]), priority: g.pick([40, 60, 95]))
            }
            let steps = g.array(1...6) { g -> (toggle: Int?, supported: Set<String>) in
                (g.optional(0.7) { $0.int(0...3) }, Set(g.subset(names)))
            }
            return (requests, steps)
        }) { input in
            var supported = Set(names)
            var published: [MascotInput] = []
            let channel = MascotInputChannel(publish: { published.append($0) }, supportsInput: { supported.contains($0) })
            let arbiter = MascotInputArbiter(resolvedInputSink: channel, expiryScheduler: { _, _, _ in Task {} })
            var active: Set<Int> = []
            for step in input.steps {
                let before = published.count
                supported = step.supported
                if let toggle = step.toggle {
                    if active.remove(toggle) != nil {
                        arbiter.clear(id: input.requests[toggle].id)
                    } else {
                        active.insert(toggle)
                        arbiter.upsert(input.requests[toggle].requested)
                    }
                } else {
                    arbiter.publishResolved()
                }
                guard published.count > before else { continue }
                var lastValue: [String: Bool] = [:]
                for value in published where value.name.hasPrefix(MascotCanvasInput.Action.prefix) {
                    let on = value.value?.boolValue ?? false
                    if !on { try expect(lastValue[value.name] == true, "\(value.name) turned off while not on: \(input.steps)") }
                    lastValue[value.name] = on
                }
                let on = Set(lastValue.filter(\.value).keys)
                let expected = Self.expectedActions(arbiter.activeRequestedInputs, supports: { supported.contains($0) })
                try expectEqual(on, expected, "actions on after \(step)")
                let frame = published[before...].filter { $0.name.hasPrefix(MascotCanvasInput.Behavior.prefix) }
                let behaviorsOn = frame.filter {
                    MascotBehaviorFamily(behaviorInputName: $0.name) != nil && $0.value?.boolValue == true
                }
                try expect(behaviorsOn.count <= 1, "\(behaviorsOn.map(\.name)) on in one frame")
            }
        }
    }

    // MARK: - I15: what an agent app holds

    private struct SessionState: Equatable, CustomStringConvertible {
        let phase: AgentSessionActivity.Phase
        let detail: AgentSessionActivity.Detail
        var description: String { "\(phase)/\(detail)" }
    }

    private enum BehaviorStep: CustomStringConvertible {
        case snapshot([SessionState?])
        case commit(Int)
        case stop
        case start

        var description: String {
            switch self {
            case let .snapshot(sessions): return "snapshot(\(sessions.map { $0?.description ?? "-" }.joined(separator: ",")))"
            case let .commit(set): return "commit(\(set))"
            case .stop: return "stop"
            case .start: return "start"
            }
        }
    }

    private static let supportSets: [Set<String>] = [
        ["action::reading", "action::thinking", "action::tool:linear", "action::tool:linear.create_issue"],
        ["action::reading"],
        ["action::tool:linear"],
        [],
    ]

    private static func behaviorStep(_ g: inout Gen) -> BehaviorStep {
        switch g.int(0..<10) {
        case 0...6:
            return .snapshot((0..<2).map { _ in
                g.optional(0.8) { g in
                    SessionState(
                        phase: g.pick([AgentSessionActivity.Phase.idle, .running, .compacting]),
                        detail: g.pick([AgentSessionActivity.Detail.other, .reading, .thinking,
                                        .tool(candidates: ["tool:linear.create_issue", "tool:linear"])])
                    )
                }
            })
        case 7, 8: return .commit(g.int(0..<supportSets.count))
        default: return g.bool() ? .stop : .start
        }
    }

    private func runBehavior(_ steps: [BehaviorStep]) throws {
        var supported = Self.supportSets[0]
        let control = AppRuntimeMascotControl(publish: { _ in }, placeMascot: { _, _ in },
                                              supportsInput: { name in !name.hasPrefix("action::") || supported.contains(name) })
        var current: [AgentSessionActivity] = []
        var observer: (([AgentSessionActivity]) -> Void)?
        let sessions = AgentSessionsContext(
            record: { _ in },
            currentActivity: { current },
            observeActivity: { callback in
                observer = callback
                return AgentSessionActivitySubscription(id: UUID())
            },
            stopObservingActivity: { _ in observer = nil }
        )
        let context = AppRuntimeContext(
            mascot: control.context(for: "codex"), interactions: .noop, haptics: .noop,
            agent: AgentContext(sessions: sessions, tokens: .noop, permissions: .noop, lifecycle: .noop)
        )
        let controller = AgentSessionBehaviorController()
        controller.start(context: context)
        var running = true
        for step in steps {
            switch step {
            case let .snapshot(states):
                current = states.enumerated().compactMap { index, state in
                    state.map { AgentSessionActivity(sessionId: "s\(index)", phase: $0.phase, detail: $0.detail) }
                }
                observer?(current)
            case let .commit(set):
                supported = Self.supportSets[set]
                // What AppRuntimeManager.mascotRuntimeDidCommit does.
                control.runtimeMascotDidCommit()
                if running { controller.mascotDidChange() }
            case .stop:
                controller.stop()
                running = false
            case .start:
                controller.start(context: context)
                running = true
            }
            var expected: Set<String> = []
            if running {
                for activity in current {
                    let scope = "session:\(activity.sessionId):"
                    switch activity.phase {
                    case .running:
                        expected.insert(scope + "activity=" + MascotBehaviorFamily.working.inputName)
                        if let action = activity.detail.resolvedActionName(supports: { name in supported.contains(name) }) {
                            expected.insert(scope + "activity.detail=" + MascotCanvasInput.Action.inputName(for: action))
                        }
                    case .compacting:
                        expected.insert(scope + "activity=" + MascotBehaviorFamily.waiting.inputName)
                    case .idle:
                        break
                    }
                }
            }
            let held = control.activeRequests.filter { $0.source == "codex" }
            let actual = Set(held.map { ($0.dedupeKey ?? "?") + "=" + $0.name })
            try expectEqual(actual.count, held.count, "two requests for one key after \(steps)")
            try expectEqual(actual.sorted(), expected.sorted(), "requests after \(step) in \(steps)")
        }
        controller.stop()
    }

    /// HELD on 500 random runs of 1 to 8 steps over activity snapshots of 2
    /// sessions (absent, idle, running or compacting, with every detail),
    /// mascot changes between 4 supported-input sets, stop and start.
    func testI15_AnAgentAppHoldsExactlyWhatItsSessionsDo() {
        forAll(runs: 500, generate: { g in g.array(1...8) { Self.behaviorStep(&$0) } }) { steps in
            try self.runBehavior(steps)
        }
    }

    /// COUNTEREXAMPLE (fixed), minimal: [snapshot(running/thinking),
    /// commit]. The commit dropped action::thinking and the controller did
    /// not hold it again, because the activity had not changed.
    func testI15_AMascotChangeKeepsTheDetailAction() throws {
        let thinking = SessionState(phase: .running, detail: .thinking)
        try runBehavior([.snapshot([thinking, nil]), .commit(0)])
        try runBehavior([.snapshot([SessionState(phase: .running, detail: .tool(candidates: ["tool:linear.create_issue", "tool:linear"])), nil]),
                         .commit(2)])
    }
}
