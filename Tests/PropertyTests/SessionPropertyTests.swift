import Foundation
import XCTest
@testable import masko

/// Rules of agent sessions: the store, the lifecycle mapping, the
/// reconciler and the mascot requests that follow them, checked on
/// generated event sequences.
@MainActor
final class SessionPropertyTests: PropertySuite {
    private var store: SessionStore!

    override func setUp() async throws {
        store = SessionStore()
    }

    override func tearDown() async throws {
        store = nil
    }

    private func session(_ id: String) -> AgentSession? {
        store.sessions.first { $0.id == id }
    }

    private static let kinds: [AgentSessionEvent.Kind] = [
        .started, .running, .compacting, .idle, .ended, .subagentStarted(id: "a"), .subagentStopped(id: "a")
    ]

    // MARK: - HOOK-14

    // HOOK-14 (masko-desktop 27b62d1, v0.16.3): a session kept its first terminal pid forever.
    func testSessionPidsAreTheMostRecentNonNilValuesSeen() {
        forAll(generate: { g in
            g.array(1...15) { g in
                (g.pick(Self.kinds), g.optional(0.5) { $0.int(2...99_999) }, g.optional(0.5) { $0.int(2...99_999) })
            }
        }) { steps in
            let id = "pid-\(UUID().uuidString)"
            var terminal: Int?
            var shell: Int?
            var exists = false
            for (kind, terminalPid, shellPid) in steps {
                let creates: Bool
                switch kind {
                case .started, .running, .compacting, .subagentStarted: creates = true
                default: creates = false
                }
                guard exists || creates else { continue }
                exists = true
                self.store.recordSessionEvent(AgentSessionEvent(
                    sessionId: id, kind: kind, source: .claudeCode, terminalPid: terminalPid, shellPid: shellPid
                ))
                terminal = terminalPid ?? terminal
                shell = shellPid ?? shell
                try expectEqual(self.session(id)?.terminalPid, terminal, "terminal pid")
                try expectEqual(self.session(id)?.shellPid, shell, "shell pid")
            }
        }
    }

    // MARK: - CLAUDE-05 / CLAUDE-18

    private func makeController(appId: String, control: AppRuntimeMascotControl) -> (AgentSessionBehaviorController, ActivityFeed) {
        let feed = ActivityFeed()
        let sessions = AgentSessionsContext(
            record: { _ in },
            currentActivity: { [feed] in feed.current },
            observeActivity: { [feed] callback in
                feed.observer = callback
                return AgentSessionActivitySubscription(id: UUID())
            },
            stopObservingActivity: { [feed] _ in feed.observer = nil }
        )
        let context = AppRuntimeContext(
            mascot: control.context(for: appId),
            interactions: .noop,
            haptics: .noop,
            agent: AgentContext(sessions: sessions, tokens: .noop, permissions: .noop, lifecycle: .noop)
        )
        let controller = AgentSessionBehaviorController()
        controller.start(context: context)
        return (controller, feed)
    }

    private static func activityGen(_ g: inout Gen) -> [AgentSessionActivity] {
        let ids = g.subset(["s1", "s2", "s3", "s4"])
        return ids.map { AgentSessionActivity(sessionId: $0, phase: g.pick([.idle, .running, .compacting])) }
    }

    // CLAUDE-05 (masko-desktop session-store history): a missed clear left the mascot working forever.
    func testMascotIsWorkingExactlyWhileASessionRuns() {
        forAll(runs: 150, generate: { g in g.array(1...12) { g in Self.activityGen(&g) } }) { steps in
            var published = 0
            let control = AppRuntimeMascotControl(publish: { _ in published += 1 }, placeMascot: { _, _ in }, supportsInput: { _ in true })
            let (controller, feed) = self.makeController(appId: "claude-code", control: control)
            defer { controller.stop() }
            for activity in steps + [[]] {
                feed.current = activity
                feed.observer?(activity)
                let working = control.activeRequests.filter { $0.family == .working }.count
                let waiting = control.activeRequests.filter { $0.family == .waiting }.count
                try expectEqual(working, activity.filter { $0.phase == .running }.count, "working requests for \(activity)")
                try expectEqual(waiting, activity.filter { $0.phase == .compacting }.count, "waiting requests for \(activity)")
                let before = published
                feed.observer?(activity)
                try expectEqual(published, before, "an unchanged phase list published again")
            }
            try expect(control.activeRequests.isEmpty, "requests left once every session is gone")
        }
    }

