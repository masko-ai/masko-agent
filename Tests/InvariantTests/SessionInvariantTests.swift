import Foundation
import XCTest
@testable import masko

/// Invariants I06 (the session state machine) and I07 (the reconciler), on
/// the real SessionStore, AgentEventLifecycleMapper and AgentSessionReconciler.
@MainActor
final class SessionInvariantTests: PropertySuite {
    private var store: SessionStore!

    override func setUp() async throws {
        store = SessionStore()
        store.clearInMemorySessions()
    }

    override func tearDown() async throws {
        store.clearInMemorySessions()
        store = nil
    }

    // MARK: - I06

    private enum Step: Hashable, CustomStringConvertible {
        case kind(AgentSessionEvent.Kind)
        case idleSessions
        case endSessions

        var description: String {
            switch self {
            case let .kind(kind): "\(kind)".replacingOccurrences(of: "masko.AgentSessionEvent.Kind.", with: "")
            case .idleSessions: "idleSessions"
            case .endSessions: "endSessions"
            }
        }

        static func == (lhs: Step, rhs: Step) -> Bool { lhs.description == rhs.description }
        func hash(into hasher: inout Hasher) { hasher.combine(description) }
    }

    private static let steps: [Step] = [
        .kind(.started), .kind(.running), .kind(.compacting), .kind(.idle), .kind(.ended),
        .kind(.subagentStarted(id: "a")), .kind(.subagentStarted(id: nil)),
        .kind(.subagentStopped(id: "a")), .kind(.subagentStopped(id: nil)),
        .idleSessions, .endSessions
    ]

    private static func sequences(upTo length: Int) -> [[Step]] {
        var all: [[Step]] = [[]]
        var layer: [[Step]] = [[]]
        for _ in 0..<length {
            layer = layer.flatMap { prefix in steps.map { prefix + [$0] } }
            all += layer
        }
        return all
    }

    private func apply(_ step: Step, to id: String) {
        switch step {
        case let .kind(kind):
            store.recordSessionEvent(AgentSessionEvent(sessionId: id, kind: kind, source: .claudeCode))
        case .idleSessions:
            store.idleSessions(ids: [id])
        case .endSessions:
            store.endSessions(ids: [id])
        }
    }

    /// The rules that hold for every sequence: ids are unique, an ended
    /// session is idle with no subagent, the count is never negative, and
    /// idle, ended and subagentStopped never create or reactivate a session.
    private func checkStructure(_ steps: [Step]) throws {
        store.clearInMemorySessions()
        let id = "i06-\(UUID().uuidString.prefix(6))"
        for step in steps {
            let before = store.sessions.first { $0.id == id }
            apply(step, to: id)
            let after = store.sessions.first { $0.id == id }
            try expectEqual(Set(store.sessions.map(\.id)).count, store.sessions.count, "duplicate ids after \(steps)")
            if let after {
                try expect(after.activeSubagentCount >= 0, "negative count after \(steps)")
                if after.status == .ended {
                    try expect(after.phase == .idle && after.activeSubagentCount == 0, "ended but \(after.phase) with \(after.activeSubagentCount) subagents after \(steps)")
                }
            }
            let passive: Bool
            switch step {
            case .kind(.idle), .kind(.ended), .kind(.subagentStopped), .idleSessions, .endSessions: passive = true
            default: passive = false
            }
            if passive {
                try expect(before != nil || after == nil, "\(step) created a session: \(steps)")
                try expect(!(before?.status == .ended && after?.status == .active), "\(step) reactivated a session: \(steps)")
            }
        }
    }

    /// PROVED up to bound: every sequence of at most 3 steps over the 9 event
    /// kinds plus idleSessions and endSessions (1463 sequences).
    func testI06_SessionStructure_exhaustiveUpTo3Steps() throws {
        for steps in Self.sequences(upTo: 3) { try checkStructure(steps) }
    }

    /// HELD on 400 random runs of 4 to 10 steps.
    func testI06_SessionStructure_randomLongerSequences() {
        forAll(runs: 400, generate: { g in g.array(4...10) { $0.pick(Self.steps) } }) { steps in
            try self.checkStructure(steps)
        }
    }

