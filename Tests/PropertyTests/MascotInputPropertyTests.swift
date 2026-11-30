import Foundation
import MaskoPlayer
import XCTest
@testable import masko

/// Rules of the mascot input pipeline: arbitration, what reaches the canvas,
/// what the player is sent, and how old canvases and deliveries are read.
@MainActor
final class MascotInputPropertyTests: PropertySuite {
    private func drain() async {
        for _ in 0..<6 { await Task.yield() }
    }

    // INPUT-01 (masko-desktop mascot input transactions): a clear was dropped when a newer frame arrived before the flush, so held poses stuck.
    func testDeliveredActionValuesEqualTheLastWrittenWhateverFramesInterleaveBeforeAFlush() async {
        await forAllAsync(runs: 80, generate: { g in
            g.array(1...12) { g in (op: g.int(0..<4), action: g.int(0...2), flush: g.bool(0.3)) }
        }) { steps in
            let bus = PropertyInputBus()
            let overlay = RecordingOverlaySurface()
            let coordinator = AppStoreEnvironmentInputCoordinator(environmentMonitor: SilentEnvironment(), bus: bus, overlayRuntimeSurface: { overlay })
            coordinator.install()
            defer { coordinator.stop() }
            let control = AppRuntimeMascotControl(publish: bus.publish, placeMascot: { _, _ in }, supportsInput: { _ in true })
            let mascot = control.context(for: "app")
            var held: Set<Int> = []
            var pose = 0
            for step in steps {
                let before = bus.published.count
                switch step.op {
                case 0:
                    mascot.transaction { _ = $0.action("a\(step.action)", priority: 50, mode: .background, key: "a\(step.action)") }
                    held.insert(step.action)
                case 1:
                    mascot.transaction { $0.clearBehavior(key: "a\(step.action)") }
                    held.remove(step.action)
                case 2:
                    pose += 1
                    mascot.behavior(pose % 2 == 0 ? .working : .focus, priority: 40, mode: .background,
                                    routingPolicy: .settledPath, key: "pose")
                default:
                    let next = (step.action + 1) % 3
                    mascot.transaction {
                        $0.clearBehavior(key: "a\(step.action)")
                        _ = $0.action("a\(next)", priority: 50, mode: .background, key: "a\(next)")
                    }
                    held.remove(step.action)
                    held.insert(next)
                }
                let frames = Set(bus.published[before...].filter { $0.stage == .resolved }.compactMap { $0.metadata[MascotResolvedFrameMetadata.id] })
                try expect(frames.count <= 1, "one change arrived in \(frames.count) frames")
                if step.flush { await self.drain() }
            }
            await self.drain()
            for action in 0...2 {
                let name = "action::a\(action)"
                let delivered = overlay.lastValue(of: name)?.boolValue ?? false
                try expectEqual(delivered, held.contains(action), "\(name) on the canvas after \(steps)")
            }
        }
    }

    private static let behaviorNames = MascotBehaviorFamily.allCases.map(\.inputName)
    private static let actionNames = ["action::wave", "action::nod", "action::spin"]

    private struct Request {
        let source: Int
        let target: MascotInputTarget
        let mode: MascotInputMode
        let priority: Double
    }

    private static func requests(_ g: inout Gen) -> [Request] {
        let priorities = g.shuffled(Array(1...60)).prefix(6)
        return priorities.map { priority in
            Request(
                source: g.int(0...2),
                target: g.bool(0.7) ? .behavior(g.pick(MascotBehaviorFamily.allCases.filter { $0 != .rest })) : .action(String(g.pick(actionNames).dropFirst(8))),
                mode: g.pick([.background, .background, .exclusive, .interrupt]),
                priority: Double(priority)
            )
        }
    }

    private static func requested(_ request: Request, id: String) -> MascotRequestedInput {
        MascotRequestedInput(id: id, source: "app-\(request.source)", appId: "app-\(request.source)", target: request.target,
                             mode: request.mode, priority: request.priority)
    }