    // CLAUDE-18 (masko-desktop session pause history): pausing an agent touched other agents' sessions.
    func testStoppingOneAgentClearsOnlyThatAgentsMascotRequestsAndStats() {
        forAll(runs: 120, generate: { g in (Self.activityGen(&g), Self.activityGen(&g)) }) { codexActivity, claudeActivity in
            let control = AppRuntimeMascotControl(publish: { _ in }, placeMascot: { _, _ in }, supportsInput: { _ in true })
            let (codex, codexFeed) = self.makeController(appId: "codex", control: control)
            let (claude, claudeFeed) = self.makeController(appId: "claude-code", control: control)
            defer { claude.stop() }
            codexFeed.current = codexActivity
            codexFeed.observer?(codexActivity)
            claudeFeed.current = claudeActivity
            claudeFeed.observer?(claudeActivity)
            let claudeBefore = control.activeRequests.filter { $0.appId == "claude-code" }.compactMap(\.dedupeKey).sorted()

            codex.stop()
            try expect(control.activeRequests.allSatisfy { $0.appId != "codex" }, "codex requests left after it stopped")
            try expectEqual(control.activeRequests.filter { $0.appId == "claude-code" }.compactMap(\.dedupeKey).sorted(), claudeBefore, "claude requests changed")

            let reader = FakeSessionReader()
            reader.sessions = codexActivity.map { Self.session($0, source: .codex) } + claudeActivity.map { Self.session($0, source: .claudeCode) }
            let stats = ControlSessionSurface(sessionReader: reader).agentStatsDisplayState(
                allowedSourceAppIds: ["claude-code"], activeInteractionCount: 0, activeRequestSourceIds: []
            )
            try expect(!stats.sourceAppIds.contains("codex"), "the pill still counts the stopped agent")
            try expectEqual(stats.stats.runningSessionCount, claudeActivity.filter { $0.phase == .running }.count, "claude running count")
        }
    }

    private static func session(_ activity: AgentSessionActivity, source: AgentSource, subagents: Int = 0) -> AgentSession {
        let phase: AgentSession.Phase
        switch activity.phase {
        case .idle: phase = .idle
        case .running: phase = .running
        case .compacting: phase = .compacting
        }
        return AgentSession(
            id: "\(source.appId)-\(activity.sessionId)", projectDir: "/tmp/p", projectName: "p", agentSource: source,
            status: .active, phase: phase, eventCount: 1, startedAt: Date(), lastEventAt: Date(), activeSubagentCount: subagents
        )
    }

    // MARK: - CODEX-21

    // CODEX-21 (masko-desktop stats pill history): the pill stayed on screen with all zeros.
    func testStatsPillIsVisibleExactlyWhenAMetricIsNonZero() {
        forAll(generate: { g in
            (sessions: g.array(0...4) { g in (Self.activityGen(&g).first ?? AgentSessionActivity(sessionId: "s0", phase: .idle), g.int(0...2), g.bool(0.8)) },
             interactions: g.pick([0, 0, 0, 1, 2]))
        }) { input in
            let reader = FakeSessionReader()
            reader.sessions = input.sessions.enumerated().map { index, item in
                var session = Self.session(AgentSessionActivity(sessionId: "\(index)", phase: item.0.phase), source: .claudeCode, subagents: item.1)
                session.status = item.2 ? .active : .ended
                return session
            }
            let state = ControlSessionSurface(sessionReader: reader).agentStatsDisplayState(
                allowedSourceAppIds: nil, activeInteractionCount: input.interactions, activeRequestSourceIds: []
            )
            let s = state.stats
            let anyMetric = s.activeSessionCount + s.activeSubagentCount + s.compactCount + s.activeInteractionCount + s.runningSessionCount > 0
            try expectEqual(state.isVisible, anyMetric, "visibility for \(s)")
            let active = reader.activeSessions
            try expectEqual(s.runningSessionCount, active.filter { $0.phase == .running }.count, "running")
            try expectEqual(s.activeSubagentCount, active.reduce(0) { $0 + $1.activeSubagentCount }, "subagents")
        }
    }

