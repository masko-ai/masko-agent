import Foundation
import XCTest
@testable import masko

/// Rules of what leaves the Mac in analytics and debug reports, and of the
/// diagnostics that help support: names, paths, hooks, probes and files.
@MainActor
final class DiagnosticsPropertyTests: PropertySuite {
    private static func identity(_ g: inout Gen, prefix: String) -> MascotAnalyticsIdentity {
        MascotAnalyticsIdentity(name: "\(prefix)-\(g.identifier())", id: g.optional(0.7) { _ in UUID() }, listingId: g.optional(0.6) { g in "\(prefix)-l-\(g.identifier())" })
    }

    // DIAG-01 (masko-desktop analytics identity history): events named the selected mascot instead of the one on screen.
    func testAnEventsOwnMascotWinsOverTheVisibleOneWhichWinsOverTheSelectedOne() {
        forAll(runs: 400, generate: { g in
            (selected: g.optional(0.7) { Self.identity(&$0, prefix: "sel") },
             visible: g.optional(0.7) { Self.identity(&$0, prefix: "vis") },
             own: g.optional(0.4) { "own-\($0.identifier())" })
        }) { input in
            let identity = AnalyticsService.mascotIdentityEventProperties(selected: input.selected, visible: input.visible)
            var event: [String: Any] = ["k": "v"]
            if let own = input.own { event["mascot_name"] = own }
            let merged = AnalyticsService.mergeEventProperties(identity: identity, event: event)
            let expected = input.own ?? input.visible?.name
            try expectEqual(merged["mascot_name"] as? String, expected, "mascot_name")
            try expectEqual(merged["selected_mascot_name"] as? String, input.selected?.name, "selected name")
            try expectEqual(merged["selected_mascot_id"] as? String, input.selected?.id?.uuidString, "selected id")
            try expectEqual(merged["visible_mascot_id"] as? String, input.visible?.id?.uuidString, "visible id")
            try expectEqual(merged["active_mascot_listing_id"] as? String, input.visible?.listingId, "visible listing")
            try expectEqual(merged["selected_mascot_listing_id"] as? String, input.selected?.listingId, "selected listing")
        }
    }

    // DIAG-02 (masko-desktop usage time history): locked, asleep or delayed intervals counted as use.
    func testActiveTimeCountsOnlyCappedIntervalsAndOnlyHumanActions() {
        forAll(runs: 500, generate: { g in
            (elapsed: Double(g.int(-1_000...100_000)) / 4, maximum: Double(g.pick([0, 60, 120, 600, g.int(0...5_000)])),
             source: g.pick(["debug_api", "radial_menu", "menu_bar", "mcp"]))
        }) { input in
            let interval = AnalyticsService.boundedAnalyticsInterval(elapsed: input.elapsed, maximum: input.maximum)
            try expect(interval.counted >= 0 && interval.counted <= max(0, input.maximum), "counted \(interval.counted) over the cap \(input.maximum)")
            try expect(interval.discarded >= 0, "negative discarded time")
            try expectEqual(interval.counted + interval.discarded, max(0, input.elapsed), "time lost or invented")
            let lifecycle = AnalyticsService.isHumanActivityEvent(.appLifecycleChanged, properties: ["source": input.source])
            try expectEqual(lifecycle, input.source != "debug_api", "a lifecycle change from \(input.source)")
            try expect(AnalyticsService.isHumanActivityEvent(.jumpedToAgent, properties: [:]), "a jump is a person")
            try expect(!AnalyticsService.isHumanActivityEvent(.usageHeartbeat, properties: [:]), "a heartbeat is not a person")
        }
    }