    // INPUT-02 (masko-desktop arbitration history): a behavior the mascot has no move for won, so it did nothing while a supported one waited.
    func testOnlyReadInputsAreSentAndTheBestSupportedRequestPlays() {
        forAll(runs: 300, generate: { g in
            (requests: Self.requests(&g), supported: Set(g.subset(Self.behaviorNames + Self.actionNames)))
        }) { input in
            var frames: [[MascotInput]] = []
            let channel = MascotInputChannel(publish: { input in
                if input.metadata[MascotResolvedFrameMetadata.sequence] != frames.last?.first?.metadata[MascotResolvedFrameMetadata.sequence] {
                    frames.append([])
                }
                frames[frames.count - 1].append(input)
            }, supportsInput: { input.supported.contains($0) })
            let arbiter = MascotInputArbiter(resolvedInputSink: channel, expiryScheduler: { _, _, _ in Task {} })
            for (index, request) in input.requests.enumerated() {
                arbiter.upsert(Self.requested(request, id: "r\(index)"))
            }
            let frame = try XCTUnwrap(frames.last)
            let metadataNames = Set(MascotCanvasInput.Behavior.metadataInputNames)
            for sent in frame where !metadataNames.contains(sent.name) {
                try expect(input.supported.contains(sent.name), "\(sent.name) sent to a canvas that does not read it")
            }
            let supportedActive = arbiter.activeRequestedInputs.filter { input.supported.contains($0.name) }
            guard let best = MascotRequestRanking.winner(in: supportedActive) else { return }
            let on = Set(frame.filter { $0.value?.boolValue == true }.map(\.name))
            try expect(on.contains(best.name), "\(best.name) (best supported) did not play; on: \(on.sorted())")
        }
    }

    // INPUT-03 (masko-desktop behavior routing history): metadata names were read as behaviors and the winner depended on arrival order.
    func testMetadataNamesAreNotBehaviorsAndTheWinnerIgnoresArrivalOrder() {
        for name in MascotCanvasInput.Behavior.metadataInputNames + ["behavior::interact", "interact"] {
            XCTAssertNil(MascotBehaviorFamily(behaviorInputName: name), "\(name) parsed as a behavior")
        }
        forAll(runs: 300, generate: { g -> (requests: [Request], order: [Int]) in
            // Few priorities and modes, so ties are common.
            let requests = (0..<g.int(1...6)).map { _ in
                Request(source: g.int(0...2), target: .behavior(g.pick([.working, .focus, .attention])),
                        mode: g.pick([.background, .interrupt]), priority: g.pick([40, 50]))
            }
            return (requests, g.shuffled(Array(requests.indices)))
        }) { input in
            @MainActor func winner(_ order: [Int]) -> String? {
                let arbiter = MascotInputArbiter(resolvedInputSink: NullResolvedSink(), expiryScheduler: { _, _, _ in Task {} })
                for index in order { arbiter.upsert(Self.requested(input.requests[index], id: "r\(index)")) }
                return arbiter.resolvedWinner?.id
            }
            try expectEqual(winner(input.order), winner(Array(input.requests.indices)), "winner for another arrival order")
        }
    }

    // INPUT-04 (masko-desktop multi-agent input history): one app's inputs overwrote another's and inputs that left the set stayed on.
    func testPublishedActionsAreTheWinningAppsAndEveryActionThatLeavesTurnsOffOnce() {
        enum Step { case pose(app: Int, priority: Int), action(app: Int, name: Int), dropAction(app: Int, name: Int), ask(app: Int), answer(app: Int) }
        forAll(runs: 250, generate: { g in
            g.array(1...14) { g -> Step in
                switch g.int(0..<5) {
                case 0: return .pose(app: g.int(0...1), priority: g.int(30...60))
                case 1: return .action(app: g.int(0...1), name: g.int(0...2))
                case 2: return .dropAction(app: g.int(0...1), name: g.int(0...2))
                case 3: return .ask(app: g.int(0...1))
                default: return .answer(app: g.int(0...1))
                }
            }
        }) { steps in
            var published: [MascotInput] = []
            let control = AppRuntimeMascotControl(publish: { published.append($0) }, placeMascot: { _, _ in }, supportsInput: { _ in true })
            let apps = [control.context(for: "agent-a"), control.context(for: "agent-b")]
            var on: Set<String> = []
            for step in steps {
                let before = published.count
                switch step {
                case let .pose(app, priority):
                    apps[app].behavior(.working, priority: Double(priority), mode: .background, routingPolicy: .settledPath, key: "pose")
                case let .action(app, name):
                    apps[app].transaction { _ = $0.action("x\(app)\(name)", priority: 45, mode: .background, key: "x\(name)") }
                case let .dropAction(app, name):
                    apps[app].clearBehavior(key: "x\(name)")
                case let .ask(app):
                    apps[app].behavior(.attention, priority: 95, mode: .interrupt, routingPolicy: .settledPath, key: "ask")
                case let .answer(app):
                    apps[app].clearBehavior(key: "ask")
                }
                let frame = published[before...].filter { $0.stage == .resolved && $0.name.hasPrefix(MascotCanvasInput.Action.prefix) }
                guard published.count > before else { continue }
                let winner = control.resolvedWinner
                if control.activeRequests.contains(where: { $0.mode == .interrupt }) {
                    try expectEqual(winner?.mode, .interrupt, "a waiting permission lost to \(winner.map(\.name) ?? "nothing")")
                }
                let group = MascotResolvedInputFrame.deliveredRequests(winner: winner, in: control.activeRequests)
                let expectedOn = Set(group.filter { $0.actionName != nil }.map(\.name))
                let turnedOn = Set(frame.filter { $0.value?.boolValue == true }.map(\.name))
                let turnedOff = frame.filter { $0.value?.boolValue == false }.map(\.name)
                try expectEqual(turnedOn, expectedOn, "actions on after \(step)")
                try expectEqual(turnedOff.sorted(), on.subtracting(expectedOn).sorted(), "actions turned off after \(step)")
                on = expectedOn
            }
        }
    }