    /// The reference model the store should agree with: the count is every
    /// named subagent plus every anonymous one, subagents outlive the Stop
    /// (background agents) until the session ends, and a turn opened by a
    /// prompt stays running or compacting until its Stop.
    private func modelViolations(_ steps: [Step]) -> [String] {
        store.clearInMemorySessions()
        let id = "i06m-\(UUID().uuidString.prefix(6))"
        var named: Set<String> = []
        var anonymous = 0
        var turnOpen = false
        var exists = false
        var ended = false
        var violations: [String] = []
        for step in steps {
            let previousPhase = store.sessions.first(where: { $0.id == id })?.phase
            apply(step, to: id)
            switch step {
            // SessionStart opens a fresh session at idle, with no turn.
            case .kind(.started):
                if ended { named = []; anonymous = 0 }
                exists = true; ended = false; turnOpen = false
            case .kind(.running), .kind(.compacting):
                if ended { named = []; anonymous = 0 }
                exists = true; ended = false; turnOpen = true
            // A Stop closes the turn; background subagents keep running.
            case .kind(.idle), .idleSessions: if exists, !ended { turnOpen = false }
            case .kind(.ended), .endSessions: if exists { ended = true; turnOpen = false; named = []; anonymous = 0 }
            case let .kind(.subagentStarted(agent)):
                if ended { named = []; anonymous = 0 }
                exists = true; ended = false
                if let agent { named.insert(agent) } else { anonymous += 1 }
            case let .kind(.subagentStopped(agent)):
                if exists, !ended { if let agent { named.remove(agent) } else { anonymous = max(0, anonymous - 1) } }
            }
            guard let session = store.sessions.first(where: { $0.id == id }), session.status == .active else { continue }
            if session.activeSubagentCount != named.count + anonymous {
                violations.append("count \(session.activeSubagentCount) != \(named.count + anonymous) after \(steps)")
            }
            if turnOpen, session.phase == .idle {
                violations.append("idle inside an open turn after \(steps)")
            }
            if !turnOpen, named.isEmpty, anonymous == 0, session.phase == .running {
                violations.append("running with no turn and no subagent after \(steps)")
            }
            if case .kind(.subagentStopped) = step, previousPhase == .idle, session.phase != .idle {
                violations.append("a subagent's stop woke an idle session after \(steps)")
            }
        }
        return violations
    }

    /// COUNTEREXAMPLES (fixed), minimal:
    /// - [running, subagentStarted(a), subagentStopped(a)]: idle while the
    ///   main turn still runs (the mascot drops "working" until the next tool).
    /// - [subagentStarted(nil), subagentStarted(a)]: count 1, the anonymous
    ///   subagent is lost (the count is overwritten by the named set).
    /// - [running, subagentStarted(a), idle, subagentStopped(b)]: an idle
    ///   session went running again on another subagent's stop.
    func testI06_TheStoreFollowsTheReferenceModel() {
        let cases: [[Step]] = [
            [.kind(.running), .kind(.subagentStarted(id: "a")), .kind(.subagentStopped(id: "a"))],
            [.kind(.subagentStarted(id: nil)), .kind(.subagentStarted(id: "a"))],
            [.kind(.running), .kind(.subagentStarted(id: "a")), .kind(.idle), .kind(.subagentStopped(id: "b"))],
        ]
        for steps in cases {
            let violations = modelViolations(steps)
            XCTAssertTrue(violations.isEmpty, "\(violations)")
        }
        // A run without subagents agrees with the model on every sequence.
        let plain = Self.sequences(upTo: 4).filter { steps in
            steps.allSatisfy { step in
                if case .kind(.subagentStarted) = step { return false }
                if case .kind(.subagentStopped) = step { return false }
                return true
            }
        }
        for steps in plain {
            let violations = modelViolations(steps)
            XCTAssertTrue(violations.isEmpty, "\(violations)")
        }
    }

    /// PROVED for every hook event x the 7 policies: the mapper answers for
    /// every pair, a session start starts, a session end ends, and only the
    /// listed passive events (and Codex's late tool results) map to nothing.
    func testI06_TheMapperIsTotal() {
        let policies: [AgentLifecycleMappingPolicy] = [.claudeCode, .codex, .kimiCode, .grokBuild, .openCode, .cursor, .hermes]
        let silent: Set<HookEventType> = [
            .permissionResult, .permissionDenied, .sessionHeartbeat, .notification, .taskCompleted,
            .teammateIdle, .configChange, .worktreeCreate, .worktreeRemove
        ]
        for policy in policies {
            for type in HookEventType.allCases {
                let event = AgentEvent(hookEventName: type.rawValue, sessionId: "s", source: policy.sessionSource.appId)
                let kind = AgentEventLifecycleMapper.sessionEvent(from: event, policy: policy)?.kind
                switch type {
                case .sessionStart: XCTAssertEqual(kind, .started, "\(policy.sessionSource) \(type)")
                case .sessionEnd: XCTAssertEqual(kind, .ended, "\(policy.sessionSource) \(type)")
                case .postToolUse, .postToolUseFailure:
                    XCTAssertEqual(kind, policy.postToolUseCreatesRunningSession ? .running : nil, "\(policy.sessionSource) \(type)")
                default:
                    XCTAssertEqual(kind == nil, silent.contains(type), "\(policy.sessionSource) \(type) maps to \(String(describing: kind))")
                }
            }
        }
    }

    // MARK: - I07