    // MARK: - CLAUDE-07 / CLAUDE-16

    // CLAUDE-07 (masko-desktop session load history): after a crash, sessions loaded running or compacting.
    func testLoadedSessionsAreNeverRunningOrCompactingAndHaveNoSubagents() {
        forAll(runs: 60, generate: { g in
            g.array(0...6) { g -> AgentSession in
                AgentSession(
                    id: "load-\(g.identifier())-\(g.int(0...9_999))", projectDir: g.optional { $0.path() }, projectName: nil,
                    agentSource: g.pick(AgentSource.allCases), status: g.bool() ? .active : .ended,
                    phase: g.pick([.idle, .running, .compacting]), eventCount: g.int(0...50), startedAt: Date(),
                    lastEventAt: Date(), activeSubagentCount: g.int(0...4)
                )
            }
        }) { saved in
            LocalStorage.save(saved, to: "sessions.json")
            defer { LocalStorage.save([AgentSession](), to: "sessions.json") }
            let loaded = SessionStore()
            try expectEqual(loaded.sessions.count, saved.count, "sessions lost on load")
            for session in loaded.sessions {
                try expect(session.phase == .idle, "\(session.id) loaded \(session.phase)")
                try expectEqual(session.activeSubagentCount, 0, "\(session.id) subagents")
            }
        }
    }

    // CLAUDE-16 (masko-desktop doctor history): the doctor's test hook made fake sessions and counted as real.
    func testDoctorTestEventsNeverBecomeSessionsOrRealHooks() {
        let marker = "Doctor\(UUID().uuidString.prefix(8))"
        forAll(generate: { g in
            (event: g.pick(HookInstaller.claude.events + ["MaskoDoctorPing"]),
             doctor: g.bool(0.7), suffix: g.identifier(),
             policy: g.pick([AgentLifecycleMappingPolicy.claudeCode, .codex, .cursor, .kimiCode, .hermes]))
        }) { input in
            let sessionId = input.doctor ? "doctor-test-\(input.suffix)" : "real-\(input.suffix)"
            let event = AgentEvent(hookEventName: input.event, sessionId: sessionId, toolName: "Bash", source: "claude-code")
            let mapped = AgentEventLifecycleMapper.sessionEvent(from: event, policy: input.policy)
            if input.doctor || input.event == "MaskoDoctorPing" {
                try expect(mapped == nil, "doctor event mapped to a session: \(input.event)")
            }
            let before = HookDiagnostics.shared.realHookCount { $0.hookEventName == marker }
            HookDiagnostics.shared.record(.init(
                receivedAt: Date(), stage: "local_server_decode", hookEventName: marker, source: "claude-code",
                assistantClientKind: "claude", sessionId: sessionId, route: "/hook", connectorId: nil, status: "decoded", detail: nil
            ))
            let after = HookDiagnostics.shared.realHookCount { $0.hookEventName == marker }
            if input.doctor {
                try expect(after <= before, "a doctor hook counted as real")
            } else {
                try expect(after >= 1, "a real hook was not counted")
            }
        }
        let leftover = AgentSession(id: "doctor-test-left", projectDir: nil, projectName: nil, status: .active, eventCount: 1, startedAt: Date(), lastEventAt: Date())
        LocalStorage.save([leftover], to: "sessions.json")
        defer { LocalStorage.save([AgentSession](), to: "sessions.json") }
        XCTAssertTrue(SessionStore().sessions.isEmpty)
    }

