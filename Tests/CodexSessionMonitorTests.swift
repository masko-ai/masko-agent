import Foundation
import XCTest
@testable import masko

@MainActor
final class CodexSessionMonitorTests: XCTestCase {

    func testStartBootstrapsRecentExistingFile() async throws {
        let root = try makeTempSessionsRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let sessionId = "019cd686-3b91-78a1-9356-21b475548352"
        let fileURL = root
            .appendingPathComponent("2026")
            .appendingPathComponent("03")
            .appendingPathComponent("14")
            .appendingPathComponent("rollout-2026-03-14T01-24-49-\(sessionId).jsonl")
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try writeLines([
            #"{"type":"session_meta","payload":{"id":"019cd686-3b91-78a1-9356-21b475548352","cwd":"/Users/test/project","source":"cli","originator":"codex_cli_rs"}}"#,
            #"{"type":"event_msg","payload":{"type":"task_started","turn_id":"turn_bootstrap"}}"#,
        ], to: fileURL)

        let watcher = ManualSessionFileWatcher()
        let monitor = CodexSessionMonitor(
            rootURL: root,
            bootstrapRecentWindow: 3_600,
            watcherFactory: { _ in watcher }
        )
        var events: [AgentEvent] = []
        monitor.onEventReceived = { events.append($0) }

        monitor.start()
        defer { monitor.stop() }
        await watcher.startup()

        // The startup bootstrap replays from the last active record of the
        // open turn, so the turn start is shown without replaying the
        // session_meta line before it.
        XCTAssertEqual(events.map(\.hookEventName), [
            HookEventType.userPromptSubmit.rawValue,
        ])
    }

    func testStartDoesNotBootstrapHistoricalPermissionRequests() async throws {
        let root = try makeTempSessionsRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let sessionId = "019cd686-3b91-78a1-9356-21b475548352"
        let fileURL = root
            .appendingPathComponent("2026")
            .appendingPathComponent("03")
            .appendingPathComponent("14")
            .appendingPathComponent("rollout-2026-03-14T01-24-49-\(sessionId).jsonl")
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try writeLines([
            #"{"type":"session_meta","payload":{"id":"019cd686-3b91-78a1-9356-21b475548352","cwd":"/Users/test/project","source":"cli","originator":"codex_cli_rs"}}"#,
            #"{"type":"response_item","payload":{"type":"function_call","name":"exec_command","call_id":"call_permission","arguments":"{\"cmd\":\"git push\",\"sandbox_permissions\":\"require_escalated\",\"justification\":\"Need network\"}"}}"#,
        ], to: fileURL)

        let watcher = ManualSessionFileWatcher()
        let monitor = CodexSessionMonitor(
            rootURL: root,
            bootstrapRecentWindow: 3_600,
            watcherFactory: { _ in watcher }
        )
        var events: [AgentEvent] = []
        monitor.onEventReceived = { events.append($0) }

        monitor.start()
        defer { monitor.stop() }
        await watcher.startup()

        XCTAssertFalse(events.contains { $0.eventType == .permissionRequest })
    }

    func testStartDoesNotBootstrapHistoricalToolActivity() async throws {
        let root = try makeTempSessionsRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let sessionId = "019cd686-3b91-78a1-9356-21b475548352"
        let fileURL = root
            .appendingPathComponent("2026")
            .appendingPathComponent("03")
            .appendingPathComponent("14")
            .appendingPathComponent("rollout-2026-03-14T01-24-49-\(sessionId).jsonl")
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try writeLines([
            #"{"type":"session_meta","payload":{"id":"019cd686-3b91-78a1-9356-21b475548352","cwd":"/Users/test/project","source":"cli","originator":"codex_cli_rs"}}"#,
            #"{"type":"event_msg","payload":{"type":"task_started","turn_id":"turn_bootstrap"}}"#,
            #"{"type":"response_item","payload":{"type":"function_call","name":"exec_command","call_id":"call_1","arguments":"{\"cmd\":\"pwd\"}"}}"#,
            #"{"type":"response_item","payload":{"type":"function_call_output","call_id":"call_1","status":"completed","output":"{\"exit_code\":0}"}}"#,
            #"{"type":"response_item","payload":{"type":"function_call_output","call_id":"call_2","status":"failed","output":"Exit code: 1\nOutput:\nfailed"}}"#,
        ], to: fileURL)

        let watcher = ManualSessionFileWatcher()
        let monitor = CodexSessionMonitor(
            rootURL: root,
            bootstrapRecentWindow: 3_600,
            watcherFactory: { _ in watcher }
        )
        var events: [AgentEvent] = []
        monitor.onEventReceived = { events.append($0) }

        monitor.start()
        defer { monitor.stop() }
        await watcher.startup()

        // Tool records of the open turn are transient on bootstrap: none of
        // them is replayed as live activity.
        XCTAssertFalse(events.contains { $0.eventType == .preToolUse })
        XCTAssertFalse(events.contains { $0.eventType == .postToolUse })
        XCTAssertFalse(events.contains { $0.eventType == .postToolUseFailure })
    }

