import Foundation
import XCTest
@testable import masko

private final class FakeSessionFileWatcher: SessionFileChangeWatching {
    var onChange: ((SessionFileChange) -> Void)?
    private(set) var startCount = 0
    private(set) var stopCount = 0

    func start() throws { startCount += 1 }
    func stop() { stopCount += 1 }
    func emit(_ change: SessionFileChange) { onChange?(change) }
}

@MainActor
final class SessionMonitoringEventModeTests: XCTestCase {
    func testClaudeEventModeReadsAtomicNewMainTranscript() async throws {
        let root = temporaryDirectory("claude-events")
        defer { try? FileManager.default.removeItem(at: root) }
        let project = root.appendingPathComponent("-Users-test-project")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let watcher = FakeSessionFileWatcher()
        let monitor = ClaudeSessionMonitor(
            rootURL: root,
            watcherFactory: { _ in watcher }
        )
        var events: [AgentEvent] = []
        monitor.onEventReceived = { events.append($0) }
        monitor.start()
        defer { monitor.stop() }

        let file = project.appendingPathComponent("session-one.jsonl")
        let prompt = #"{"type":"user","sessionId":"session-one","cwd":"/Users/test/project","isSidechain":false,"message":{"role":"user","content":"hello"}}"#
        try Data((prompt + "\n").utf8).write(to: file)
        watcher.emit(.paths([file]))
        await Task.yield()

        XCTAssertEqual(events.map(\.eventType), [.userPromptSubmit])
    }

    func testClaudeEventModeRejectsSubagentTranscript() async throws {
        let root = temporaryDirectory("claude-subagent-events")
        defer { try? FileManager.default.removeItem(at: root) }
        let subagents = root
            .appendingPathComponent("-Users-test-project")
            .appendingPathComponent("session-one")
            .appendingPathComponent("subagents")
        try FileManager.default.createDirectory(at: subagents, withIntermediateDirectories: true)
        let watcher = FakeSessionFileWatcher()
        let monitor = ClaudeSessionMonitor(
            rootURL: root,
            watcherFactory: { _ in watcher }
        )
        var events: [AgentEvent] = []
        monitor.onEventReceived = { events.append($0) }
        monitor.start()
        defer { monitor.stop() }

        let file = subagents.appendingPathComponent("agent-one.jsonl")
        let prompt = #"{"type":"user","sessionId":"session-one","cwd":"/Users/test/project","isSidechain":false,"message":{"role":"user","content":"hello"}}"#
        try Data((prompt + "\n").utf8).write(to: file)
        watcher.emit(.paths([file]))
        await Task.yield()

        XCTAssertTrue(events.isEmpty)
    }

    func testClaudeDroppedEventReconciliationFindsMissedNewFile() async throws {
        let root = temporaryDirectory("claude-reconciliation")
        defer { try? FileManager.default.removeItem(at: root) }
        let project = root.appendingPathComponent("-Users-test-project")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let watcher = FakeSessionFileWatcher()
        let monitor = ClaudeSessionMonitor(
            rootURL: root,
            watcherFactory: { _ in watcher }
        )
        var events: [AgentEvent] = []
        monitor.onEventReceived = { events.append($0) }
        monitor.start()
        defer { monitor.stop() }

        let file = project.appendingPathComponent("missed-session.jsonl")
        let prompt = #"{"type":"user","sessionId":"missed-session","cwd":"/Users/test/project","isSidechain":false,"message":{"role":"user","content":"hello"}}"#
        try Data((prompt + "\n").utf8).write(to: file)
        watcher.emit(.reconciliationRequired(.eventsDropped))
        await Task.yield()

        XCTAssertEqual(events.map(\.eventType), [.userPromptSubmit])
    }