    // MARK: - CLAUDE-08 / CLAUDE-09 / CLAUDE-10

    // CLAUDE-08 (masko-desktop compact history): the mascot stayed in the compact animation.
    func testCompactingEndsOnPostCompactStopFailureAndSubagentEvents() {
        let names = ["PreCompact", "PostCompact", "Stop", "StopFailure", "SubagentStart", "SubagentStop", "PreToolUse", "UserPromptSubmit", "Notification"]
        let clears: Set<String> = ["PostCompact", "Stop", "StopFailure", "SubagentStart", "SubagentStop"]
        forAll(generate: { g in g.array(1...20) { g in g.pick(names) } }) { sequence in
            let id = "compact-\(UUID().uuidString)"
            for (index, name) in (["SessionStart"] + sequence).enumerated() {
                let event = AgentEvent(hookEventName: name, sessionId: id, source: "claude-code", agentId: "agent-\(index % 3)")
                if let sessionEvent = AgentEventLifecycleMapper.sessionEvent(from: event, policy: .claudeCode) {
                    self.store.recordSessionEvent(sessionEvent)
                }
                if clears.contains(name) {
                    try expect(self.session(id)?.phase != .compacting, "still compacting after \(name) in \(sequence)")
                }
            }
        }
    }

    // CLAUDE-09 (masko-desktop subagent history): repeated starts counted subagents twice.
    func testSubagentCountIsTheSetOfStartedNotStoppedIds() {
        forAll(generate: { g in
            g.array(1...25) { g -> AgentSessionEvent.Kind in
                let id = g.pick(["a", "b", "c", "d"])
                switch g.int(0..<10) {
                case 0...3: return .subagentStarted(id: id)
                case 4...7: return .subagentStopped(id: id)
                case 8: return .ended
                default: return g.pick([.running, .idle, .started])
                }
            }
        }) { kinds in
            let sessionId = "sub-\(UUID().uuidString)"
            self.store.recordSessionEvent(AgentSessionEvent(sessionId: sessionId, kind: .started, source: .claudeCode))
            var started: Set<String> = []
            var ended = false
            for kind in kinds {
                self.store.recordSessionEvent(AgentSessionEvent(sessionId: sessionId, kind: kind, source: .claudeCode))
                switch kind {
                case let .subagentStarted(id?): started.insert(id); ended = false
                case let .subagentStopped(id?) where !ended: started.remove(id)
                case .ended: started.removeAll(); ended = true
                case .running, .started, .compacting: ended = false
                default: break
                }
                let count = self.session(sessionId)?.activeSubagentCount ?? -1
                try expectEqual(count, started.count, "after \(kind)")
            }
        }
    }

    // CLAUDE-10 (masko-desktop session revival history): an ended session was revived only by SessionStart.
    func testEndedSessionsWakeOnWorkAndOnlyCountLateIdleOrEnd() {
        forAll(generate: { g in g.pick(Self.kinds) }) { kind in
            let id = "revive-\(UUID().uuidString)"
            self.store.recordSessionEvent(AgentSessionEvent(sessionId: id, kind: .running, source: .claudeCode))
            self.store.recordSessionEvent(AgentSessionEvent(sessionId: id, kind: .ended, source: .claudeCode))
            let before = try XCTUnwrap(self.session(id))
            self.store.recordSessionEvent(AgentSessionEvent(sessionId: id, kind: kind, source: .claudeCode))
            let after = try XCTUnwrap(self.session(id))
            try expectEqual(after.eventCount, before.eventCount + 1, "event not counted")
            switch kind {
            case .started, .running, .compacting, .subagentStarted:
                try expectEqual(after.status, .active, "\(kind) did not wake the session")
            default:
                try expectEqual(after.status, .ended, "\(kind) woke the session")
                try expectEqual(after.phase, before.phase, "\(kind) moved the phase")
            }
        }
    }

    // MARK: - CODEX-19 / AGENT-06