    // DIAG-03 (masko-desktop analytics privacy history): usage data carried the text of a Grok Build request.
    func testAnalyticsCarryOnlyTheToolsKindNeverItsInputOrPrompt() {
        let closed: Set<String> = ["read", "edit", "delete", "move", "search", "execute", "think", "fetch", "switch_mode", "other", "AskUserQuestion", "ExitPlanMode"]
        forAll(runs: 500, generate: { g in
            (tool: g.pick(["Bash", "mcp__server__do", "read", "Run `rm -rf ~/x`", "Edit /Users/bob/secret.txt", g.nastyString(1...20), "AskUserQuestion"]),
             source: g.pick(["grok-build", "claude-code", "codex-cli", nil] as [String?]),
             secret: "secret-\(g.identifier(6...10))")
        }) { input in
            let name = AppStoreInteractionAnalyticsCoordinator.analyticsToolName(input.tool, source: input.source)
            if input.tool.lowercased().hasPrefix("mcp__") { try expectEqual(name, "mcp", "an MCP tool name was sent") }
            if AgentSource(rawSource: input.source) == .grokBuild, !input.tool.lowercased().hasPrefix("mcp__") {
                try expect(closed.contains(name) || name == "tool" || name == "unknown", "Grok Build sent \(name)")
            }
            let request = InteractionRequest(
                id: UUID(), toolName: input.tool,
                toolInput: ["command": AnyCodable(input.secret), "prompt": AnyCodable(input.secret), "content": AnyCodable(input.secret)],
                assistantDisplayName: "Agent"
            )
            for kind in [InteractionResolutionKind.decision(.allow, isExpired: false), .feedback(input.secret), .answers(["q": input.secret])] {
                let properties = AppStoreInteractionAnalyticsCoordinator.responseProperties(kind: kind, request: request)
                try expect(!"\(properties)".contains(input.secret), "the request text reached analytics: \(properties)")
            }
        }
    }

    private static func pathyString(_ g: inout Gen, home: String) -> String {
        g.array(1...6) { g -> String in
            switch g.int(0..<5) {
            case 0: return home + "/" + g.identifier()
            case 1: return "/Users/" + g.string(1...8, from: Gen.alphanumeric + [".", "-", "_"]) + g.pick(["/x", " ", "\"", "'", ""])
            case 2: return g.nastyString(0...8)
            default: return g.identifier()
            }
        }.joined(separator: g.pick([" ", "", "/", ":"]))
    }

    private static func tree(_ g: inout Gen, home: String, depth: Int = 3) -> Any {
        switch g.int(0..<(depth <= 0 ? 3 : 5)) {
        case 0: return Self.pathyString(&g, home: home)
        case 1: return g.int(-9...9)
        case 2: return g.bool()
        case 3: return (0..<g.int(0...3)).map { _ in Self.tree(&g, home: home, depth: depth - 1) }
        default:
            var object: [String: Any] = [:]
            for _ in 0..<g.int(0...3) { object[g.identifier()] = Self.tree(&g, home: home, depth: depth - 1) }
            return object
        }
    }

    private static func strings(in value: Any) -> [String] {
        switch value {
        case let text as String: return [text]
        case let array as [Any]: return array.flatMap(strings)
        case let object as [String: Any]: return object.values.flatMap(strings)
        default: return []
        }
    }

    private static func sameShape(_ lhs: Any, _ rhs: Any) -> Bool {
        switch (lhs, rhs) {
        case (is String, is String): return true
        case let (l as [Any], r as [Any]): return l.count == r.count && zip(l, r).allSatisfy(sameShape)
        case let (l as [String: Any], r as [String: Any]):
            return Set(l.keys) == Set(r.keys) && l.keys.allSatisfy { sameShape(l[$0]!, r[$0]!) }
        default: return "\(lhs)" == "\(rhs)"
        }
    }

    private static let namedUserPath = try! NSRegularExpression(pattern: "/Users/[^~/\\s\"']")

    // DIAG-04 (masko-desktop analytics path history): events and errors carried the home folder and so the user name.
    func testScrubbedPropertiesHoldNoHomeOrUserNameAndKeepTheirShape() {
        let home = NSHomeDirectory()
        forAll(runs: 300, generate: { g in Self.tree(&g, home: home) }) { tree in
            let scrubbed = AnalyticsService.scrubbedPaths(tree)
            try expect(Self.sameShape(tree, scrubbed), "the structure changed")
            for text in Self.strings(in: scrubbed) {
                try expect(!text.contains(home), "home folder left in \(text)")
                let range = NSRange(text.startIndex..., in: text)
                try expect(Self.namedUserPath.firstMatch(in: text, range: range) == nil, "a user name left in \(text)")
            }
            let twice = AnalyticsService.scrubbedPaths(scrubbed)
            try expectEqual(Self.strings(in: twice).sorted(), Self.strings(in: scrubbed).sorted(), "scrubbing twice differs")
        }
    }