    // INPUT-05 (masko-desktop player input line history): values already on were resent, a fired name was set false, a one-off fired twice.
    func testThePlayerLineSendsOnlyChangesTurnsOnFirstFiresOncePerReactionAndNeverMetadata() {
        forAll(runs: 400, generate: Self.lineSteps) { steps in
            try Self.checkLine(steps, instantRules: false)
        }
    }

    // INPUT-06 (masko-desktop player input line history): grabs and quick reactions started late, and hovering cut the playing move.
    func testOnlyReflexFrameTurnOnsAreInstant() {
        forAll(runs: 400, generate: Self.lineSteps) { steps in
            try Self.checkLine(steps, instantRules: true)
        }
    }

    private enum LineStep {
        case frame([(name: Int, on: Bool)], instant: Bool)
        case firstFrame
        case done(Int)
        case fact(Bool)
        case click
    }

    /// The names a frame can carry: two held behaviors, one metadata name,
    /// rest, a one-off and a held action.
    private static let lineNames = ["behavior::working", "behavior::focus", "behavior::hasActive", "behavior::rest", "action::wave", "action::hold"]
    private static let pulseName = "action::wave"

    private static func lineSteps(_ g: inout Gen) -> [LineStep] {
        g.array(1...16) { g -> LineStep in
            switch g.int(0..<10) {
            case 0...5:
                return .frame(g.array(1...4) { g in (g.int(0..<lineNames.count), g.bool()) }, instant: g.bool(0.3))
            case 6: return .firstFrame
            case 7: return .done(g.int(0...1))
            case 8: return .fact(g.bool())
            default: return .click
            }
        }
    }

    private static func checkLine(_ steps: [LineStep], instantRules: Bool) throws {
        let player = CallRecordingPlayer()
        let line = MascotPlayerInputLine(
            player: player,
            readNames: ["physics::isGrounded", MascotPlayerInputNames.click],
            speedInputs: []
        )
        var held: Set<String> = []
        var pending: Set<String> = []
        var queued: [String] = []
        var pulseOn = false
        var started = false
        for step in steps {
            player.calls = []
            switch step {
            case let .frame(raw, instant):
                // One value per name, as a resolved frame carries.
                var seen = Set<Int>()
                let updates = raw.filter { seen.insert($0.name).inserted }.map { item in
                    MascotPlayerInputLine.Update(
                        name: lineNames[item.name], value: .bool(item.on),
                        lifetime: lineNames[item.name] == pulseName ? .pulse : .held, requestId: "req-\(item.name)"
                    )
                }
                line.apply(updates, instant: instant)
                var expectedTrue: [String] = []
                var expectedFalse: [String] = []
                var expectedFires: [String] = []
                for update in updates where !MascotPlayerInputLine.notSent.contains(update.name) && !update.isOff {
                    if update.name == pulseName {
                        if !pulseOn {
                            pulseOn = true
                            if !pending.contains(update.name) {
                                pending.insert(update.name)
                                if started { expectedFires.append(update.name) } else { queued.append(update.name) }
                            }
                        }
                    } else if held.insert(update.name).inserted {
                        expectedTrue.append(update.name)
                    }
                }
                for update in updates where !MascotPlayerInputLine.notSent.contains(update.name) && update.isOff {
                    if update.name == pulseName { pulseOn = false } else if held.remove(update.name) != nil { expectedFalse.append(update.name) }
                }
                let calls = player.calls
                for call in calls { try expect(!MascotPlayerInputLine.notSent.contains(call.name), "sent \(call.name)") }
                try expectEqual(calls.filter { $0.kind == .on }.map(\.name), expectedTrue, "values turned on after \(step)")
                try expectEqual(calls.filter { $0.kind == .off }.map(\.name), expectedFalse, "values turned off after \(step)")
                try expectEqual(calls.filter { $0.kind == .fire }.map(\.name), expectedFires, "fires after \(step)")
                if let firstOff = calls.firstIndex(where: { $0.kind == .off }) {
                    try expect(!calls[firstOff...].contains { $0.kind != .off }, "a value turned on after one turned off")
                }
                if instantRules {
                    for call in calls {
                        try expectEqual(call.instant, instant && call.kind != .off, "instant flag of \(call)")
                    }
                }
            case .firstFrame:
                line.firstFrameShown()
                if !started {
                    started = true
                    let fires = player.calls.filter { $0.kind == .fire }.map(\.name)
                    // A one-off the frames turned off before the start is dropped (I13).
                    if !pulseOn, queued.contains(pulseName) { pending.remove(pulseName) }
                    try expectEqual(fires, queued.filter(pending.contains), "queued fires after the first frame")
                    queued = []
                }
            case let .done(index):
                _ = line.reactionDone(index == 0 ? pulseName : MascotPlayerInputNames.click)
                pending.remove(index == 0 ? pulseName : MascotPlayerInputNames.click)
                try expect(player.calls.isEmpty, "a reaction end sent a call")
            case let .fact(value):
                line.setFact("physics::isGrounded", .bool(value))
                if instantRules { try expect(!player.calls.contains { $0.instant }, "a fact went instant") }
            case .click:
                line.click()
                if instantRules { try expect(!player.calls.contains { $0.instant }, "a click went instant") }
                if !pending.contains(MascotPlayerInputNames.click) {
                    pending.insert(MascotPlayerInputNames.click)
                    if !started { queued.append(MascotPlayerInputNames.click) }
                }
            }
            for call in player.calls where call.kind == .off { try expect(call.name != pulseName, "a fired name was set false") }
        }
    }