    // CODEX-19 (masko-desktop Codex lifecycle history): a late tool result put the session back in running.
    func testLateCodexToolResultsNeverReopenAnEndedTurn() {
        let names = ["UserPromptSubmit", "PreToolUse", "PostToolUse", "PostToolUseFailure", "Stop", "PermissionRequest", "SessionStart"]
        forAll(generate: { g in g.array(1...20) { g in g.pick(names) } }) { sequence in
            let id = "codex-late-\(UUID().uuidString)"
            for name in ["SessionStart"] + sequence {
                let before = self.session(id)?.phase
                let event = AgentEvent(hookEventName: name, sessionId: id, toolName: "Bash", source: "codex-cli")
                if let sessionEvent = AgentEventLifecycleMapper.sessionEvent(from: event, policy: .codex) {
                    self.store.recordSessionEvent(sessionEvent)
                }
                if name.hasPrefix("PostToolUse"), before == .idle {
                    try expectEqual(self.session(id)?.phase, .idle, "\(name) reopened the turn in \(sequence)")
                }
            }
        }
    }

    // AGENT-06 (masko-agent Kimi Code 0.36.1 integration): numeric turn_id failed decoding; Interrupt left the session running.
    func testIdFieldsDecodeAsStringOrIntegerAndInterruptIdles() throws {
        forAll(generate: { g -> (Any, String?) in
            switch g.int(0..<5) {
            case 0: let value = g.int(-5...999_999); return (value, String(value))
            case 1: let value = g.identifier(); return (value, value)
            case 2: return (g.bool(), nil)
            case 3: return (Double(g.int(1...9)) + 0.5, nil)
            default: return (["nested": 1], nil)
            }
        }) { value, expected in
            let payload: [String: Any] = ["hook_event_name": "Interrupt", "session_id": "kimi-1", "turn_id": value, "source": "kimi-code"]
            let data = try JSONSerialization.data(withJSONObject: payload)
            let event = try JSONDecoder().decode(AgentEvent.self, from: data)
            try expectEqual(event.taskId, expected, "turn_id \(value)")
        }
        let id = "kimi-\(UUID().uuidString)"
        for name in ["SessionStart", "UserPromptSubmit", "PreToolUse", "Interrupt"] {
            let event = AgentEvent(hookEventName: name, sessionId: id, source: "kimi-code")
            if let sessionEvent = AgentEventLifecycleMapper.sessionEvent(from: event, policy: .kimiCode) {
                store.recordSessionEvent(sessionEvent)
            }
        }
        XCTAssertEqual(session(id)?.phase, .idle)
        XCTAssertEqual(session(id)?.status, .active)
    }

    // MARK: - CLAUDE-11 / CODEX-20

    // CLAUDE-11 (masko-desktop reconciler history): long tools were ended as stale; a missed Stop stayed running.
    func testReconcilerRespectsTranscriptActivityAndEndsSilentSessionsOnce() async throws {
        await forAllAsync(runs: 40, generate: { g in
            g.array(1...5) { g in
                (silent: Double(g.int(0...7_200)), transcriptAge: g.optional(0.8) { g in Double(g.int(0...7_200)) }, running: g.bool())
            }
        }) { cases in
            let now = Date()
            var dates: [String: Date] = [:]
            let reconciler = AgentSessionReconciler(
                sessionStore: self.store,
                processStatusProvider: { _, _ in true },
                modificationDateProvider: { dates[$0] },
                dateProvider: { now }
            )
            var ids: [String] = []
            for item in cases {
                let id = "recon-\(UUID().uuidString)"
                ids.append(id)
                let path = "/tmp/\(id).jsonl"
                if let age = item.transcriptAge { dates[path] = now.addingTimeInterval(-age) }
                self.store.recordSessionEvent(AgentSessionEvent(
                    sessionId: id, kind: item.running ? .running : .started, source: .claudeCode,
                    transcriptPath: path, occurredAt: now.addingTimeInterval(-item.silent)
                ))
            }
            for pass in 0..<2 {
                reconciler.reconcileIfNeeded()
                try await Task.sleep(nanoseconds: 60_000_000)
                for (id, item) in zip(ids, cases) {
                    let session = try XCTUnwrap(self.session(id))
                    let recent = item.transcriptAge.map { $0 < 300 } ?? false
                    if recent {
                        try expectEqual(session.status, .active, "ended while its transcript changed \(item)")
                        try expectEqual(session.phase, item.running ? .running : .idle, "idled while its transcript changed \(item)")
                        continue
                    }
                    let ends = item.silent > 3_600
                    try expectEqual(session.status, ends ? .ended : .active, "pass \(pass) status for \(item)")
                    let idles = item.running && item.silent > 120 && (item.transcriptAge ?? 0) > 600
                    try expectEqual(session.phase, item.running && !ends && !idles ? .running : .idle, "pass \(pass) phase for \(item)")
                }
            }
        }
    }