    func testCodexEventModeReadsNewTranscriptAndRestoresContext() async throws {
        let root = temporaryDirectory("codex-events")
        defer { try? FileManager.default.removeItem(at: root) }
        let day = root.appendingPathComponent("2026/07/19")
        try FileManager.default.createDirectory(at: day, withIntermediateDirectories: true)
        let watcher = FakeSessionFileWatcher()
        let monitor = CodexSessionMonitor(
            rootURL: root,
            watcherFactory: { _ in watcher }
        )
        var events: [AgentEvent] = []
        monitor.onEventReceived = { events.append($0) }
        monitor.start(bootstrapRecentFiles: false)
        defer { monitor.stop() }

        let session = "019cd686-3b91-78a1-9356-21b475548352"
        let file = day.appendingPathComponent("rollout-2026-07-19-\(session).jsonl")
        let lines = [
            #"{"type":"session_meta","payload":{"id":"019cd686-3b91-78a1-9356-21b475548352","cwd":"/Users/test/project","source":"cli","originator":"codex_cli_rs"}}"#,
            #"{"type":"event_msg","payload":{"type":"task_started","turn_id":"turn-one"}}"#
        ].joined(separator: "\n") + "\n"
        try Data(lines.utf8).write(to: file)
        watcher.emit(.paths([file]))
        await Task.yield()
        await Task.yield()

        XCTAssertEqual(events.map(\.eventType), [.sessionStart, .userPromptSubmit])
        XCTAssertEqual(events.last?.cwd, "/Users/test/project")
    }

    func testCodexEventModeDeliversEscapeInterruptAppendedToTrackedTranscript() async throws {
        let root = temporaryDirectory("codex-escape-events")
        defer { try? FileManager.default.removeItem(at: root) }
        let day = root.appendingPathComponent("2026/07/19")
        try FileManager.default.createDirectory(at: day, withIntermediateDirectories: true)
        let watcher = FakeSessionFileWatcher()
        let monitor = CodexSessionMonitor(
            rootURL: root,
            watcherFactory: { _ in watcher }
        )
        let interrupted = expectation(description: "Escape interrupt delivered")
        var events: [AgentEvent] = []
        monitor.onEventReceived = { event in
            events.append(event)
            if event.eventType == .stop, event.reason == "interrupted" {
                interrupted.fulfill()
            }
        }
        monitor.start(bootstrapRecentFiles: false)
        defer { monitor.stop() }

        let session = "019cd686-3b91-78a1-9356-21b475548352"
        let file = day.appendingPathComponent("rollout-2026-07-19-\(session).jsonl")
        let initialLines = [
            #"{"type":"session_meta","payload":{"id":"019cd686-3b91-78a1-9356-21b475548352","cwd":"/Users/test/project","source":"cli","originator":"codex_cli_rs"}}"#,
            #"{"type":"event_msg","payload":{"type":"task_started","turn_id":"turn-one"}}"#
        ].joined(separator: "\n") + "\n"
        try Data(initialLines.utf8).write(to: file)
        watcher.emit(.paths([file]))
        await Task.yield()
        await Task.yield()

        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(
            (#"{"type":"event_msg","payload":{"type":"turn_aborted","turn_id":"turn-one"}}"# + "\n").utf8
        ))
        watcher.emit(.paths([file]))

        await fulfillment(of: [interrupted], timeout: 1)
        XCTAssertEqual(events.map(\.eventType), [.sessionStart, .userPromptSubmit, .stop])
        XCTAssertEqual(events.last?.sessionId, session)
    }

    func testCodexPeriodicReconciliationDeliversEscapeWhenFileEventIsMissed() async throws {
        let root = temporaryDirectory("codex-missed-escape-event")
        defer { try? FileManager.default.removeItem(at: root) }
        let day = root.appendingPathComponent("2026/07/19")
        try FileManager.default.createDirectory(at: day, withIntermediateDirectories: true)
        let watcher = FakeSessionFileWatcher()
        let monitor = CodexSessionMonitor(
            rootURL: root,
            watcherFactory: { _ in watcher }
        )
        let interrupted = expectation(description: "missed Escape file event recovered")
        monitor.onEventReceived = { event in
            if event.eventType == .stop, event.reason == "interrupted" {
                interrupted.fulfill()
            }
        }
        monitor.start(bootstrapRecentFiles: false)
        defer { monitor.stop() }

        let session = "019cd686-3b91-78a1-9356-21b475548352"
        let file = day.appendingPathComponent("rollout-2026-07-19-\(session).jsonl")
        let initialLines = [
            #"{"type":"session_meta","payload":{"id":"019cd686-3b91-78a1-9356-21b475548352","cwd":"/Users/test/project","source":"cli","originator":"codex_cli_rs"}}"#,
            #"{"type":"event_msg","payload":{"type":"task_started","turn_id":"turn-one"}}"#
        ].joined(separator: "\n") + "\n"
        try Data(initialLines.utf8).write(to: file)
        watcher.emit(.paths([file]))
        await Task.yield()
        await Task.yield()

        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(
            (#"{"type":"event_msg","payload":{"type":"turn_aborted","turn_id":"turn-one"}}"# + "\n").utf8
        ))

        // Reproduce a missed path callback. Periodic reconciliation remains the
        // bounded correctness fallback without polling every tracked file each
        // second while the system is idle.
        watcher.emit(.reconciliationRequired(.periodic))

        await fulfillment(of: [interrupted], timeout: 1)
    }

