import Foundation
import XCTest
@testable import masko

/// Invariants I28, I33 to I37: the card registry against its rows, one toast
/// per turn, token counting, stored JSON, the active mascot, and multi-select
/// answers. Real stores on temporary storage.
@MainActor
final class StoreInvariantTests: PropertySuite {
    private var sandbox: TestSandbox!

    override func setUp() async throws {
        sandbox = TestSandbox()
    }

    override func tearDown() async throws {
        sandbox.cleanup()
    }

    // MARK: - I28: rows, registry and runtime state agree

    private enum CardOp: CaseIterable {
        case add, resolve, silentRemove, dismiss, collapse, expand, readState, cleanup, rebind
    }

    /// HELD on 300 random runs of up to 8 operations on cards picked among
    /// all added ones (live or gone): after every step the pending rows are
    /// exactly the registry's entries, and interaction states, released
    /// previews and collapsed ids belong to live entries only. Was: reading a
    /// gone card's state (a re-render during its exit) or collapsing it kept
    /// state for an id that no longer exists until shutdown.
    func testI28_RowsAndRegistryAgree_randomUpTo8() {
        let store = NotificationStore(storageDirectory: sandbox.directory, livenessInterval: 3600)
        defer { store.stopTimers() }
        forAll(runs: 300, generate: { g in
            g.array(1...8) { g in (op: g.pick(CardOp.allCases), pick: g.int(0...7)) }
        }) { steps in
            store.rebind(database: AppDatabase(directory: self.sandbox.directory))
            var ids: [UUID] = []
            for step in steps {
                let id = ids.isEmpty ? UUID() : ids[step.pick % ids.count]
                let resolver = store.controlResponseResolver
                switch step.op {
                case .add:
                    let transport = MockResponseTransport()
                    let request = InteractionRequest(agentEvent: EventFactory.makePermission(sessionId: "s-\(UUID().uuidString.prefix(6))"))
                    if let added = store.controlInteractionChannel.add(
                        request: request, transport: transport,
                        responseHandler: TransportInteractionResponseHandler(transport: transport)
                    ) {
                        ids.append(added)
                    }
                case .resolve: resolver.resolve(id: id, kind: .decision(.allow, isExpired: false))
                case .silentRemove: resolver.silentRemove(id: id)
                case .dismiss: resolver.dismissFromOverlay(id: id)
                case .collapse: resolver.collapse(id: id)
                case .expand: resolver.expand(id: id)
                case .readState: _ = store.interactionState(for: id)
                case .cleanup: store.cleanupStaleInteractions()
                case .rebind: store.rebind(database: AppDatabase(directory: self.sandbox.directory))
                }
                let live = store.activeInteractionIDsForTesting
                try expectEqual(Set(store.pending.map(\.id)), live, "rows vs entries after \(steps)")
                try expect(store.activeInteractionRuntimeStateIDsForTesting.isSubset(of: live), "state for a gone id: \(steps)")
                try expect(store.collapsed.isSubset(of: live), "collapsed gone id: \(steps)")
            }
        }
    }

    // MARK: - I33: one toast and one celebration per turn

    private enum TurnInput: CaseIterable { case prompt1, prompt2, done1, done2 }

    /// PROVED up to length 5 over {prompt, turn end} for 2 sessions with
    /// every gap in {0.5 s, 10 s, 20 s} (90,484 runs): a turn's first end
    /// always counts, and every report of it within the 15 s window after
    /// that is a repeat. Was: two short turns (end, "ok", end 9 s later) gave
    /// one toast. A repeat more than 15 s after the first, with no prompt in
    /// between, counts again (the window is the only guard for agents whose
    /// prompt is never reported).
    func testI33_OneToastPerTurn_exhaustiveUpTo5() throws {
        // Length 4 by default; SLOW_PROPERTIES runs length 5.
        let inputs = Self.sequences(of: TurnInput.allCases, upTo: PropertySeeds.bound(fast: 4, full: 5))
        for sequence in inputs where !sequence.isEmpty {
            for gaps in Self.sequences(of: [0.5, 10, 20] as [TimeInterval], upTo: sequence.count - 1)
            where gaps.count == sequence.count - 1 {
                let filter = AppRuntimeAgentControl.CompletedTurnFilter()
                var clock = Date(timeIntervalSince1970: 0)
                var turn = ["s1": 0, "s2": 0]
                var accepted: [String: Int] = [:]
                var reports: [String: [Date]] = [:]
                for (index, input) in sequence.enumerated() {
                    if index > 0 { clock = clock.addingTimeInterval(gaps[index - 1]) }
                    let session = input == .prompt1 || input == .done1 ? "s1" : "s2"
                    let isPrompt = input == .prompt1 || input == .prompt2
                    if isPrompt { turn[session]! += 1 }
                    let kind: AgentLifecycleInput.Kind = isPrompt ? .started : .completed
                    let repeatReport = filter.isRepeat(AgentLifecycleInput(kind: kind, sessionId: session, source: "claude-code"), now: clock)
                    guard !isPrompt else { continue }
                    let key = "\(session)#\(turn[session]!)"
                    reports[key, default: []].append(clock)
                    if !repeatReport { accepted[key, default: 0] += 1 }
                }
                for (key, dates) in reports {
                    let label = "\(sequence) \(gaps) \(key)"
                    try expect(accepted[key, default: 0] >= 1, "a turn without a toast: \(label)")
                    if let first = dates.first, dates.allSatisfy({ $0.timeIntervalSince(first) < 15 }) {
                        try expectEqual(accepted[key, default: 0], 1, "two toasts: \(label)")
                    }
                }
            }
        }
    }