    // INPUT-07 (masko-desktop arbiter, MascotPlayerRuntime): a one-off ended before its reaction played, or never ended.
    func testAOneOffLivesUntilItsReactionEndsOrTheHoldLimitAndHeldRequestsIgnoreReactions() {
        forAll(runs: 400, generate: { g in
            (pulse: g.bool(), ttl: Double(g.int(1...5)), pending: g.bool(0.7),
             done: g.optional(0.6) { Double($0.int(0...45)) })
        }) { input in
            let start = Date(timeIntervalSince1970: 1_000_000)
            var timers: [(at: Date, fire: () -> Void)] = []
            var now = start
            let arbiter = MascotInputArbiter(resolvedInputSink: NullResolvedSink(), expiryScheduler: { _, interval, fire in
                timers.append((now.addingTimeInterval(interval), fire))
                return Task {}
            })
            var reactionPending = input.pending
            arbiter.isReactionPending = { _ in reactionPending }
            arbiter.upsert(MascotRequestedInput(
                id: "one-off", source: "app", target: .action("wave"), priority: 50,
                expiresAt: start.addingTimeInterval(input.ttl), inputLifetime: input.pulse ? .pulse : .held
            ), now: start)
            let limit = MascotInputArbiter.reactionHoldLimit
            let expectedEnd: Double
            if input.pulse, let done = input.done, done < input.ttl {
                expectedEnd = done
            } else if input.pulse, input.pending {
                expectedEnd = min(input.done ?? .infinity, input.ttl + limit)
            } else {
                expectedEnd = input.ttl
            }
            for t in stride(from: 0.0, through: 50, by: 0.5) {
                let target = start.addingTimeInterval(t)
                while let next = timers.indices.filter({ timers[$0].at <= target }).min(by: { timers[$0].at < timers[$1].at }) {
                    let timer = timers.remove(at: next)
                    now = timer.at
                    timer.fire()
                }
                now = target
                if let done = input.done, done == t {
                    reactionPending = false
                    arbiter.reactionFinished(requestIds: ["one-off"], now: target)
                }
                let alive = arbiter.activeRequestedInputs.contains { $0.id == "one-off" }
                try expectEqual(alive, t < expectedEnd, "request alive at \(t) s (ends at \(expectedEnd))")
            }
        }
        // Teardown hands back every request still waiting for its reaction.
        forAll(runs: 100, generate: { g in g.array(0...6) { g in (name: g.int(0...2), request: g.int(0...4)) } }) { fires in
            let line = MascotPlayerInputLine(player: CallRecordingPlayer(), readNames: [], speedInputs: [])
            for fire in fires {
                line.apply([MascotPlayerInputLine.Update(name: "action::f\(fire.name)", value: .bool(true), lifetime: .pulse, requestId: "q\(fire.request)")])
                line.apply([MascotPlayerInputLine.Update(name: "action::f\(fire.name)", value: .bool(false), lifetime: .pulse)])
            }
            try expectEqual(line.abandonPendingFires(), Set(fires.map { "q\($0.request)" }), "requests returned at teardown")
            try expectEqual(line.abandonPendingFires(), [], "a second teardown returned requests")
        }
    }