    func testClaudeHistoricalTranscriptResumeDeliversFirstNewPromptWithoutReplay() async throws {
        let root = temporaryDirectory("claude-historical-resume")
        defer { try? FileManager.default.removeItem(at: root) }
        let project = root.appendingPathComponent("-Users-test-project")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let file = project.appendingPathComponent("historical-session.jsonl")
        let historical = [
            #"{"type":"user","sessionId":"historical-session","cwd":"/Users/test/project","isSidechain":false,"message":{"role":"user","content":"old prompt"}}"#,
            #"{"type":"system","subtype":"turn_duration","durationMs":1234,"sessionId":"historical-session"}"#
        ].joined(separator: "\n") + "\n"
        try Data(historical.utf8).write(to: file)
        try FileManager.default.setAttributes(
            [.creationDate: Date().addingTimeInterval(-7_200),
             .modificationDate: Date().addingTimeInterval(-7_200)],
            ofItemAtPath: file.path
        )

        let watcher = FakeSessionFileWatcher()
        let monitor = ClaudeSessionMonitor(
            rootURL: root,
            watcherFactory: { _ in watcher }
        )
        var events: [AgentEvent] = []
        monitor.onEventReceived = { events.append($0) }
        monitor.start()
        defer { monitor.stop() }

        let resumed = #"{"type":"user","sessionId":"historical-session","cwd":"/Users/test/project","isSidechain":false,"message":{"role":"user","content":"resumed prompt"}}"#
        try append(resumed, to: file)
        watcher.emit(.paths([file]))
        await Task.yield()
        await Task.yield()

        XCTAssertEqual(events.map(\.eventType), [.userPromptSubmit])
    }

    func testClaudeHistoricalTranscriptResumeDeliversFirstTerminalRecord() async throws {
        let root = temporaryDirectory("claude-historical-terminal")
        defer { try? FileManager.default.removeItem(at: root) }
        let project = root.appendingPathComponent("-Users-test-project")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let file = project.appendingPathComponent("historical-terminal.jsonl")
        let historical = #"{"type":"user","sessionId":"historical-terminal","cwd":"/Users/test/project","isSidechain":false,"message":{"role":"user","content":"old active prompt"}}"#
        try Data((historical + "\n").utf8).write(to: file)
        try FileManager.default.setAttributes(
            [.creationDate: Date().addingTimeInterval(-7_200),
             .modificationDate: Date().addingTimeInterval(-7_200)],
            ofItemAtPath: file.path
        )

        let watcher = FakeSessionFileWatcher()
        let monitor = ClaudeSessionMonitor(
            rootURL: root,
            watcherFactory: { _ in watcher }
        )
        var events: [AgentEvent] = []
        monitor.onEventReceived = { events.append($0) }
        monitor.start()
        defer { monitor.stop() }

        let terminal = #"{"type":"system","subtype":"turn_duration","durationMs":1234,"sessionId":"historical-terminal"}"#
        try append(terminal, to: file)
        watcher.emit(.paths([file]))
        await Task.yield()
        await Task.yield()

        XCTAssertEqual(events.map(\.eventType), [.stop])
    }