    /// PROVED: the resolver over every kind x open permission card.
    func testI33_ResolverTable() {
        let kinds: [AgentLifecycleInput.Kind] = [.started, .completed, .interrupted, .failed, .other]
        for kind in kinds {
            for active in [false, true] {
                let decision = AgentLifecycleResolver.resolve(
                    AgentLifecycleInput(kind: kind, sessionId: "s", source: "claude-code", hasActivePermissionRequest: active)
                )
                XCTAssertEqual(decision.notificationToast != nil, kind == .completed && !active, "\(kind) \(active)")
                let families = decision.mascotRequestedInputs.map { "\($0.target)" }
                switch (kind, active) {
                case (.completed, false): XCTAssertEqual(families.count, 1); XCTAssertTrue(families[0].contains("celebrate"))
                case (.failed, false): XCTAssertEqual(families.count, 1); XCTAssertTrue(families[0].contains("error"))
                default: XCTAssertTrue(families.isEmpty, "\(kind) \(active)")
                }
            }
        }
    }

    private static func sequences<T>(of alphabet: [T], upTo length: Int) -> [[T]] {
        var all: [[T]] = [[]]
        var layer: [[T]] = [[]]
        for _ in 0..<max(0, length) {
            layer = layer.flatMap { prefix in alphabet.map { prefix + [$0] } }
            all += layer
        }
        return all
    }

    // MARK: - I34: every token counted once

    private func appendBytes(_ bytes: ArraySlice<UInt8>, to url: URL) throws {
        let handle = try FileHandle(forWritingTo: url)
        handle.seekToEndOfFile()
        handle.write(Data(bytes))
        handle.closeFile()
    }

    /// HELD on 120 random transcripts: responses of 1 to 3 lines that share a
    /// `message.id` and usage, user lines with non-ASCII text, appended in
    /// chunks cut at any byte (inside a character too), read after every
    /// chunk: the total is the sum over distinct responses. Was: Claude Code's
    /// one line per content block counted a response up to three times.
    func testI34_ClaudeResponsesCountOnce() throws {
        forAll(runs: 120, generate: { g -> (lines: [String], expected: Int, cuts: [Int]) in
            var lines: [String] = []
            var expected = 0
            for response in 0..<g.int(1...6) {
                let input = g.int(1...500), output = g.int(0...300)
                expected += input + output
                for block in 0..<g.int(1...3) {
                    lines.append(#"{"type":"assistant","sessionId":"s1","message":{"id":"msg_\#(response)","role":"assistant","model":"m","content":[{"type":"text","text":"é中 \#(block)"}],"usage":{"input_tokens":\#(input),"output_tokens":\#(output)}}}"#)
                }
                if g.bool() { lines.append(#"{"type":"user","sessionId":"s1","message":{"role":"user","content":"ça va 😀"}}"#) }
            }
            let total = lines.map { $0.utf8.count + 1 }.reduce(0, +)
            return (lines, expected, g.cuts(of: total, maxPieces: 12))
        }) { input in
            let directory = self.sandbox.directory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let transcript = directory.appendingPathComponent("s1.jsonl")
            FileManager.default.createFile(atPath: transcript.path, contents: Data())
            let ledger = TokenLedger(database: AppDatabase(directory: directory))
            let bytes = Array(input.lines.map { $0 + "\n" }.joined().utf8)
            var offset = 0
            for cut in input.cuts {
                try self.appendBytes(bytes[offset..<(offset + cut)], to: transcript)
                offset += cut
                ledger.recordTranscript(path: transcript.path, sessionId: "s1", cwd: "/p", fallbackModel: nil, allowedRoots: [directory.path])
            }
            try expectEqual(ledger.tokensForSession("s1"), input.expected, "cuts \(input.cuts)")
        }
    }

    /// HELD on 150 random non-decreasing Codex series, with the app
    /// restarted (a new ledger on the same database) at a random point: the
    /// rows add up to the last running total. Was: the first total after a
    /// restart was counted again in full. Was also: a row written while the
    /// old ledger's totals backfill held the write lock failed at once with
    /// "database is locked" and was dropped (AppDatabase now waits).
    func testI34_CodexDeltasAddUpAcrossARestart() throws {
        forAll(runs: 150, generate: { g -> (series: [(Int, Int)], restartAt: Int) in
            var input = 0, output = 0
            let series = g.array(1...10) { g -> (Int, Int) in
                input += g.int(0...5_000)
                output += g.int(0...800)
                return (input, output)
            }
            return (series, g.int(0...series.count))
        }) { input in
            let directory = self.sandbox.directory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var ledger = TokenLedger(database: AppDatabase(directory: directory))
            for (index, totals) in input.series.enumerated() {
                if index == input.restartAt { ledger = TokenLedger(database: AppDatabase(directory: directory)) }
                ledger.record(event: AgentEvent(
                    hookEventName: HookEventType.notification.rawValue, sessionId: "codex-1",
                    notificationType: "codex_token_count", source: "codex",
                    inputTokens: totals.0, outputTokens: totals.1
                ))
            }
            let last = input.series.last!
            try expectEqual(ledger.tokensForSession("codex-1"), last.0 + last.1, "restart at \(input.restartAt)")
        }
    }

    // MARK: - I35: an unreadable store file is never lost

    private func storageFiles(_ name: String) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: LocalStorage.appSupportDir, includingPropertiesForKeys: nil))?
            .filter { $0.lastPathComponent == name || $0.lastPathComponent.hasPrefix(name + ".unreadable-") } ?? []
    }