    // INPUT-08 (masko-desktop mascot change history): changing mascot dropped every held action, so a held pose showed nothing.
    func testAfterAMascotChangeEveryRunningAppHoldsItsRequestsAgain() throws {
        forAll(runs: 80, generate: { g in g.array(1...6) { g in g.int(0...2) } }) { commits in
            let (bus, sandbox) = makeTestBus()
            defer { bus.stopAll(); sandbox.cleanup() }
            let manager = AppRuntimeManager()
            let apps = (0..<2).map { PosingApp(id: "poser-\($0)") }
            apps.forEach(manager.register)
            try manager.start(bus: bus)
            var last: Int?
            var changes = 0
            for snapshot in commits {
                manager.mascotRuntimeDidCommit(Self.snapshot(snapshot))
                if last != snapshot { changes += 1 }
                last = snapshot
                for app in apps {
                    try expectEqual(app.changes, changes, "mascot changes seen by \(app.id)")
                    let held = manager.activeMascotRequests.filter { $0.source == app.id }
                    try expect(held.contains { $0.family == .working }, "\(app.id) lost its held pose")
                    try expect(held.contains { $0.actionName == "hold" }, "\(app.id) lost its held action")
                }
            }
            manager.stop()
        }
    }

    private static func snapshot(_ index: Int) -> MascotRuntimeSnapshot {
        MascotRuntimeSnapshot(id: "m\(index)", mascotId: nil, name: "M\(index)", origin: "test", listingId: nil, slug: nil,
                              graphVersion: "1", initialNode: "n", inputNames: [], behaviors: [], actions: ["hold"])
    }

    // INPUT-09 (masko-desktop grab history): the held pose stuck after a grab when dropped came first or never came.
    func testOnceAGrabIsOverNoHeldRequestRemains() async {
        enum Signal: CaseIterable { case grab, pickUp, shake, shakeEnd, drop, release, hover, hoverEnd }
        await forAllAsync(runs: 60, generate: { g in g.array(1...10) { g in g.pick(Signal.allCases) } }) { signals in
            let control = AppRuntimeMascotControl(publish: { _ in }, placeMascot: { _, _ in }, supportsInput: { _ in true })
            let context = AppRuntimeContext(mascot: control.context(for: MaskoCoreSystemApp.appID), interactions: .noop, haptics: .noop, agent: .noop)
            let app = MaskoCoreSystemApp(heldShakeEndSettleDelay: 0, isContinuousGrabHapticsEnabled: { false })
            defer { app.stop() }
            var holding = false
            for signal in signals {
                switch signal {
                case .grab: app.onInput(MaskoCoreSystemApp.grabbingInputName, value: .bool(true), context: context); holding = true
                case .pickUp: app.onInput(MaskoCoreSystemApp.pickedUpInputName, value: .bool(true), context: context); holding = true
                case .shake: app.onInput(MaskoCoreSystemApp.heldShakingInputName, value: .bool(true), context: context)
                case .shakeEnd: app.onInput(MaskoCoreSystemApp.heldShakingInputName, value: .bool(false), context: context)
                case .drop: app.onInput(MaskoCoreSystemApp.droppedInputName, value: .bool(true), context: context); holding = false
                case .release: app.onInput(MaskoCoreSystemApp.grabbingInputName, value: .bool(false), context: context); holding = false
                case .hover: app.onInput(MaskoCoreSystemApp.hoveringInputName, value: .bool(true), context: context)
                case .hoverEnd: app.onInput(MaskoCoreSystemApp.hoveringInputName, value: .bool(false), context: context)
                }
            }
            // A shake end settles after a delay (0 here); wait for it.
            await app.settlePendingShakeEnd()
            let heldFamilies: Set<MascotBehaviorFamily> = [.heldContact, .heldShake]
            let held = control.activeRequests.filter { $0.family.map(heldFamilies.contains) == true }
            if !holding {
                try expect(held.isEmpty, "held requests after the gesture ended: \(held.map(\.name)) for \(signals)")
            } else {
                try expect(held.contains { $0.family == .heldContact || $0.family == .heldShake }, "a grab without a held pose")
            }
            try expect(MascotBehaviorFamily(rawValue: "interact") == nil, "interact is a behavior again")
        }
    }