    func testClaudeHistoricalResumeWaitsForPartialNewPrompt() async throws {
        let root = temporaryDirectory("claude-partial-historical-resume")
        defer { try? FileManager.default.removeItem(at: root) }
        let project = root.appendingPathComponent("-Users-test-project")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let file = project.appendingPathComponent("historical-partial.jsonl")
        let historical = [
            #"{"type":"user","sessionId":"historical-partial","cwd":"/Users/test/project","isSidechain":false,"message":{"role":"user","content":"old prompt"}}"#,
            #"{"type":"system","subtype":"turn_duration","durationMs":1234,"sessionId":"historical-partial"}"#,
        ].joined(separator: "\n") + "\n"
        try Data(historical.utf8).write(to: file)
        try FileManager.default.setAttributes(
            [.creationDate: Date().addingTimeInterval(-7_200),
             .modificationDate: Date().addingTimeInterval(-7_200)],
            ofItemAtPath: file.path
        )

        let watcher = FakeSessionFileWatcher()
        let monitor = ClaudeSessionMonitor(
            rootURL: root,
            watcherFactory: { _ in watcher }
        )
        var events: [AgentEvent] = []
        monitor.onEventReceived = { events.append($0) }
        monitor.start()
        defer { monitor.stop() }

        let prompt = #"{"type":"user","sessionId":"historical-partial","cwd":"/Users/test/project","isSidechain":false,"message":{"role":"user","content":"new prompt"}}"#
        let split = prompt.index(prompt.endIndex, offsetBy: -2)
        try appendRaw(String(prompt[..<split]), to: file)
        watcher.emit(.paths([file]))
        await Task.yield()
        await Task.yield()
        XCTAssertTrue(events.isEmpty)

        try appendRaw(String(prompt[split...]) + "\n", to: file)
        watcher.emit(.paths([file]))
        await Task.yield()
        await Task.yield()
        XCTAssertEqual(events.map(\.eventType), [.userPromptSubmit])
    }

    func testCodexHistoricalTranscriptResumeDeliversFirstNewTurnWithoutReplay() async throws {
        let root = temporaryDirectory("codex-historical-resume")
        defer { try? FileManager.default.removeItem(at: root) }
        let day = root.appendingPathComponent("2026/07/19")
        try FileManager.default.createDirectory(at: day, withIntermediateDirectories: true)
        let session = "019cd686-3b91-78a1-9356-21b475548352"
        let file = day.appendingPathComponent("rollout-2026-07-19-\(session).jsonl")
        let historical = [
            #"{"type":"session_meta","payload":{"id":"019cd686-3b91-78a1-9356-21b475548352","cwd":"/Users/test/project","source":"cli","originator":"codex_cli_rs"}}"#,
            #"{"type":"event_msg","payload":{"type":"task_started","turn_id":"old-turn"}}"#,
            #"{"type":"event_msg","payload":{"type":"task_complete","turn_id":"old-turn"}}"#
        ].joined(separator: "\n") + "\n"
        try Data(historical.utf8).write(to: file)
        try FileManager.default.setAttributes(
            [.creationDate: Date().addingTimeInterval(-7_200),
             .modificationDate: Date().addingTimeInterval(-7_200)],
            ofItemAtPath: file.path
        )

        let watcher = FakeSessionFileWatcher()
        let monitor = CodexSessionMonitor(
            rootURL: root,
            watcherFactory: { _ in watcher }
        )
        var events: [AgentEvent] = []
        monitor.onEventReceived = { events.append($0) }
        monitor.start(bootstrapRecentFiles: false)
        defer { monitor.stop() }

        try append(
            #"{"type":"event_msg","payload":{"type":"task_started","turn_id":"new-turn"}}"#,
            to: file
        )
        watcher.emit(.paths([file]))
        await Task.yield()
        await Task.yield()

        XCTAssertEqual(events.map(\.eventType), [.userPromptSubmit])
        XCTAssertEqual(events.first?.cwd, "/Users/test/project")
    }