    /// PROVED: every agent source has exactly one policy, policy sources are
    /// unique, and every agent app's session source has a policy.
    func testI07_EverySourceHasExactlyOnePolicy() {
        let sources = AgentSessionReconciliationPolicy.defaults.map(\.source)
        XCTAssertEqual(Set(sources).count, sources.count, "duplicate policy sources trap Dictionary(uniqueKeysWithValues:)")
        for source in AgentSource.allCases where source != .unknown {
            XCTAssertEqual(sources.filter { $0 == source }.count, 1, "\(source)")
        }
        XCTAssertTrue(Set(AgentAppSpec.all.map(\.policy.sessionSource)).isSubset(of: Set(sources)))
    }

    /// Runs one reconcile pass and waits for it to land on the main queue.
    /// The pass reads the clock once, on the main queue, when it applies.
    private func reconcile(now: Date, running: @escaping (AgentSource) -> Bool) async {
        let applied = expectation(description: "applied")
        applied.assertForOverFulfill = false
        let reconciler = AgentSessionReconciler(
            sessionStore: store,
            processStatusProvider: { source, _ in running(source) },
            modificationDateProvider: { _ in nil },
            dateProvider: {
                applied.fulfill()
                return now
            }
        )
        reconciler.reconcileIfNeeded()
        await fulfillment(of: [applied], timeout: 5)
        await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
    }

    /// HELD on 60 random runs: with every agent's process running, a session
    /// whose last event is less than 120 s old is never ended (Cursor's 30 s
    /// running silence aside, which is its documented way to end a turn
    /// without a Stop).
    func testI07_ARecentSessionIsNeverEndedWhileItsAgentRuns() async {
        let now = Date(timeIntervalSince1970: 2_000_000)
        await forAllAsync(runs: 60, generate: { g in
            g.array(1...6) { g in (source: g.pick(AgentSource.allCases), age: Double(g.int(0...119)), kind: g.pick([AgentSessionEvent.Kind.started, .running, .idle])) }
        }) { sessions in
            self.store.clearInMemorySessions()
            var ids: [String] = []
            for (index, session) in sessions.enumerated() {
                let id = "i07-\(index)-\(UUID().uuidString.prefix(4))"
                ids.append(id)
                self.store.recordSessionEvent(AgentSessionEvent(sessionId: id, kind: .running, source: session.source, occurredAt: now.addingTimeInterval(-session.age)))
                if session.kind != .running {
                    self.store.recordSessionEvent(AgentSessionEvent(sessionId: id, kind: session.kind, source: session.source, occurredAt: now.addingTimeInterval(-session.age)))
                }
            }
            await self.reconcile(now: now, running: { _ in true })
            for (index, session) in sessions.enumerated() {
                let stored = try XCTUnwrap(self.store.sessions.first { $0.id == ids[index] })
                // The phase before the pass: an ended session reads idle.
                let cursorSilence = session.source == .cursor && session.kind == .running && session.age > 30
                if stored.status == .ended {
                    try expect(cursorSilence, "\(session.source) session \(session.age) s old was ended")
                }
            }
        }
    }

    /// COUNTEREXAMPLE (fixed): a session whose source has no policy
    /// (.unknown, from an old saved list) was ended at every tick because no
    /// process can be looked for.
    func testI07_ASessionWithoutAPolicyIsNotEndedForAMissingProcess() async {
        let now = Date(timeIntervalSince1970: 2_000_000)
        store.recordSessionEvent(AgentSessionEvent(sessionId: "i07-unknown", kind: .running, source: .unknown, occurredAt: now.addingTimeInterval(-5)))
        store.recordSessionEvent(AgentSessionEvent(sessionId: "i07-codex", kind: .running, source: .codex, occurredAt: now.addingTimeInterval(-5)))
        await reconcile(now: now, running: { _ in false })
        XCTAssertEqual(store.sessions.first { $0.id == "i07-unknown" }?.status, .active)
        XCTAssertEqual(store.sessions.first { $0.id == "i07-codex" }?.status, .ended, "a local agent whose process is gone still ends")
    }

    /// COUNTEREXAMPLE (fixed): Hermes on another computer through the
    /// relay. No local hermes process matches, so every Hermes session was
    /// ended at each 10 s tick, 5 s after its last event. It now ends only
    /// after 10 minutes of silence.
    func testI07_ARemoteHermesSessionStillSendingEventsIsNotEnded() async {
        let now = Date(timeIntervalSince1970: 2_000_000)
        store.recordSessionEvent(AgentSessionEvent(sessionId: "i07-remote", kind: .running, source: .hermes, occurredAt: now.addingTimeInterval(-5)))
        store.recordSessionEvent(AgentSessionEvent(sessionId: "i07-remote-gone", kind: .running, source: .hermes, occurredAt: now.addingTimeInterval(-601)))
        await reconcile(now: now, running: { $0 != .hermes })
        XCTAssertEqual(store.sessions.first { $0.id == "i07-remote" }?.status, .active)
        XCTAssertEqual(store.sessions.first { $0.id == "i07-remote-gone" }?.status, .ended)
    }
}