    // INPUT-10 (masko-desktop playback analytics history): a previous request's id was attached to unrelated loops.
    func testAClipCarriesOnlyTheResolutionOfTheFrameItPlaysFor() {
        forAll(runs: 400, generate: { g in
            g.array(1...12) { g in (origin: g.optional(0.5) { $0.int(0...99) }, turnsOn: g.bool(0.7)) }
        }) { frames in
            var current: MascotInputOrigin?
            var attributed: Int?
            for frame in frames {
                let origin = frame.origin.map { MascotInputOrigin(requestId: "r\($0)", appId: "app", resolutionId: "res-\($0)") }
                let updates = [
                    MascotOverlayInputUpdate(name: "behavior::working", value: .bool(frame.turnsOn)),
                    MascotOverlayInputUpdate(name: "action::wave", value: .bool(false)),
                ]
                current = MascotPlayerRuntime.playbackOrigin(current: current, frameOrigin: origin, updates: updates)
                // The clip that plays next belongs to the last frame that
                // named a request or changed what plays.
                if frame.origin != nil || frame.turnsOn { attributed = frame.origin }
                try expectEqual(current?.resolutionId, attributed.map { "res-\($0)" }, "resolution after \(frames)")
                let properties = current.map {
                    AnalyticsService.mascotPlaybackProperties(animationId: "a", animationLabel: "Idle", isLoop: true, edgeId: nil, nodeId: nil, origin: $0)
                }
                try expectEqual(properties?["resolution_id"] as? String, attributed.map { "res-\($0)" }, "playback event resolution")
            }
        }
    }

    // INPUT-11 (masko-desktop config decode history): a fractional priority or a sound without a file failed the whole mascot.
    func testEdgesDecodeWithAnyPriorityAndSoundAndEmptyConditionGroupsMeanNoCondition() throws {
        forAll(runs: 400, generate: { g -> (priority: Any?, sound: Any?, groups: [[Bool]]?, flat: Int) in
            let priority: Any? = g.pick([nil, g.int(-50...50), Double(g.int(-400...400)) / 8, 1e9] as [Any?])
            let sound: Any? = g.pick([nil, NSNull(), [String: Any](), ["url": "https://cdn.masko.ai/s.mp3"], ["url": NSNull(), "loop": true], ["volume": 0.5]] as [Any?])
            let groups: [[Bool]]? = g.optional(0.7) { g in g.array(0...3) { g in g.array(0...2) { g in g.bool() } } }
            return (priority, sound, groups, g.int(0...2))
        }) { input in
            func condition(_ flag: Bool) -> [String: Any] { ["input": "behavior::working", "value": flag] }
            var edge: [String: Any] = [
                "id": "e1", "source": "n1", "target": "n1", "isLoop": true, "duration": 2,
                "videos": ["hevc": "https://cdn.masko.ai/a.mov"],
                "conditions": (0..<input.flat).map { condition($0 == 0) },
            ]
            if let priority = input.priority { edge["priority"] = priority }
            if let sound = input.sound { edge["sound"] = sound }
            if let groups = input.groups { edge["conditionGroups"] = groups.map { $0.map(condition) } }
            let config: [String: Any] = ["version": "1", "name": "m", "initialNode": "n1", "autoPlay": true,
                                         "nodes": [["id": "n1", "name": "Idle"]], "edges": [edge]]
            let data = try JSONSerialization.data(withJSONObject: config)
            let decoded = try JSONDecoder().decode(MaskoAnimationConfig.self, from: data)
            let parsed = try XCTUnwrap(decoded.edges.first)
            if let priority = input.priority as? Int { try expectEqual(parsed.priority, Double(priority), "integer priority") }
            if let priority = input.priority as? Double { try expectEqual(parsed.priority, priority, "fractional priority") }
            let hasSoundFile = (input.sound as? [String: Any])?["url"] is String
            try expectEqual(parsed.sound?.url != nil, hasSoundFile, "a sound without a file plays nothing")
            // The main loop: unconditioned when every group is empty, or when
            // there are no groups and no flat conditions.
            let groupsAreConditions = input.groups.map { !$0.isEmpty } ?? false
            let unconditioned = groupsAreConditions ? input.groups!.allSatisfy(\.isEmpty) : input.flat == 0
            let other = MaskoAnimationEdge(id: "e0", source: "n1", target: "n1", isLoop: true, duration: 1,
                                           conditions: [MaskoAnimationCondition(input: "behavior::focus")], videos: MaskoAnimationVideos(webm: nil, hevc: "https://x/b.mov"))
            let main = MaskoAnimationConfig.mainLoopEdge(among: [other, parsed])
            try expectEqual(main?.id, unconditioned ? "e1" : "e0", "main loop for groups \(String(describing: input.groups)) flat \(input.flat)")
            // Integers keep their exact value through the Mac's JSON copy.
            let value = try JSONDecoder().decode(MascotJSONValue.self, from: Data("{\"deliverySchemaVersion\": 1, \"p\": \(input.flat)}".utf8))
            let text = String(data: try JSONEncoder().encode(value), encoding: .utf8) ?? ""
            try expect(text.contains("\"deliverySchemaVersion\":1") && !text.contains("1.0"), "an integer changed: \(text)")
        }
    }