    // DIAG-05 (masko-desktop debug report history): a report sent to Masko held home folder paths, other users' too.
    func testReportsHoldNoHomePathAndUserNamesEndAtASlashSpaceOrQuote() {
        forAll(runs: 400, generate: { g -> (home: String, pieces: [(user: String?, text: String, end: String)]) in
            let home = g.pick(["/Users/" + g.identifier(), "/Volumes/Home/" + g.identifier(), "/home/" + g.identifier()])
            let pieces = g.array(1...6) { g -> (user: String?, text: String, end: String) in
                g.bool() ? (g.identifier(), "", g.pick(["/", " ", "\"", "'"])) : (nil, g.string(0...8, from: Gen.alphanumeric + [" ", ":", "-"]), "")
            }
            return (home, pieces)
        }) { input in
            var text = ""
            var expected = ""
            for piece in input.pieces {
                if let user = piece.user {
                    text += "/Users/\(user)\(piece.end)tail"
                    expected += "/Users/~\(piece.end)tail"
                } else {
                    text += piece.text
                    expected += piece.text
                }
                text += " " + input.home + "/f"
                expected += " ~/f"
            }
            try expectEqual(ConnectionDoctor.redactPaths(text, home: input.home), expected, "redaction of \(text)")
            try expectEqual(ConnectionDoctor.redactPaths(expected, home: input.home), expected, "redacting twice differs")
        }
        let home = NSHomeDirectory()
        forAll(runs: 200, generate: { g in Self.tree(&g, home: home) }) { tree in
            let redacted = ConnectionDoctor.redactedForReport(tree)
            try expect(Self.sameShape(tree, redacted), "the report changed shape")
            for text in Self.strings(in: redacted) { try expect(!text.contains(home), "home folder left in \(text)") }
        }
    }