    func testStartDoesNotReplayCompletedRecentFileOnBootstrap() async throws {
        let root = try makeTempSessionsRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let sessionId = "019cd686-3b91-78a1-9356-21b475548352"
        let fileURL = root
            .appendingPathComponent("2026")
            .appendingPathComponent("03")
            .appendingPathComponent("14")
            .appendingPathComponent("rollout-2026-03-14T01-24-49-\(sessionId).jsonl")
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try writeLines([
            #"{"type":"session_meta","payload":{"id":"019cd686-3b91-78a1-9356-21b475548352","cwd":"/Users/test/project","source":"cli","originator":"codex_cli_rs"}}"#,
            #"{"type":"event_msg","payload":{"type":"task_started","turn_id":"turn_finished"}}"#,
            #"{"type":"event_msg","payload":{"type":"task_complete","turn_id":"turn_finished","last_agent_message":"Done"}}"#,
        ], to: fileURL)

        let watcher = ManualSessionFileWatcher()
        let monitor = CodexSessionMonitor(
            rootURL: root,
            bootstrapRecentWindow: 3_600,
            watcherFactory: { _ in watcher }
        )
        var events: [AgentEvent] = []
        monitor.onEventReceived = { events.append($0) }

        monitor.start()
        defer { monitor.stop() }
        await watcher.startup()

        XCTAssertTrue(events.isEmpty)
    }

    func testStartBootstrapsOnlyActivityAfterLastCompletedTurn() async throws {
        let root = try makeTempSessionsRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let sessionId = "019cd686-3b91-78a1-9356-21b475548352"
        let fileURL = root
            .appendingPathComponent("2026")
            .appendingPathComponent("03")
            .appendingPathComponent("14")
            .appendingPathComponent("rollout-2026-03-14T01-24-49-\(sessionId).jsonl")
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try writeLines([
            #"{"type":"session_meta","payload":{"id":"019cd686-3b91-78a1-9356-21b475548352","cwd":"/Users/test/project","source":"cli","originator":"codex_cli_rs"}}"#,
            #"{"type":"event_msg","payload":{"type":"task_started","turn_id":"turn_finished"}}"#,
            #"{"type":"event_msg","payload":{"type":"task_complete","turn_id":"turn_finished","last_agent_message":"Done"}}"#,
            #"{"type":"event_msg","payload":{"type":"task_started","turn_id":"turn_active"}}"#,
        ], to: fileURL)

        let watcher = ManualSessionFileWatcher()
        let monitor = CodexSessionMonitor(
            rootURL: root,
            bootstrapRecentWindow: 3_600,
            watcherFactory: { _ in watcher }
        )
        var events: [AgentEvent] = []
        monitor.onEventReceived = { events.append($0) }

        monitor.start()
        defer { monitor.stop() }
        await watcher.startup()

        XCTAssertEqual(events.map(\.hookEventName), [
            HookEventType.userPromptSubmit.rawValue,
        ])
        XCTAssertEqual(events.first?.taskId, "turn_active")
        XCTAssertEqual(events.first?.source, "codex-cli")
    }