    private static let inputPool = [
        "claudeCode::isIdle", "claudeCode::isWorking", "claudeCode::isAlert", "claudeCode::isCompacting", "claudeCode::hasPending",
        "claudeCode::custom", "loopCount", "nodeTime", "agent::isIdle", "agent::isWorking", "agent::isAlert", "agent::hasPending",
        "agent::isCompacting", "behavior::interact", "behavior::working", "action::wave", "node::loopCount", "physics::isGrounded",
    ]

    private static func config(_ g: inout Gen) -> MaskoAnimationConfig {
        func condition(_ g: inout Gen) -> MaskoAnimationCondition {
            MaskoAnimationCondition(input: g.pick(inputPool), op: g.pick(["==", ">="]), value: g.bool() ? .bool(g.bool()) : .number(Double(g.int(0...9))))
        }
        let edges = (0..<g.int(1...5)).map { index -> MaskoAnimationEdge in
            MaskoAnimationEdge(
                id: "e\(index)", source: "n\(g.int(0...2))", target: "n\(g.int(0...2))", isLoop: g.bool(), duration: 1,
                conditions: g.optional(0.7) { g in g.array(0...3, condition) },
                conditionGroups: g.optional(0.5) { g in g.array(0...2) { g in g.array(0...2, condition) } },
                videos: MaskoAnimationVideos(webm: nil, hevc: "https://cdn.masko.ai/\(index).mov"),
                priority: g.optional(0.5) { Double($0.int(0...9)) }
            )
        }
        return MaskoAnimationConfig(
            version: "1", name: "m", initialNode: "n0", autoPlay: true,
            nodes: (0...2).map { MaskoAnimationNode(id: "n\($0)", name: "N\($0)", transparentThumbnailUrl: nil) },
            edges: edges,
            inputs: g.optional(0.5) { g in g.array(0...3) { g in MaskoAnimationInput(name: g.pick(inputPool), type: "boolean", defaultValue: .bool(false), system: nil) } }
        )
    }

    private static func names(_ config: MaskoAnimationConfig) -> [[String]] {
        config.edges.map { edge in
            (edge.conditions ?? []).map(\.input) + (edge.conditionGroups ?? []).flatMap { $0.map(\.input) }
        }
    }

    // INPUT-13 (masko-desktop legacy canvas history): old claudeCode::* names never matched.
    func testTheUpgradeRenamesEveryLegacyNameOnceAndTheDeliveryGetsTheSameNames() {
        forAll(runs: 300, generate: Self.config) { config in
            let once = MascotConfigUpgrader.upgrade(config)
            let twice = MascotConfigUpgrader.upgrade(once)
            for name in Self.names(once).flatMap({ $0 }) + (once.inputs ?? []).map(\.name) {
                try expectEqual(MascotConfigUpgrader.inputName(for: name), name, "legacy name \(name) left after the upgrade")
            }
            try expect(!MascotConfigUpgrader.needsUpgrade(once), "an upgraded config still needs an upgrade")
            try expectEqual(Self.names(twice), Self.names(once), "upgrading twice differs from once")
            try expectEqual(once.edges.map(\.id), config.edges.map(\.id), "edge ids changed")
            try expectEqual(once.edges.map(\.priority), config.edges.map(\.priority), "priorities changed")
            try expectEqual(once.initialNode, config.initialNode, "initial node changed")
            for (before, after) in zip(Self.names(config), Self.names(once)) {
                try expectEqual(after, before.map(MascotConfigUpgrader.inputName(for:)), "a name changed other than by its rename")
            }
            var delivery = MascotDeliveryDocument.wrapping(config)
            delivery.applyMacUpgrades()
            try expectEqual(delivery.readInputNames, Set(Self.names(once).flatMap { $0 }), "the delivery reads other names than the config")
        }
    }

    // INPUT-16 (masko-desktop preview history): previews showed whichever loop came first instead of the initial state.
    func testTheFirstMediaFileIsTheInitialPosesLoop() {
        forAll(runs: 400, generate: { g in
            (initial: g.int(0...2), edges: g.array(1...7) { g in (source: g.int(0...2), isLoop: g.bool(), video: g.bool(0.85)) })
        }) { input in
            let edges: [[String: Any]] = input.edges.enumerated().map { index, edge in
                var value: [String: Any] = ["id": "e\(index)", "source": "n\(edge.source)", "target": "n\(edge.source)", "isLoop": edge.isLoop]
                value["videos"] = edge.video ? ["hevc": "https://cdn.masko.ai/clip-\(index).mov"] : [String: Any]()
                return value
            }
            let document = MascotDeliveryDocument(root: ["runtimeGraph": [
                "initialNode": "n\(input.initial)",
                "nodes": (0...2).map { ["id": "n\($0)", "transparentThumbnailUrl": "https://cdn.masko.ai/still-\($0).png"] },
                "edges": edges,
            ]])
            let initialLoops = input.edges.enumerated()
                .filter { $0.element.source == input.initial && $0.element.isLoop && $0.element.video }
                .map { "https://cdn.masko.ai/clip-\($0.offset).mov" }
            guard let first = document.mediaFiles.first else {
                throw PropertyFailure(message: "no media at all")
            }
            if let expected = initialLoops.first {
                try expectEqual(first.url.absoluteString, expected, "first media file")
                try expectEqual(first.kind, .video, "first media kind")
            }
        }
    }
}