    // DIAG-06 (masko-desktop doctor report history): other tools' full hook commands, with URLs and keys, went in the report.
    func testAHookProgramNameIsAShortPlainFileNameOrOther() {
        forAll(runs: 500, generate: { g in
            g.pick([
                g.path() + " --token=" + g.identifier(), "node " + g.path(), g.nastyString(0...30),
                "/usr/local/bin/" + g.string(1...60, from: Gen.alphanumeric + ["-", "_", "."]) + " https://x.y/?key=" + g.identifier(),
                "  " + g.identifier() + "\t--flag",
            ])
        }) { command in
            let name = ConnectionDoctor.hookProgramName(command)
            guard name != "other" else { return }
            try expect(name.count <= 40, "\(name) is too long")
            try expect(name.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_.")).contains($0) }, "\(name) has odd characters")
            let first = command.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
            try expectEqual(name, (first as NSString).lastPathComponent, "not the program of \(command)")
            try expect(!name.contains("/") && !name.contains(" "), "a path or an argument in \(name)")
        }
    }

    // DIAG-07 (masko-desktop doctor report history): the report included the whole hooks section of the user's settings.
    func testTheReportKeepsOnlyMaskoHooksAndNoOtherCommand() {
        forAll(runs: 300, generate: { g -> [String: Any] in
            var hooks: [String: Any] = [:]
            for event in g.subset(["PreToolUse", "PostToolUse", "Stop", "Notification"]) {
                hooks[event] = g.array(0...3) { g -> [String: Any] in
                    ["matcher": g.identifier(), "hooks": g.array(0...3) { g -> [String: Any] in
                        let masko = g.bool(0.4)
                        let command = masko ? "~/.masko-agent/bin/hook-sender --event \(g.identifier())" : "other-\(g.identifier(6...10)) --key=\(g.identifier(6...10))"
                        return ["type": "command", "command": command]
                    }]
                }
            }
            return hooks
        }) { hooks in
            let kept = ConnectionDoctor.maskoHooksOnly(hooks)
            let text = String(data: try JSONSerialization.data(withJSONObject: kept), encoding: .utf8) ?? ""
            let all = Self.strings(in: hooks).filter { $0.hasPrefix("other-") || $0.contains("masko") }
            for command in all {
                if command.localizedCaseInsensitiveContains("masko") {
                    try expect(text.contains(command.replacingOccurrences(of: "/", with: "\\/")) || text.contains(command), "a Masko hook was dropped: \(command)")
                } else {
                    try expect(!text.contains(command), "another tool's command reached the report: \(command)")
                }
            }
        }
    }

    // DIAG-08 (masko-desktop health probe history): a hung probe left its app on checking forever, or an old result replaced a new one.
    // The probe timeout is fired on cue by the test, not by the clock: a
    // probe that answers (0 or 20 ms) always beats it, and a hung probe
    // (`hang`) always loses, whatever the machine's load.
    func testRefreshAnswersAtOnceAndEveryProbeEndsWithinTheTimeoutWithTheNewestResult() async {
        let hang = Double.infinity
        await forAllAsync(runs: 16, generate: { g in
            g.array(1...3) { g in (first: g.pick([0.0, 0.02, hang]), second: g.pick([0.0, 0.02, hang]), refreshes: g.int(1...2)) }
        }) { apps in
            let probes = apps.enumerated().map { index, app in
                SequencedProbe(appId: "app-\(index)", delays: [app.first, app.second])
            }
            let timeouts = TimeoutGate()
            let store = AppHealthSnapshotStore(probes: probes, probeTimeout: 0.2, waitForTimeout: { _ in
                await timeouts.waitUntilFired()
            })
            for round in 0..<2 {
                let refreshed = apps.indices.filter { round < apps[$0].refreshes }
                let started = Date()
                store.refresh(appIds: refreshed.map { "app-\($0)" } + ["no-probe"], reason: .installActionCompleted)
                try expect(Date().timeIntervalSince(started) < 0.5, "refresh waited for a probe")
                for index in refreshed {
                    try expectEqual(store.snapshotsById["app-\(index)"]?.phase, .checking, "app-\(index) is not checking at once")
                }
                // Each refreshed probe has started, so calls keep refresh order.
                try await Self.waitUntil("probes of round \(round) started") {
                    refreshed.allSatisfy { probes[$0].callCount == round + 1 }
                }
            }
            func lastDelay(_ index: Int) -> Double { apps[index].refreshes == 2 ? apps[index].second : apps[index].first }
            // Answering probes end before any timeout fires.
            try await Self.waitUntil("answering probes ended") {
                apps.indices.allSatisfy { lastDelay($0) == hang || store.snapshotsById["app-\($0)"]?.phase != .checking }
            }
            timeouts.fire()
            try await Self.waitUntil("every probe ended") {
                apps.indices.allSatisfy { store.snapshotsById["app-\($0)"]?.phase != .checking }
            }
            for index in apps.indices {
                let snapshot = try XCTUnwrap(store.snapshotsById["app-\(index)"])
                let last = lastDelay(index)
                try expectEqual(snapshot.phase, last == hang ? .timedOut : .succeeded, "app-\(index) final phase")
                if last != hang {
                    try expectEqual(snapshot.diagnostics["call"], "\(apps[index].refreshes)", "app-\(index) shows an older probe's result")
                }
            }
            try expectEqual(store.snapshotsById["no-probe"]?.status, .connected, "an app without a probe")
        }
    }

    /// Polls `condition` every 2 ms for up to 10 s (a bound for a loaded Mac,
    /// not a timing the rule depends on).
    private static func waitUntil(_ what: String, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(10)
        while !condition() {
            guard Date() < deadline else { throw PropertyFailure(message: "timed out waiting: \(what)") }
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
    }

    // DIAG-09 (masko-desktop launch install history): a hook install error at launch was swallowed and missing from reports.
    func testALaunchInstallErrorAlwaysReachesTheReport() {
        let doctor = ConnectionDoctor(
            localServer: LocalServer(), notifications: EmptyDoctorNotifications(),
            sessions: EmptyDoctorSessions(), mascotStore: EmptyDoctorMascots()
        )
        forAll(runs: 40, generate: { g in g.optional(0.8) { g in g.nastyString(1...40) + " at " + NSHomeDirectory() + "/.claude/settings.json" } }) { message in
            let payload = doctor.buildReportPayload(launchInstallError: message)
            if let message {
                try expectEqual(payload["launch_install_error"] as? String, ConnectionDoctor.redactPaths(message), "launch install error in the report")
            } else {
                try expect(payload["launch_install_error"] as? String == nil, "an error was invented")
            }
            try expect(payload.keys.contains("repair_error"), "the repair error slot is missing")
        }
    }

    // DIAG-10 (masko-desktop doctor scope history): the doctor reported agents that were not installed or were turned off.
    func testOnlyConnectedAgentsAreCheckedAndOthersAreNeverAProblem() {
        forAll(runs: 300, generate: { g in
            (agent: g.pick(AgentConnectionTarget.allCases), connected: g.bool(), disconnected: g.bool())
        }) { input in
            let intended = ConnectionDoctor.connectionIntended(input.agent, connected: input.connected, explicitlyDisconnected: input.disconnected)
            try expectEqual(intended, !input.disconnected && (input.agent == .claudeCode || input.connected), "checked \(input)")
            try expectEqual(ConnectionDoctor.notConnectedCheck(input.agent).status, .ok, "a not connected agent read as a problem")
        }
    }

    // DIAG-11 (masko-desktop debug route history): the crash route could be asked to run an arbitrary trigger.
    func testTheCrashRouteAcceptsOnlyPlainTriggersAndNeedsTheToken() {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_.:-")
        forAll(runs: 500, generate: { g in g.optional(0.9) { g in g.bool(0.4) ? g.string(0...90, from: Gen.alphanumeric + ["_", ".", ":", "-"]) : g.nastyString(0...30) } }) { trigger in
            let request = DebugCrashTestRequest(trigger: trigger)
            let trimmed = trigger?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let result = try? request.validatedTrigger(defaultValue: "local_http_endpoint")
            if trimmed.isEmpty {
                try expectEqual(result, "local_http_endpoint", "a blank trigger")
            } else if trimmed.count <= 80, trimmed.rangeOfCharacter(from: allowed.inverted) == nil {
                try expectEqual(result, trimmed, "a plain trigger was refused")
            } else {
                try expect(result == nil, "\(trimmed) was accepted")
            }
            try expect(!HTTPToken.validate(authorizationHeader: trigger), "a trigger passed as the token")
        }
        XCTAssertFalse(HTTPToken.validate(authorizationHeader: nil))
        XCTAssertTrue(HTTPToken.validate(authorizationHeader: "Bearer \(HTTPToken.current)"))
        XCTAssertFalse(HTTPToken.validate(authorizationHeader: "Bearer \(HTTPToken.current)x"))
    }

    // DIAG-12 (masko-desktop diagnostic file history): hook logs and diagnostic files were readable by others and grew without limit.
    func testDiagnosticFilesAreOwnerOnlyAndCutBackAtTheirLimit() throws {
        let sandbox = FileManager.default.temporaryDirectory.appendingPathComponent("diag-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: sandbox) }
        forAll(runs: 150, generate: { g in
            (limit: UInt64(g.pick([0, 64, 256, 1_024])), copies: g.int(0...2), preMode: g.pick([0o644, 0o600, 0o666]),
             writes: g.array(1...12) { g in g.int(1...60) })
        }) { input in
            let file = sandbox.appendingPathComponent(UUID().uuidString).appendingPathComponent("timeline.jsonl")
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: file.path, contents: Data(), attributes: [.posixPermissions: input.preMode])
            for size in input.writes {
                DiagnosticFile.append(Data(repeating: 0x61, count: size), to: file, maxBytes: input.limit, rotatedCopies: input.copies)
                let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
                try expectEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600, "mode after a write")
                let bytes = (attributes[.size] as? NSNumber)?.uint64Value ?? 0
                if input.limit > 0 { try expect(bytes <= max(input.limit, UInt64(size)), "\(bytes) bytes over the limit \(input.limit)") }
            }
            for index in 1...2 {
                let rotated = URL(fileURLWithPath: file.path + ".\(index)")
                guard let attributes = try? FileManager.default.attributesOfItem(atPath: rotated.path) else { continue }
                try expectEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600, "mode of a rotated copy")
            }
        }
    }
}

