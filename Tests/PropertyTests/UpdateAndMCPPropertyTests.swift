import Foundation
import MCPBridgeCore
import XCTest
@testable import masko

/// Rules of silent updates, the stdio MCP bridge, the local MCP ask and the
/// mailbox poll.
@MainActor
final class UpdateAndMCPPropertyTests: PropertySuite {
    // UPDATE-01 (masko-desktop update history): an update restarted Masko while an agent waited, or reported its install twice.
    func testAReadyUpdateInstallsOnlyAtAnAllowedMomentAndReportsItOnce() {
        enum Step { case ready(version: Int, critical: Bool), moment(request: Bool, typing: Bool), tick, gone }
        forAll(runs: 400, generate: { g in
            g.array(1...14) { g -> Step in
                switch g.int(0..<7) {
                case 0, 1: return .ready(version: g.int(1...2), critical: g.bool(0.3))
                case 2, 3: return .moment(request: g.bool(), typing: g.bool())
                case 4, 5: return .tick
                default: return .gone
                }
            }
        }) { steps in
            var moment = AppUpdateMoment(requestWaiting: true, typingInMasko: true)
            var ticks: [Int: @MainActor () -> Void] = [:]
            var nextTick = 0
            var events: [(AnalyticsEvent, [String: Any])] = []
            var installs: [(version: String, moment: AppUpdateMoment, critical: Bool)] = []
            let updater = AppUpdater(
                driver: PropertyUpdateDriver(),
                track: { events.append(($0, $1)) },
                reportError: { _, _, _ in },
                scheduleTick: { _, tick in
                    let id = nextTick
                    nextTick += 1
                    ticks[id] = tick
                    return { ticks[id] = nil }
                },
                wakeNotifications: NotificationCenter()
            )
            updater.currentMoment = { moment }
            for step in steps {
                switch step {
                case let .ready(version, critical):
                    updater.updateReady(version: "\(version)", isCritical: critical) {
                        installs.append(("\(version)", moment, critical))
                    }
                case let .moment(request, typing):
                    moment = AppUpdateMoment(requestWaiting: request, typingInMasko: typing)
                case .tick:
                    for tick in ticks.values { tick() }
                case .gone:
                    updater.updateGone()
                    try expect(!updater.hasUpdate, "an update stayed after Sparkle dropped it")
                    try expect(ticks.isEmpty, "the quiet check kept ticking after the update went away")
                }
                for install in installs {
                    let allowed = install.critical ? !install.moment.requestWaiting : install.moment.isQuiet
                    try expect(allowed, "installed \(install.version) at \(install.moment)")
                }
            }
            // One install event per update: between two readies of a new
            // version (or after the update went away), at most one.
            let started = events.filter { $0.0 == .updateInstallStarted }.count
            let readies = steps.reduce(into: (count: 0, last: String?.none)) { state, step in
                switch step {
                case let .ready(version, _):
                    if state.last != "\(version)" { state.count += 1 }
                    state.last = "\(version)"
                case .gone: state.last = nil
                default: break
                }
            }.count
            try expect(started <= readies, "\(started) install events for \(readies) updates: \(steps)")
        }
    }