// MARK: - Test doubles

/// A bus that delivers every input to matching subscribers at once.
@MainActor
final class PropertyInputBus: MascotInputBus {
    private(set) var published: [MascotInput] = []
    private var subscribers: [MascotInputSubscription: (MascotInput) -> Void] = [:]

    func publish(_ input: MascotInput) {
        published.append(input)
        for (subscription, handler) in subscribers
        where (subscription.stage == nil || subscription.stage == input.stage)
            && (subscription.name == nil || subscription.name == input.name) {
            handler(input)
        }
    }

    func subscribe(stage: MascotInputStage?, name: String?, onInput: @escaping (MascotInput) -> Void) -> MascotInputSubscription {
        let subscription = MascotInputSubscription(stage: stage, name: name)
        subscribers[subscription] = onInput
        return subscription
    }

    func unsubscribe(_ subscription: MascotInputSubscription) {
        subscribers[subscription] = nil
    }
}

/// An overlay that keeps every value it is given, in order.
@MainActor
final class RecordingOverlaySurface: MascotOverlayRuntimeSurface {
    private(set) var values: [(name: String, value: ConditionValue)] = []

    func lastValue(of name: String) -> ConditionValue? {
        values.last { $0.name == name }?.value
    }

    func setMascotInput(name: String, value: ConditionValue, loopExitMode: MascotBehaviorLoopExitMode,
                        routingPolicy: MascotRoutingPolicy?, payload: MascotBehaviorPayload?, options: MascotOverlayInputOptions) {
        values.append((name, value))
    }

    func setMascotInputs(_ updates: [MascotOverlayInputUpdate], evaluationInputName: String, loopExitMode: MascotBehaviorLoopExitMode,
                         routingPolicy: MascotRoutingPolicy?, payload: MascotBehaviorPayload?, options: MascotOverlayInputOptions) {
        values.append(contentsOf: updates.map { ($0.name, $0.value) })
    }

    func refreshMascotInputSnapshot() {}
    func supportsMascotInput(_ name: String) -> Bool { true }
}

@MainActor
private final class SilentEnvironment: EnvironmentInputMonitoring {
    var onInputChanged: ((String, ConditionValue) -> Void)?
    func start() {}
    func stop() {}
}

@MainActor
private final class NullResolvedSink: MascotResolvedInputSink {
    func publishResolvedInputs(_ frame: MascotResolvedInputFrame) {}
}

/// A player that keeps typed calls.
@MainActor
private final class CallRecordingPlayer: MascotPlayerDriving {
    enum Kind { case on, off, number, fire }
    struct Call: CustomStringConvertible {
        let kind: Kind
        let name: String
        let instant: Bool
        var description: String { "\(kind) \(name)\(instant ? " instant" : "")" }
    }

    var onEvent: ((MaskoPlayer.Event) -> Void)?
    var sound = false
    var calls: [Call] = []

    func set(_ name: String, _ value: Bool, instant: Bool) { calls.append(Call(kind: value ? .on : .off, name: name, instant: instant)) }
    func set(_ name: String, _ value: Double, instant: Bool) { calls.append(Call(kind: .number, name: name, instant: instant)) }
    func fire(_ name: String, instant: Bool) { calls.append(Call(kind: .fire, name: name, instant: instant)) }
    func updateDelivery(_ json: Data) -> Bool { true }
    func destroy() {}
}

/// An app that holds a pose and an action, and asks for the action again
/// when the mascot changes.
@MainActor
private final class PosingApp: MaskoSystemApp {
    let id: String
    let subscriptions: [MaskoAppSubscription] = []
    private(set) var changes = 0
    private var context: AppRuntimeContext?

    init(id: String) { self.id = id }

    func start(context: AppRuntimeContext) throws {
        self.context = context
        context.mascot.behavior(.working, priority: 50, mode: .background, routingPolicy: .settledPath, key: "pose")
        holdAction()
    }

    func stop() { context = nil }

    func onMascotChanged(_ mascot: MascotRuntimeSnapshot) {
        changes += 1
        holdAction()
    }

    private func holdAction() {
        context?.mascot.transaction { _ = $0.action("hold", priority: 50, mode: .background, key: "hold") }
    }
}