/// A probe that answers its calls after the given delays and says which
/// call it was.
private final class SequencedProbe: AppHealthProbe, @unchecked Sendable {
    let appId: String
    private let delays: [Double]
    private let lock = NSLock()
    private var calls = 0

    var callCount: Int { lock.withLock { calls } }

    init(appId: String, delays: [Double]) {
        self.appId = appId
        self.delays = delays
    }

    func snapshot(reason: AppHealthRefreshReason) async -> AppHealthSnapshot {
        let call = lock.withLock { () -> Int in
            calls += 1
            return calls
        }
        let startedAt = Date()
        let delay = delays[min(call - 1, delays.count - 1)]
        if delay.isInfinite {
            // Hangs until the store gives up on it.
            while !Task.isCancelled { try? await Task.sleep(nanoseconds: 5_000_000) }
        } else {
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
        }
        return AppHealthProbeResult.make(appId: appId, reason: reason, startedAt: startedAt, status: .connected, diagnostics: ["call": "\(call)"])
    }
}

/// Fires every waiting probe timeout at once, when the test says so.
private final class TimeoutGate: @unchecked Sendable {
    private let lock = NSLock()
    private var fired = false

    func fire() { lock.withLock { fired = true } }

    func waitUntilFired() async {
        while !lock.withLock({ fired }), !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
    }
}

private struct EmptyDoctorNotifications: ConnectionDoctorNotificationReading {
    func totalCount() -> Int { 0 }
    func latest() -> NotificationMessage? { nil }
}

private struct EmptyDoctorSessions: ConnectionDoctorSessionReading {
    var activeSessionCount: Int { 0 }
}

private struct EmptyDoctorMascots: ConnectionDoctorMascotReading {
    var mascots: [SavedMascot] { [] }
}