    func testCodexHistoricalTranscriptResumeDeliversFirstTerminalRecord() async throws {
        let root = temporaryDirectory("codex-historical-terminal")
        defer { try? FileManager.default.removeItem(at: root) }
        let day = root.appendingPathComponent("2026/07/19")
        try FileManager.default.createDirectory(at: day, withIntermediateDirectories: true)
        let session = "019cd686-3b91-78a1-9356-21b475548352"
        let file = day.appendingPathComponent("rollout-2026-07-19-\(session).jsonl")
        let historical = [
            #"{"type":"session_meta","payload":{"id":"019cd686-3b91-78a1-9356-21b475548352","cwd":"/Users/test/project","source":"cli","originator":"codex_cli_rs"}}"#,
            #"{"type":"event_msg","payload":{"type":"task_started","turn_id":"active-turn"}}"#
        ].joined(separator: "\n") + "\n"
        try Data(historical.utf8).write(to: file)
        try FileManager.default.setAttributes(
            [.creationDate: Date().addingTimeInterval(-7_200),
             .modificationDate: Date().addingTimeInterval(-7_200)],
            ofItemAtPath: file.path
        )

        let watcher = FakeSessionFileWatcher()
        let monitor = CodexSessionMonitor(
            rootURL: root,
            watcherFactory: { _ in watcher }
        )
        var events: [AgentEvent] = []
        monitor.onEventReceived = { events.append($0) }
        monitor.start(bootstrapRecentFiles: false)
        defer { monitor.stop() }

        try append(
            #"{"type":"event_msg","payload":{"type":"turn_aborted","turn_id":"active-turn"}}"#,
            to: file
        )
        watcher.emit(.paths([file]))
        await Task.yield()
        await Task.yield()

        XCTAssertEqual(events.map(\.eventType), [.stop])
        XCTAssertEqual(events.first?.reason, "interrupted")
    }

    func testCodexHistoricalResumeWaitsForPartialTerminalRecord() async throws {
        let root = temporaryDirectory("codex-partial-historical-terminal")
        defer { try? FileManager.default.removeItem(at: root) }
        let day = root.appendingPathComponent("2026/07/19")
        try FileManager.default.createDirectory(at: day, withIntermediateDirectories: true)
        let session = "019cd686-3b91-78a1-9356-21b475548352"
        let file = day.appendingPathComponent("rollout-2026-07-19-\(session).jsonl")
        let historical = [
            #"{"type":"session_meta","payload":{"id":"019cd686-3b91-78a1-9356-21b475548352","cwd":"/Users/test/project","source":"cli","originator":"codex_cli_rs"}}"#,
            #"{"type":"event_msg","payload":{"type":"task_started","turn_id":"active-turn"}}"#,
        ].joined(separator: "\n") + "\n"
        try Data(historical.utf8).write(to: file)
        try FileManager.default.setAttributes(
            [.creationDate: Date().addingTimeInterval(-7_200),
             .modificationDate: Date().addingTimeInterval(-7_200)],
            ofItemAtPath: file.path
        )

        let watcher = FakeSessionFileWatcher()
        let monitor = CodexSessionMonitor(
            rootURL: root,
            watcherFactory: { _ in watcher }
        )
        var events: [AgentEvent] = []
        monitor.onEventReceived = { events.append($0) }
        monitor.start(bootstrapRecentFiles: false)
        defer { monitor.stop() }

        let terminal = #"{"type":"event_msg","payload":{"type":"turn_aborted","turn_id":"active-turn"}}"#
        let split = terminal.index(terminal.endIndex, offsetBy: -2)
        try appendRaw(String(terminal[..<split]), to: file)
        watcher.emit(.paths([file]))
        await Task.yield()
        await Task.yield()
        XCTAssertTrue(events.isEmpty)

        try appendRaw(String(terminal[split...]) + "\n", to: file)
        watcher.emit(.paths([file]))
        await Task.yield()
        await Task.yield()
        XCTAssertEqual(events.map(\.eventType), [.stop])
        XCTAssertEqual(events.first?.reason, "interrupted")
    }

    func testClaudeStartupDiscoveryPrunesFilesAfterTheRetentionWindow() throws {
        let root = temporaryDirectory("claude-bounded-discovery")
        defer { try? FileManager.default.removeItem(at: root) }
        let project = root.appendingPathComponent("-Users-test-project")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)

        let oldFile = project.appendingPathComponent("historical-session.jsonl")
        let recentFile = project.appendingPathComponent("recent-session.jsonl")
        try Data("{}\n".utf8).write(to: oldFile)
        try Data("{}\n".utf8).write(to: recentFile)

        var now = Date()
        try FileManager.default.setAttributes(
            [.modificationDate: now.addingTimeInterval(-7_200)],
            ofItemAtPath: oldFile.path
        )
        try FileManager.default.setAttributes(
            [.modificationDate: now.addingTimeInterval(-60)],
            ofItemAtPath: recentFile.path
        )

        let watcher = FakeSessionFileWatcher()
        let monitor = ClaudeSessionMonitor(
            rootURL: root,
            discoveryWindow: 3_600,
            dateProvider: { now },
            watcherFactory: { _ in watcher }
        )
        monitor.start()
        defer { monitor.stop() }