    private func clearStorage(_ name: String) {
        storageFiles(name).forEach { try? FileManager.default.removeItem(at: $0) }
    }

    /// PROVED for the cases: a truncated file, a file of the wrong shape, and
    /// two good mascots beside one a newer build wrote. After the store loads
    /// it as empty and saves over it, the original bytes are still on disk.
    /// Was: the save replaced the whole library with no copy.
    func testI35_UnreadableStoreFilesSurviveTheNextSave() throws {
        UserDefaults.app.removeObject(forKey: "auth_user_id")
        defer {
            clearStorage("mascots.json")
            clearStorage("sessions.json")
        }
        let good = try JSONEncoder().encode([
            MascotFixtures.savedMascot(name: "One", slug: "one"),
            MascotFixtures.savedMascot(name: "Two", slug: "two"),
        ])
        var elements = try XCTUnwrap(JSONSerialization.jsonObject(with: good) as? [Any])
        elements.append(["id": UUID().uuidString, "kind": "a-kind-from-the-future"])
        let newerBuild = try JSONSerialization.data(withJSONObject: elements)
        let cases = [Data(good.prefix(good.count / 2)), Data(#"{"mascots": 3}"#.utf8), newerBuild]

        for original in cases {
            clearStorage("mascots.json")
            let file = LocalStorage.appSupportDir.appendingPathComponent("mascots.json")
            try original.write(to: file)
            let store = MascotStore()
            XCTAssertTrue(store.mascots.isEmpty)
            _ = store.addOrUpdateFromDev(config: MascotFixtures.idleOnly(name: "Dev"), slug: "dev")
            XCTAssertNotEqual(try Data(contentsOf: file), original, "the save did not happen")
            let kept = storageFiles("mascots.json").filter { $0 != file }.compactMap { try? Data(contentsOf: $0) }
            XCTAssertTrue(kept.contains(original), "the original bytes are gone")
        }

        clearStorage("sessions.json")
        let sessions = LocalStorage.appSupportDir.appendingPathComponent("sessions.json")
        let original = Data(#"[{"id": 1}]"#.utf8)
        try original.write(to: sessions)
        _ = SessionStore()
        LocalStorage.save([AgentSession](), to: "sessions.json")
        let kept = storageFiles("sessions.json").filter { $0 != sessions }.compactMap { try? Data(contentsOf: $0) }
        XCTAssertTrue(kept.contains(original))
    }

    // MARK: - I36: the active mascot is in the library

    private enum LibraryOp: CaseIterable { case install, removeOne, removeDev, setActive, setUnknown, reconcile }

    /// HELD on 60 random runs of up to 8 library changes (signed out): after
    /// every step that ends with the app's reconcile, the active id is nil or
    /// an allowed library mascot, and the saved key holds that id. Account
    /// switches are not driven here.
    func testI36_ActiveMascotIsInTheLibrary_random() {
        UserDefaults.app.removeObject(forKey: "auth_user_id")
        defer {
            UserDefaults.app.removeObject(forKey: "activeMascotId")
            clearStorage("mascots.json")
        }
        forAll(runs: 60, generate: { g in g.array(1...8) { g in (op: g.pick(LibraryOp.allCases), pick: g.int(0...5)) } }) { steps in
            self.clearStorage("mascots.json")
            UserDefaults.app.removeObject(forKey: "activeMascotId")
            let app = AppStore()
            let overlay = OverlayManager()
            var installed = 0
            for step in steps {
                let library = app.mascotStore.mascots
                switch step.op {
                case .install:
                    installed += 1
                    _ = app.mascotStore.addOrUpdateFromDev(config: MascotFixtures.idleOnly(name: "Dev \(installed)"), slug: "dev-\(installed)")
                case .removeOne:
                    guard !library.isEmpty else { continue }
                    app.mascotStore.remove(id: library[step.pick % library.count].id)
                    app.reconcileActiveMascotIfRemoved()
                case .removeDev:
                    guard !library.isEmpty else { continue }
                    _ = app.mascotStore.removeDevMascots(slug: nil, name: library[step.pick % library.count].name)
                    app.reconcileActiveMascotIfRemoved()
                case .setActive:
                    guard !library.isEmpty else { continue }
                    app.setActiveMascotId(library[step.pick % library.count].id)
                case .setUnknown:
                    app.setActiveMascotId(UUID())
                    app.reconcileActiveMascotAfterLibrarySync(overlayManager: overlay, activateIfNeeded: false)
                case .reconcile:
                    app.reconcileActiveMascotAfterLibrarySync(overlayManager: overlay, activateIfNeeded: false)
                }
                if let id = app.activeMascotId {
                    try expect(
                        app.mascotStore.mascots.contains { $0.id == id && $0.isAllowedLibraryMascot },
                        "dangling active id after \(steps)"
                    )
                }
                try expectEqual(UserDefaults.app.string(forKey: "activeMascotId"), app.activeMascotId?.uuidString, "saved key")
            }
        }
    }

    // MARK: - I37: multi-select answers round-trip

    private static func labels(_ g: inout Gen) -> [String] {
        var labels: [String] = []
        for _ in 0..<g.int(1...4) {
            let label = g.string(1...4, from: ["a", "b", " ", ","])
            if !labels.contains(label) { labels.append(label) }
        }
        return labels
    }

    private static func subsets(_ values: [String]) -> [[String]] {
        (1..<(1 << values.count)).map { mask in values.indices.filter { mask & (1 << $0) != 0 }.map { values[$0] } }
    }

    private static func roundTrip(_ labels: [String], picked: [String]) -> [String] {
        let question = ParsedQuestion(question: "Q?", header: nil, options: labels.map { ParsedOption(label: $0, description: nil) }, multiSelect: true)
        let state = RequestInteractionState()
        state.multiSelections["Q?"] = Set(picked)
        let answers = state.buildAnswers(for: [question])
        let openCode = OpenCodeQuestion(
            question: "Q?", header: nil,
            options: labels.map { OpenCodeQuestionOption(label: $0, description: nil) },
            multiple: true, custom: nil
        )
        return OpenCodeQuestionTransport.answers(questions: [openCode], rawAnswers: answers).first ?? []
    }

    /// The picked sets that send the same text as another picked set: no
    /// reading can tell them apart.
    private static func ambiguous(_ labels: [String], picked: [String]) -> Bool {
        let text = picked.sorted().joined(separator: ", ")
        return subsets(labels).contains { $0 != picked && $0.sorted().joined(separator: ", ") == text }
    }

    /// HELD on 400 random label sets over {a, b, space, comma}, each with
    /// every non-empty picked subset: the agent receives exactly the picked
    /// labels, unless another picked set sends the same text (below). Was:
    /// "Yes, proceed" arrived as "Yes" and "proceed".
    func testI37_MultiSelectAnswersRoundTrip() {
        forAll(runs: 400, generate: Self.labels) { labels in
            for picked in Self.subsets(labels) where !Self.ambiguous(labels, picked: picked) {
                try expectEqual(Set(Self.roundTrip(labels, picked: picked)), Set(picked), "labels \(labels)")
            }
        }
        XCTAssertEqual(Self.roundTrip(["Yes, proceed", "No"], picked: ["Yes, proceed"]), ["Yes, proceed"])
    }

    /// COUNTEREXAMPLE (by design): the card sends a multi-select answer as one
    /// ", "-joined text, so labels that are joins of other labels cannot be
    /// told apart. Minimal case: options "a", "b" and "a, b", with "a" and
    /// "b" picked, arrive as the single label "a, b".
    func testI37_LabelsThatAreJoinsOfOtherLabelsAreAmbiguous() {
        // By design: ", "-joined text is Claude Code's AskUserQuestion answer format, which the card and every transport share.
        XCTExpectFailure("the answer text is the same for both picks")
        XCTAssertEqual(Set(Self.roundTrip(["a", "b", "a, b"], picked: ["a", "b"])), ["a", "b"])
    }
}