    // MCP-01 (masko-desktop MCP bridge history): the bridge crashed or hung on partial lines, junk or a missing app.
    func testTheBridgeAnswersEveryRequestOnceOnOneLineWhateverTheChunks() {
        enum Message { case request(id: Int, method: String), notification(String), junk(String), blank }
        forAll(runs: 400, generate: { g in
            (messages: g.array(0...8) { g -> Message in
                switch g.int(0..<6) {
                case 0, 1: return .request(id: g.int(0...999), method: g.pick(["tools/call", "tools/list", "initialize", "ping"]))
                case 2: return .notification(g.pick(["notifications/initialized", "notifications/cancelled"]))
                case 3: return .junk(g.string(1...12, from: Gen.lowercase + [" ", "{", ":"]))
                default: return .blank
                }
            }, partial: g.optional(0.4) { g in "{\"jsonrpc\":\"2.0\",\"id\":" + String(g.int(0...9)) }, cuts: g.array(0...6) { g in g.int(1...40) },
             crlf: g.bool(0.3), failure: g.pick([MCPBridgeCore.Failure.notRunning, .unauthorized, .httpStatus(500), .transport("down")]))
        }) { input in
            let lines = input.messages.map { message -> String in
                switch message {
                case let .request(id, method): return "{\"jsonrpc\":\"2.0\",\"id\":\(id),\"method\":\"\(method)\",\"params\":{\"a\":\"x\\ny\"}}"
                case let .notification(method): return "{\"jsonrpc\":\"2.0\",\"method\":\"\(method)\"}"
                case let .junk(text): return "not json \(text)"
                case .blank: return "  "
                }
            }
            var stream = Data(lines.map { $0 + (input.crlf ? "\r\n" : "\n") }.joined().utf8)
            if let partial = input.partial { stream.append(Data(partial.utf8)) }
            var buffer = Data()
            var taken: [Data] = []
            var offset = 0
            for cut in input.cuts + [stream.count] where offset < stream.count {
                let end = min(stream.count, offset + cut)
                buffer.append(stream[offset..<end])
                offset = end
                taken += MCPBridgeCore.takeMessages(from: &buffer)
            }
            let expected = lines.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            try expectEqual(taken.map { String(decoding: $0, as: UTF8.self) }, expected, "complete lines")
            try expectEqual(String(decoding: buffer, as: UTF8.self), input.partial ?? "", "the partial line was not kept")
            for (message, data) in zip(input.messages.filter { if case .blank = $0 { return false }; return true }, taken) {
                let reply = MCPBridgeCore.failureReply(for: data, failure: input.failure)
                switch message {
                case let .request(id, method):
                    let line = MCPBridgeCore.outputLine(try XCTUnwrap(reply))
                    try expectEqual(line.filter { $0 == 0x0A }.count, 1, "a reply on more than one line")
                    let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: line) as? [String: Any])
                    try expectEqual(object["id"] as? Int, id, "reply id")
                    if method == "tools/call" {
                        try expectEqual((object["result"] as? [String: Any])?["isError"] as? Bool, true, "a tool call error result")
                    } else {
                        try expectEqual((object["error"] as? [String: Any])?["code"] as? Int, MCPBridgeCore.appUnavailableCode, "a JSON-RPC error")
                    }
                case .notification:
                    try expect(reply == nil, "a notification got a reply")
                case .junk:
                    let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: try XCTUnwrap(reply)) as? [String: Any])
                    try expectEqual((object["error"] as? [String: Any])?["code"] as? Int, -32700, "a parse error")
                case .blank:
                    break
                }
            }
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("mcp-port-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        forAll(runs: 300, generate: { g in g.pick(["", "0", "65535", "65536", "-1", " 8080\n", "80 80", "abc", String(g.int(0...70_000)), g.nastyString(0...6)]) }) { text in
            let path = directory.appendingPathComponent("port").path
            try text.write(toFile: path, atomically: true, encoding: .utf8)
            let port = MCPBridgeCore.readPort(atPath: path)
            let expected = UInt16(text.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0 > 0 ? $0 : nil }
            try expectEqual(port, expected, "port read from \(text.debugDescription)")
        }
    }

    // MCP-02 (masko-desktop local MCP ask history): an ask waited forever or resumed twice when answer, timeout and close raced.
    func testAnAskResumesExactlyOnceWithTheFirstOutcome() async {
        enum Op: CaseIterable { case answer, decision, cancel, expire, finish, permissions }
        await forAllAsync(runs: 200, generate: { g in
            (ops: g.array(1...5) { g in g.pick(Op.allCases) }, waitFirst: g.bool(), answer: g.identifier())
        }) { input in
            let transport = MaskoMCPQuestionTransport(question: "Which?")
            let waiter = Task { await transport.waitForOutcome() }
            if input.waitFirst { for _ in 0..<3 { await Task.yield() } }
            for op in input.ops {
                switch op {
                case .answer: transport.sendAllowWithUpdatedInput(["answers": ["Which?": input.answer]])
                case .decision: transport.sendDecision(.allow)
                case .cancel: transport.cancel()
                case .expire: transport.expire()
                case .finish: transport.finishIfPending()
                case .permissions: transport.sendAllowWithUpdatedPermissions([])
                }
            }
            let expected: MaskoMCPAskResult = switch input.ops[0] {
            case .answer: .answered(input.answer)
            case .expire: .noAnswer
            case .decision, .cancel, .finish, .permissions: .dismissed
            }
            let outcome = await waiter.value
            try expectEqual(outcome, expected, "outcome of \(input.ops)")
            try expectEqual(await transport.waitForOutcome(), expected, "a later wait saw another outcome")
            try expect(!transport.isAlive, "the card is still open after \(input.ops)")
        }
    }

    // MCP-04 (masko-desktop mailbox history): the mailbox kept polling every 20 s while masko.ai could not answer.
    func testTheMailboxBacksOffByDoublingUpToTheMaximumAndResetsOnSuccess() {
        forAll(runs: 500, generate: { g in g.array(1...20) { g in g.bool(0.3) } }) { results in
            var interval = MascotMailboxPoller.pollInterval
            var failures = 0
            for succeeded in results {
                interval = MascotMailboxPoller.nextInterval(after: interval, succeeded: succeeded)
                failures = succeeded ? 0 : failures + 1
                let expected = min(MascotMailboxPoller.maxPollInterval, MascotMailboxPoller.pollInterval * pow(2, Double(failures)))
                try expectEqual(interval, expected, "interval after \(results)")
                try expect(interval <= MascotMailboxPoller.maxPollInterval, "interval over the maximum")
            }
        }
    }
}

private final class PropertyUpdateDriver: AppUpdateDriver {
    var canCheckForUpdates = true
    var automaticallyChecksForUpdates = false
    var automaticallyDownloadsUpdates = false
    func checkForUpdates() {}
    func checkForUpdatesInBackground() {}
}