        watcher.emit(.reconciliationRequired(.startup))
        XCTAssertEqual(monitor.trackedTranscriptCount, 1)

        // Event-path recovery handles a future resume from a bounded tail, so
        // inactive files do not remain in the periodic stat set forever.
        now = now.addingTimeInterval(7_200)
        watcher.emit(.reconciliationRequired(.periodic))
        XCTAssertEqual(monitor.trackedTranscriptCount, 0)
    }

    func testStopPreventsQueuedClaudeDelivery() async throws {
        let root = temporaryDirectory("claude-stop-generation")
        defer { try? FileManager.default.removeItem(at: root) }
        let project = root.appendingPathComponent("-Users-test-project")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let watcher = FakeSessionFileWatcher()
        let monitor = ClaudeSessionMonitor(
            rootURL: root,
            watcherFactory: { _ in watcher }
        )
        var events: [AgentEvent] = []
        monitor.onEventReceived = { events.append($0) }
        monitor.start()

        let file = project.appendingPathComponent("stopped-session.jsonl")
        let prompt = #"{"type":"user","sessionId":"stopped-session","cwd":"/Users/test/project","isSidechain":false,"message":{"role":"user","content":"hello"}}"#
        try Data((prompt + "\n").utf8).write(to: file)
        watcher.emit(.paths([file]))
        monitor.stop()
        await Task.yield()

        XCTAssertTrue(events.isEmpty)
    }

    func testStopPreventsQueuedCodexDelivery() async throws {
        let root = temporaryDirectory("codex-stop-generation")
        defer { try? FileManager.default.removeItem(at: root) }
        let day = root.appendingPathComponent("2026/07/19")
        try FileManager.default.createDirectory(at: day, withIntermediateDirectories: true)
        let watcher = FakeSessionFileWatcher()
        let monitor = CodexSessionMonitor(
            rootURL: root,
            watcherFactory: { _ in watcher }
        )
        var events: [AgentEvent] = []
        monitor.onEventReceived = { events.append($0) }
        monitor.start(bootstrapRecentFiles: false)

        let session = "019cd686-3b91-78a1-9356-21b475548352"
        let file = day.appendingPathComponent("rollout-2026-07-19-\(session).jsonl")
        let line = #"{"type":"event_msg","payload":{"type":"task_started","turn_id":"turn-one"}}"#
        try Data((line + "\n").utf8).write(to: file)
        watcher.emit(.paths([file]))
        monitor.stop()
        await Task.yield()

        XCTAssertTrue(events.isEmpty)
    }

    private func append(_ line: String, to file: URL) throws {
        try appendRaw(line + "\n", to: file)
    }

    private func appendRaw(_ text: String, to file: URL) throws {
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
    }

    private func temporaryDirectory(_ name: String) -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(name)-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

final class SessionFileChangeWatcherIntegrationTests: XCTestCase {
    func testProductionWatcherDeliversCreatedJSONLPathAndStopsCleanly() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("session-watcher-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let delivered = expectation(description: "created path delivered")
        let file = root.appendingPathComponent("created.jsonl")
        let watcher = SessionFileChangeWatcher(
            rootURL: root,
            latency: 0.05,
            reconciliationInterval: 60
        )
        watcher.onChange = { change in
            guard case .paths(let paths) = change,
                  paths.contains(file.standardizedFileURL) else { return }
            delivered.fulfill()
        }

        try watcher.start()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/touch")
        process.arguments = [file.path]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        wait(for: [delivered], timeout: 3)
        watcher.stop()
        watcher.stop()
    }