    // CODEX-20 (masko-desktop process reconciliation history): process name variants were not recognized.
    nonisolated func testProcessMatchersKnowEveryVariantAndNoUnrelatedProcess() {
        let variants: [AgentSource: [(String, String)]] = [
            .claudeCode: [("claude", "claude"), ("node", "node /opt/homebrew/bin/claude --resume"),
                          ("node", "node /usr/local/lib/node_modules/@anthropic-ai/claude-code/cli.js"),
                          ("Claude", "/Applications/Claude.app/Contents/MacOS/Claude")],
            .codex: [("codex", "codex"), ("Codex", "Codex"), ("node", "/opt/codex/codex_cli_rs exec"),
                     ("Codex", "/Applications/Codex.app/Contents/MacOS/Codex"), ("helper", "/Applications/Codex Desktop/helper")],
            .kimiCode: [("kimi", "kimi"), ("python3", "python3 /Users/me/.local/share/kimi-code/main.py"), ("node", "/usr/local/bin/kimi")],
            .grokBuild: [("grok", "grok"), ("grok-x", "/Users/me/.grok/bin/grok"), ("node", "node grok agent --stdio")],
            .openCode: [("opencode", "opencode"), ("node", "/usr/local/bin/opencode"), ("OpenCode", "/Applications/OpenCode.app")],
            .cursor: [("Cursor", "Cursor"), ("Cursor Helper", "/Applications/Cursor.app/Contents/MacOS/Cursor")],
            .hermes: [("hermes", "hermes"), ("python", "python -m hermes-agent"), ("Hermes", "/Applications/Hermes.app/Contents/MacOS/Hermes")],
        ]
        let agentWords = ["claude", "codex", "kimi", "grok", "opencode", "cursor", "hermes"]
        let policies = AgentSessionReconciliationPolicy.defaults
        forAll(runs: 300, generate: { g -> (AgentSource?, String, String) in
            if g.bool(0.6) {
                let source = g.pick(Array(variants.keys))
                let (name, line) = g.pick(variants[source]!)
                return (source, name, line)
            }
            let name = g.pick(["zsh", "node", "python3", "Finder", "Safari", "launchd", g.identifier()])
            return (nil, name, "\(name) \(g.identifier()) --\(g.identifier())")
        }) { source, name, line in
            let entry = RunningProcesses.Entry(pid: 1, startTime: timeval(), name: name, commandLine: line)
            let processes = RunningProcesses(entries: [entry])
            for policy in policies {
                let matched = policy.processMatchers.contains { processes.firstMatch($0) != nil }
                if policy.source == source {
                    try expect(matched, "\(policy.source) does not know \(name) / \(line)")
                } else if source == nil, !agentWords.contains(where: line.lowercased().contains) {
                    try expect(!matched, "\(policy.source) matched unrelated \(name) / \(line)")
                }
            }
        }
    }
}

@MainActor
private final class ActivityFeed {
    var current: [AgentSessionActivity] = []
    var observer: (([AgentSessionActivity]) -> Void)?
}