    func testStartSkipsOldExistingFileBootstrap() async throws {
        let root = try makeTempSessionsRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let sessionId = "019cd686-3b91-78a1-9356-21b475548352"
        let fileURL = root
            .appendingPathComponent("2026")
            .appendingPathComponent("03")
            .appendingPathComponent("14")
            .appendingPathComponent("rollout-2026-03-14T01-24-49-\(sessionId).jsonl")
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try writeLines([
            #"{"type":"session_meta","payload":{"id":"019cd686-3b91-78a1-9356-21b475548352","cwd":"/Users/test/project","source":"cli","originator":"codex_cli_rs"}}"#,
            #"{"type":"event_msg","payload":{"type":"task_started","turn_id":"turn_bootstrap"}}"#,
        ], to: fileURL)
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-7_200)],
            ofItemAtPath: fileURL.path
        )

        let watcher = ManualSessionFileWatcher()
        let monitor = CodexSessionMonitor(
            rootURL: root,
            bootstrapRecentWindow: 60,
            watcherFactory: { _ in watcher }
        )
        var events: [AgentEvent] = []
        monitor.onEventReceived = { events.append($0) }

        monitor.start()
        defer { monitor.stop() }
        await watcher.startup()

        XCTAssertTrue(events.isEmpty)
    }

    func testPollDiscoversFreshFileInsideStaleDateDirectory() async throws {
        let root = try makeTempSessionsRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let sessionId = "019cd686-3b91-78a1-9356-21b475548352"
        let dayDir = root
            .appendingPathComponent("2026")
            .appendingPathComponent("03")
            .appendingPathComponent("14")
        let fileURL = dayDir
            .appendingPathComponent("rollout-2026-03-14T01-24-49-\(sessionId).jsonl")
        let watcher = ManualSessionFileWatcher()
        let monitor = CodexSessionMonitor(
            rootURL: root,
            bootstrapRecentWindow: 60,
            watcherFactory: { _ in watcher }
        )
        var events: [AgentEvent] = []
        monitor.onEventReceived = { events.append($0) }
        monitor.start()
        defer { monitor.stop() }
        await watcher.startup()

        try FileManager.default.createDirectory(
            at: dayDir,
            withIntermediateDirectories: true
        )
        try writeLines([
            #"{"type":"session_meta","payload":{"id":"019cd686-3b91-78a1-9356-21b475548352","cwd":"/Users/test/project","source":"cli","originator":"codex_cli_rs"}}"#,
            #"{"type":"event_msg","payload":{"type":"task_started","turn_id":"turn_live"}}"#,
        ], to: fileURL)
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-7_200)],
            ofItemAtPath: dayDir.path
        )
        try FileManager.default.setAttributes(
            [.modificationDate: Date()],
            ofItemAtPath: fileURL.path
        )

        await watcher.poll()

        XCTAssertEqual(events.map(\.hookEventName), [
            HookEventType.sessionStart.rawValue,
            HookEventType.userPromptSubmit.rawValue,
        ])
    }

    func testStartPreservesExistingSessionMetaContextForFutureAppends() async throws {
        let root = try makeTempSessionsRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let sessionId = "019cd686-3b91-78a1-9356-21b475548352"
        let fileURL = root
            .appendingPathComponent("2026")
            .appendingPathComponent("03")
            .appendingPathComponent("14")
            .appendingPathComponent("rollout-2026-03-14T01-24-49-\(sessionId).jsonl")
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try writeLines([
            #"{"type":"session_meta","payload":{"id":"019cd686-3b91-78a1-9356-21b475548352","cwd":"/Users/test/project","source":"vscode","originator":"Codex Desktop"}}"#,
        ], to: fileURL)

        let watcher = ManualSessionFileWatcher()
        let monitor = CodexSessionMonitor(
            rootURL: root,
            bootstrapRecentWindow: 0,
            watcherFactory: { _ in watcher }
        )
        var events: [AgentEvent] = []
        monitor.onEventReceived = { events.append($0) }

        monitor.start()
        defer { monitor.stop() }
        await watcher.startup()
        XCTAssertTrue(events.isEmpty)

        try appendLine(#"{"type":"event_msg","payload":{"type":"task_started","turn_id":"turn_meta"}}"#, to: fileURL)
        await watcher.poll()

        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events[0].hookEventName, HookEventType.userPromptSubmit.rawValue)
        XCTAssertEqual(events[0].source, "codex-desktop")
        XCTAssertEqual(events[0].cwd, "/Users/test/project")
    }

    func testStartCanDisableBootstrapForRecentFiles() async throws {
        let root = try makeTempSessionsRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let sessionId = "019cd686-3b91-78a1-9356-21b475548352"
        let fileURL = root
            .appendingPathComponent("2026")
            .appendingPathComponent("03")
            .appendingPathComponent("14")
            .appendingPathComponent("rollout-2026-03-14T01-24-49-\(sessionId).jsonl")
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try writeLines([
            #"{"type":"session_meta","payload":{"id":"019cd686-3b91-78a1-9356-21b475548352","cwd":"/Users/test/project","source":"cli","originator":"codex_cli_rs"}}"#,
            #"{"type":"event_msg","payload":{"type":"task_started","turn_id":"turn_recent"}}"#,
        ], to: fileURL)

        let watcher = ManualSessionFileWatcher()
        let monitor = CodexSessionMonitor(
            rootURL: root,
            bootstrapRecentWindow: 3_600,
            watcherFactory: { _ in watcher }
        )
        var events: [AgentEvent] = []
        monitor.onEventReceived = { events.append($0) }

        monitor.start(bootstrapRecentFiles: false)
        defer { monitor.stop() }
        await watcher.startup()

        XCTAssertTrue(events.isEmpty)
    }

    func testMonitorParsesNewSessionFile() async throws {
        let root = try makeTempSessionsRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let sessionId = "019cd686-3b91-78a1-9356-21b475548352"
        let fileURL = root
            .appendingPathComponent("2026")
            .appendingPathComponent("03")
            .appendingPathComponent("14")
            .appendingPathComponent("rollout-2026-03-14T01-24-49-\(sessionId).jsonl")
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        let watcher = ManualSessionFileWatcher()
        let monitor = CodexSessionMonitor(rootURL: root, watcherFactory: { _ in watcher })
        var events: [AgentEvent] = []
        monitor.onEventReceived = { events.append($0) }
        // Started before the file exists, so the file is read from its start.
        monitor.start()
        defer { monitor.stop() }
        await watcher.startup()

        let lines = [
            #"{"type":"session_meta","payload":{"id":"019cd686-3b91-78a1-9356-21b475548352","cwd":"/Users/test/project","source":"cli","originator":"codex_cli_rs"}}"#,
            #"{"type":"event_msg","payload":{"type":"task_started","turn_id":"turn_1"}}"#,
            #"{"type":"response_item","payload":{"type":"function_call","name":"exec_command","call_id":"call_1","arguments":"{\"cmd\":\"pwd\"}"}}"#,
            #"{"type":"response_item","payload":{"type":"function_call_output","call_id":"call_1","status":"completed","output":"{\"exit_code\":0}"}}"#,
            #"{"type":"event_msg","payload":{"type":"task_complete","turn_id":"turn_1","last_agent_message":"Done"}}"#,
        ]
        try writeLines(lines, to: fileURL)

        await watcher.poll()

        XCTAssertEqual(events.map(\.hookEventName), [
            HookEventType.sessionStart.rawValue,
            HookEventType.userPromptSubmit.rawValue,
            HookEventType.preToolUse.rawValue,
            HookEventType.postToolUse.rawValue,
            HookEventType.stop.rawValue,
            HookEventType.taskCompleted.rawValue,
        ])
        XCTAssertEqual(events.first?.source, "codex-cli")
        XCTAssertEqual(events[4].lastAssistantMessage, "Done")
    }

    func testMonitorOnlyEmitsAppendedLines() async throws {
        let root = try makeTempSessionsRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let sessionId = "019cd686-3b91-78a1-9356-21b475548352"
        let fileURL = root
            .appendingPathComponent("2026")
            .appendingPathComponent("03")
            .appendingPathComponent("14")
            .appendingPathComponent("rollout-2026-03-14T01-24-49-\(sessionId).jsonl")
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        let watcher = ManualSessionFileWatcher()
        let monitor = CodexSessionMonitor(rootURL: root, watcherFactory: { _ in watcher })
        var events: [AgentEvent] = []
        monitor.onEventReceived = { events.append($0) }
        // Started before the file exists, so the file is read from its start.
        monitor.start()
        defer { monitor.stop() }
        await watcher.startup()

        try writeLines([
            #"{"type":"session_meta","payload":{"id":"019cd686-3b91-78a1-9356-21b475548352","cwd":"/Users/test/project","source":"cli","originator":"codex_cli_rs"}}"#,
            #"{"type":"event_msg","payload":{"type":"task_started","turn_id":"turn_1"}}"#,
        ], to: fileURL)

        await watcher.poll()
        XCTAssertEqual(events.count, 2)

        try appendLine(#"{"type":"event_msg","payload":{"type":"task_complete","turn_id":"turn_1","last_agent_message":"Done"}}"#, to: fileURL)
        await watcher.poll()

        XCTAssertEqual(events.count, 4)
        XCTAssertEqual(events[2].hookEventName, HookEventType.stop.rawValue)
        XCTAssertEqual(events[3].hookEventName, HookEventType.taskCompleted.rawValue)
    }

    func testMonitorMapsCompactedRecordToPostCompact() async throws {
        let root = try makeTempSessionsRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let sessionId = "019cd686-3b91-78a1-9356-21b475548352"
        let fileURL = root
            .appendingPathComponent("2026")
            .appendingPathComponent("03")
            .appendingPathComponent("14")
            .appendingPathComponent("rollout-2026-03-14T01-24-49-\(sessionId).jsonl")
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        let watcher = ManualSessionFileWatcher()
        let monitor = CodexSessionMonitor(rootURL: root, watcherFactory: { _ in watcher })
        var events: [AgentEvent] = []
        monitor.onEventReceived = { events.append($0) }
        // Started before the file exists, so the file is read from its start.
        monitor.start()
        defer { monitor.stop() }
        await watcher.startup()

        try writeLines([
            #"{"type":"session_meta","payload":{"id":"019cd686-3b91-78a1-9356-21b475548352","cwd":"/Users/test/project","source":"cli","originator":"codex_cli_rs"}}"#,
            #"{"type":"compacted","payload":{"message":"context compacted"}}"#,
        ], to: fileURL)

        await watcher.poll()

        XCTAssertEqual(events.map(\.hookEventName), [
            HookEventType.sessionStart.rawValue,
            HookEventType.postCompact.rawValue,
        ])
        XCTAssertEqual(events.last?.reason, "context_compacted")
    }

    func testPollReadsNewFilesCreatedAfterLaunch() async throws {
        let root = try makeTempSessionsRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let sessionId = "019cd686-3b91-78a1-9356-21b475548352"
        let fileURL = root
            .appendingPathComponent("2026")
            .appendingPathComponent("03")
            .appendingPathComponent("14")
            .appendingPathComponent("rollout-2026-03-14T01-24-49-\(sessionId).jsonl")

        let watcher = ManualSessionFileWatcher()
        let monitor = CodexSessionMonitor(
            rootURL: root,
            bootstrapRecentWindow: 0,
            watcherFactory: { _ in watcher }
        )
        var events: [AgentEvent] = []
        monitor.onEventReceived = { events.append($0) }

        monitor.start(bootstrapRecentFiles: false)
        defer { monitor.stop() }
        await watcher.startup()

        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try writeLines([
            #"{"type":"session_meta","payload":{"id":"019cd686-3b91-78a1-9356-21b475548352","cwd":"/Users/test/project","source":"cli","originator":"codex_cli_rs"}}"#,
            #"{"type":"event_msg","payload":{"type":"task_started","turn_id":"turn_live"}}"#,
        ], to: fileURL)

        await watcher.poll()

        XCTAssertEqual(events.map(\.hookEventName), [
            HookEventType.sessionStart.rawValue,
            HookEventType.userPromptSubmit.rawValue,
        ])
        XCTAssertEqual(events.first?.source, "codex-cli")
    }

    func testPollDoesNotReplayStaleFileDiscoveredAfterLaunch() async throws {
        let root = try makeTempSessionsRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let sessionId = "019cd686-3b91-78a1-9356-21b475548352"
        let fileURL = root
            .appendingPathComponent("2026")
            .appendingPathComponent("03")
            .appendingPathComponent("14")
            .appendingPathComponent("rollout-2026-03-14T01-24-49-\(sessionId).jsonl")

        let watcher = ManualSessionFileWatcher()
        let monitor = CodexSessionMonitor(
            rootURL: root,
            bootstrapRecentWindow: 3_600,
            watcherFactory: { _ in watcher }
        )
        var events: [AgentEvent] = []
        monitor.onEventReceived = { events.append($0) }

        monitor.start(bootstrapRecentFiles: false)
        defer { monitor.stop() }
        await watcher.startup()

        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try writeLines([
            #"{"type":"session_meta","payload":{"id":"019cd686-3b91-78a1-9356-21b475548352","cwd":"/Users/test/project","source":"cli","originator":"codex_cli_rs"}}"#,
            #"{"type":"response_item","payload":{"type":"function_call","name":"exec_command","call_id":"call_stale_permission","arguments":"{\"cmd\":\"./scripts/run-local-app.sh\",\"sandbox_permissions\":\"require_escalated\",\"justification\":\"Do you want to rebuild and relaunch?\"}"}}"#,
        ], to: fileURL)
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-120)],
            ofItemAtPath: fileURL.path
        )

        await watcher.poll()

        XCTAssertTrue(
            events.isEmpty,
            "A file older than the monitor start time can appear during discovery, but its historical permission requests must not be replayed."
        )
    }

    func testPollDoesNotReplayOldSessionFileTouchedAfterLaunch() async throws {
        let root = try makeTempSessionsRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let sessionId = "019cd686-3b91-78a1-9356-21b475548352"
        let fileURL = root
            .appendingPathComponent("2026")
            .appendingPathComponent("03")
            .appendingPathComponent("14")
            .appendingPathComponent("rollout-2026-03-14T01-24-49-\(sessionId).jsonl")

        let watcher = ManualSessionFileWatcher()
        let monitor = CodexSessionMonitor(
            rootURL: root,
            bootstrapRecentWindow: 3_600,
            watcherFactory: { _ in watcher }
        )
        var events: [AgentEvent] = []
        monitor.onEventReceived = { events.append($0) }

        monitor.start(bootstrapRecentFiles: false)
        defer { monitor.stop() }
        await watcher.startup()

        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try writeLines([
            #"{"type":"session_meta","payload":{"id":"019cd686-3b91-78a1-9356-21b475548352","cwd":"/Users/test/project","source":"cli","originator":"codex_cli_rs"}}"#,
            #"{"type":"response_item","payload":{"type":"function_call","name":"exec_command","call_id":"call_touched_permission","arguments":"{\"cmd\":\"./scripts/run-local-app.sh\",\"sandbox_permissions\":\"require_escalated\",\"justification\":\"Do you want to rebuild and relaunch?\"}"}}"#,
        ], to: fileURL)
        try FileManager.default.setAttributes(
            [
                .creationDate: Date().addingTimeInterval(-120),
                .modificationDate: Date(),
            ],
            ofItemAtPath: fileURL.path
        )

        await watcher.poll()

        XCTAssertTrue(
            events.isEmpty,
            "A historical Codex session file can be touched after Masko starts; creation time must keep it from replaying old approvals."
        )
    }

    private func makeTempSessionsRoot() throws -> URL {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("masko-codex-tests-\(UUID().uuidString)")
            .appendingPathComponent("sessions")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func writeLines(_ lines: [String], to fileURL: URL) throws {
        let content = lines.joined(separator: "\n") + "\n"
        try content.write(to: fileURL, atomically: true, encoding: .utf8)
    }

    private func appendLine(_ line: String, to fileURL: URL) throws {
        guard let data = (line + "\n").data(using: .utf8) else { return }
        let handle = try FileHandle(forWritingTo: fileURL)
        handle.seekToEndOfFile()
        handle.write(data)
        handle.closeFile()
    }
}