    func testProductionWatcherRebuildsWhenMissingRootAppears() throws {
        let parent = FileManager.default.temporaryDirectory
            .appendingPathComponent("missing-session-root-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: parent) }
        let root = parent.appendingPathComponent("agent/sessions")
        let rebuilt = expectation(description: "root change reconciliation")
        let watcher = SessionFileChangeWatcher(rootURL: root, latency: 0.05)
        watcher.onChange = { change in
            if change == .reconciliationRequired(.rootChanged) {
                rebuilt.fulfill()
            }
        }

        try watcher.start()
        try watcher.start()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/mkdir")
        process.arguments = ["-p", root.path]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        wait(for: [rebuilt], timeout: 3)
        watcher.stop()
    }

    @MainActor
    func testProductionCodexWatcherDeliversAppendedEscapeInterrupt() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("codex-watcher-\(UUID().uuidString)")
        let day = root.appendingPathComponent("2026/07/19")
        try FileManager.default.createDirectory(at: day, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let taskStarted = expectation(description: "task start delivered")
        let interrupted = expectation(description: "Escape interrupt delivered")
        let monitor = CodexSessionMonitor(rootURL: root)
        monitor.onEventReceived = { event in
            if event.eventType == .userPromptSubmit {
                taskStarted.fulfill()
            }
            if event.eventType == .stop, event.reason == "interrupted" {
                interrupted.fulfill()
            }
        }
        monitor.start(bootstrapRecentFiles: false)
        defer { monitor.stop() }

        let session = "019cd686-3b91-78a1-9356-21b475548352"
        let file = day.appendingPathComponent("rollout-2026-07-19-\(session).jsonl")
        try appendExternally(
            [
                #"{"type":"session_meta","payload":{"id":"019cd686-3b91-78a1-9356-21b475548352","cwd":"/Users/test/project","source":"cli","originator":"codex_cli_rs"}}"#,
                #"{"type":"event_msg","payload":{"type":"task_started","turn_id":"turn-one"}}"#
            ],
            to: file
        )
        await fulfillment(of: [taskStarted], timeout: 3)

        try appendExternally(
            [#"{"type":"event_msg","payload":{"type":"turn_aborted","turn_id":"turn-one"}}"#],
            to: file
        )
        await fulfillment(of: [interrupted], timeout: 3)
    }

    @MainActor
    func testProductionCodexWatcherDoesNotStarveEscapeBehindBusyTranscript() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("codex-busy-watcher-\(UUID().uuidString)")
        let day = root.appendingPathComponent("2026/07/19")
        try FileManager.default.createDirectory(at: day, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let taskStarted = expectation(description: "target task start delivered")
        let interrupted = expectation(description: "target Escape delivered without starvation")
        let targetSession = "019cd686-3b91-78a1-9356-21b475548352"
        let monitor = CodexSessionMonitor(rootURL: root)
        monitor.onEventReceived = { event in
            guard event.sessionId == targetSession else { return }
            if event.eventType == .userPromptSubmit {
                taskStarted.fulfill()
            }
            if event.eventType == .stop, event.reason == "interrupted" {
                interrupted.fulfill()
            }
        }
        monitor.start(bootstrapRecentFiles: false)
        defer { monitor.stop() }

        let targetFile = day.appendingPathComponent("rollout-2026-07-19-\(targetSession).jsonl")
        try appendExternally(
            [
                #"{"type":"session_meta","payload":{"id":"019cd686-3b91-78a1-9356-21b475548352","cwd":"/Users/test/project","source":"cli","originator":"codex_cli_rs"}}"#,
                #"{"type":"event_msg","payload":{"type":"task_started","turn_id":"turn-one"}}"#
            ],
            to: targetFile
        )
        await fulfillment(of: [taskStarted], timeout: 3)

        let busySession = "019cd686-3b91-78a1-9356-21b475548353"
        let busyFile = day.appendingPathComponent("rollout-2026-07-19-\(busySession).jsonl")
        let busyWriter = Process()
        busyWriter.executableURL = URL(fileURLWithPath: "/bin/sh")
        busyWriter.arguments = [
            "-c",
            "i=0; while [ $i -lt 50 ]; do printf '%s\\n' \"$2\" >> \"$1\"; i=$((i + 1)); sleep 0.05; done",
            "masko-busy-session-test",
            busyFile.path,
            #"{"type":"event_msg","payload":{"type":"token_count"}}"#
        ]
        try busyWriter.run()
        defer {
            if busyWriter.isRunning { busyWriter.terminate() }
            busyWriter.waitUntilExit()
        }

        try appendExternally(
            [#"{"type":"event_msg","payload":{"type":"turn_aborted","turn_id":"turn-one"}}"#],
            to: targetFile
        )
        await fulfillment(of: [interrupted], timeout: 1.5)
    }

    private func appendExternally(_ lines: [String], to file: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [
            "-c",
            "printf '%s\\n' \"$1\" >> \"$2\"",
            "masko-session-test",
            lines.joined(separator: "\n"),
            file.path
        ]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
    }
}
