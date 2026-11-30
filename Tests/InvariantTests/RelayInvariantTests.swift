import Foundation
import XCTest
@testable import masko

/// Invariants I09 (relay messages replay in inbox order) and I10 (each relay
/// message id replays and is answered at most once), on the real
/// RelayReplayPump with recording local calls.
@MainActor
final class RelayInvariantTests: PropertySuite {
    /// Keeps what the pump asked of the local endpoints.
    private final class Recorder {
        var log: [String] = []
        var answers: [String] = []
        var delays: [Int: Int] = [:]
    }

    private func pump(_ recorder: Recorder) -> RelayReplayPump {
        RelayReplayPump(
            local: { _, body, _ in
                let index = body["i"] as? Int ?? -1
                recorder.log.append("start:\(index)")
                // A local call that takes a while: other tasks run meanwhile.
                for _ in 0..<(recorder.delays[index] ?? 0) { await Task.yield() }
                recorder.log.append("end:\(index)")
                return ["i": index]
            },
            answer: { id, _ in recorder.answers.append(id) }
        )
    }

    private func settle(until done: () -> Bool) async {
        for _ in 0..<2_000 where !done() { await Task.yield() }
    }

    // MARK: - I09

    /// HELD on 300 random batches of 1 to 8 messages (events and questions)
    /// with random local call times: local calls start in inbox order, an
    /// event ends before the next message starts, and a question is posted
    /// only after every earlier event completed.
    func testI09_RelayMessagesReplayInInboxOrderOneAfterTheOther() async {
        await forAllAsync(runs: 300, generate: { g in
            g.array(1...8) { g in (question: g.bool(0.3), delay: g.int(0...6)) }
        }) { messages in
            let recorder = Recorder()
            let pump = self.pump(recorder)
            for (index, message) in messages.enumerated() {
                recorder.delays[index] = message.delay
                pump.enqueue(["id": "m\(index)", "kind": message.question ? "interaction" : "event", "body": ["i": index]])
            }
            let questions = messages.filter(\.question).count
            await self.settle { recorder.answers.count == questions && recorder.log.count == 2 * messages.count }
            let starts = recorder.log.filter { $0.hasPrefix("start:") }
            try expectEqual(starts, messages.indices.map { "start:\($0)" }, "local calls out of inbox order")
            for (index, message) in messages.enumerated() {
                let start = try XCTUnwrap(recorder.log.firstIndex(of: "start:\(index)"))
                for earlier in 0..<index where !messages[earlier].question {
                    let end = try XCTUnwrap(recorder.log.firstIndex(of: "end:\(earlier)"))
                    try expect(end < start, "message \(index) started before event \(earlier) completed: \(recorder.log)")
                }
                if !message.question, index + 1 < messages.count {
                    let next = try XCTUnwrap(recorder.log.firstIndex(of: "start:\(index + 1)"))
                    try expect(recorder.log.firstIndex(of: "end:\(index)")! < next, "the next message did not wait: \(recorder.log)")
                }
            }
            try expectEqual(recorder.answers.sorted(), messages.indices.filter { messages[$0].question }.map { "m\($0)" }.sorted(), "answers")
        }
    }

    /// The suspected counterexample, fixed: [post_tool_call, post_llm_call]
    /// where the first local call is slow. The Stop is handled after the
    /// tool result, not before it.
    func testI09_AStopIsNeverReplayedBeforeTheToolResultBeforeIt() async {
        let recorder = Recorder()
        recorder.delays = [0: 50, 1: 0]
        let pump = self.pump(recorder)
        pump.enqueue(["id": "a", "kind": "event", "body": ["i": 0]])
        pump.enqueue(["id": "b", "kind": "event", "body": ["i": 1]])
        await settle { recorder.log.count == 4 }
        XCTAssertEqual(recorder.log, ["start:0", "end:0", "start:1", "end:1"])
    }

    // MARK: - I10

    private static func sequences(of alphabet: [Int], upTo length: Int) -> [[Int]] {
        var all: [[Int]] = []
        var layer: [[Int]] = [[]]
        for _ in 0..<length {
            layer = layer.flatMap { prefix in alphabet.map { prefix + [$0] } }
            all += layer
        }
        return all
    }

    /// PROVED up to bound: every delivery sequence of 1 to 6 messages over 3
    /// message ids (one event, two questions), duplicates included (1092
    /// sequences). Each id is replayed and answered exactly once, whatever
    /// the redeliveries. The pump remembers the last 512 ids; a redelivery
    /// after 512 newer messages would replay again.
    func testI10_EachRelayMessageReplaysAndIsAnsweredAtMostOnce_exhaustiveUpTo6() async throws {
        let kinds = ["event", "interaction", "interaction"]
        for deliveries in Self.sequences(of: [0, 1, 2], upTo: 6) {
            let recorder = Recorder()
            let pump = self.pump(recorder)
            for id in deliveries {
                pump.enqueue(["id": "m\(id)", "kind": kinds[id], "body": ["i": id]])
            }
            let distinct = Set(deliveries)
            let questions = distinct.filter { kinds[$0] == "interaction" }.count
            await settle { recorder.answers.count == questions && recorder.log.count == 2 * distinct.count }
            for id in 0..<3 {
                let replays = recorder.log.filter { $0 == "start:\(id)" }.count
                XCTAssertEqual(replays, distinct.contains(id) ? 1 : 0, "\(deliveries): id \(id) replayed \(replays) times")
                let answers = recorder.answers.filter { $0 == "m\(id)" }.count
                XCTAssertEqual(answers, distinct.contains(id) && kinds[id] == "interaction" ? 1 : 0, "\(deliveries): id \(id) answered \(answers) times")
            }
        }
    }

    /// PROVED for every malformed message shape: one with no id, no kind, an
    /// unknown kind or no body is never replayed and never answered.
    func testI10_AMessageThatCannotBeReplayedIsDropped() async {
        let recorder = Recorder()
        let pump = self.pump(recorder)
        let malformed: [[String: Any]] = [
            ["kind": "event", "body": ["i": 0]],
            ["id": "x1", "body": ["i": 1]],
            ["id": "x2", "kind": "unknown", "body": ["i": 2]],
            ["id": "x3", "kind": "interaction"],
            ["id": 4, "kind": "event", "body": ["i": 4]],
        ]
        for message in malformed {
            XCTAssertNil(pump.enqueue(message), "\(message) was queued")
        }
        await settle { false }
        XCTAssertTrue(recorder.log.isEmpty)
        XCTAssertTrue(recorder.answers.isEmpty)
    }
}
