import XCTest
@testable import masko

final class ClaudeDesktopSessionTests: XCTestCase {
    func testTheLinkOpensThatConversation() {
        XCTAssertEqual(
            ClaudeDesktopSession.link(hostSessionId: "local_9d1e1308-6f49-4169-a886-0c2e8ac931e7")?.absoluteString,
            "claude://code/continue?session=local_9d1e1308-6f49-4169-a886-0c2e8ac931e7"
        )
        // Only the app's own ids make a link.
        XCTAssertNil(ClaudeDesktopSession.link(hostSessionId: "2a85bd36-64e5-4f9c-95ab-2c320a79b9cc"))
        XCTAssertNil(ClaudeDesktopSession.link(hostSessionId: "local_x&y=z"))
    }

    func testTheTitleComesFromTheAppsSessionFile() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("claude-sessions-\(UUID().uuidString)")
        let folder = root.appendingPathComponent("account/org")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let id = "local_\(UUID().uuidString.lowercased())"
        try #"{"sessionId":"\#(id)","title":"Masko agent architecture redesign"}"#
            .write(to: folder.appendingPathComponent("\(id).json"), atomically: true, encoding: .utf8)

        XCTAssertEqual(ClaudeDesktopSession.title(hostSessionId: id, root: root), "Masko agent architecture redesign")
        XCTAssertNil(ClaudeDesktopSession.title(hostSessionId: "local_missing", root: root))
    }

    func testAScanFindsEveryConversationAndRereadsOnlyChangedFiles() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("claude-sessions-\(UUID().uuidString)")
        let folder = root.appendingPathComponent("account/org")
        let other = root.appendingPathComponent("account/other-org")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        func write(_ text: String, _ name: String, in directory: URL) throws {
            try text.write(to: directory.appendingPathComponent(name), atomically: false, encoding: .utf8)
        }
        try write(#"{"sessionId":"local_a1","cliSessionId":"cli-1"}"#, "local_a1.json", in: folder)
        try write(#"{"sessionId":"local_b2","cliSessionId":"cli-2","title":"x"}"#, "local_b2.json", in: other)
        try write(#"{"sessionId":"not-local","cliSessionId":"cli-3"}"#, "local_c3.json", in: folder)
        try write(#"{"sessionId":"local_d4","cliSessionId":7}"#, "local_d4.json", in: folder)
        try write(#"{"sessionId":"local_e5","#, "local_e5.json", in: folder)
        try write(#"{"sessionId":"local_f6","cliSessionId":"cli-6"}"#, "deleted_f6.json", in: folder)
        try write(#"{"sessionId":"local_g7","cliSessionId":"cli-7"}"#, "local_g7.txt", in: folder)

        var cache: [String: ClaudeDesktopSession.ScannedFile] = [:]
        let found = ClaudeDesktopSession.sessionIds(in: root, reusing: &cache)
        XCTAssertEqual(
            Set(found.map { "\($0.cli)=\($0.host)=\($0.file.lastPathComponent)" }),
            ["cli-1=local_a1=local_a1.json", "cli-2=local_b2=local_b2.json"]
        )
        XCTAssertEqual(cache.count, 5, "every local_*.json file is remembered, with or without ids")

        // An unchanged file (same inode, size and time) is not read again.
        let first = folder.appendingPathComponent("local_a1.json")
        var before = stat()
        XCTAssertEqual(stat(first.path, &before), 0)
        let handle = try FileHandle(forWritingTo: first)
        try handle.write(contentsOf: Data(#"{"sessionId":"local_zz","cliSessionId":"cli-Z"}"#.utf8))
        try handle.close()
        var times = [before.st_atimespec, before.st_mtimespec]
        XCTAssertEqual(utimensat(AT_FDCWD, first.path, &times, 0), 0)
        XCTAssertEqual(
            ClaudeDesktopSession.sessionIds(in: root, reusing: &cache).map(\.cli).sorted(),
            ["cli-1", "cli-2"]
        )

        // A changed file is.
        try write(#"{"sessionId":"local_a1","cliSessionId":"cli-1b"}"#, "local_a1.json", in: folder)
        try FileManager.default.removeItem(at: other.appendingPathComponent("local_b2.json"))
        XCTAssertEqual(ClaudeDesktopSession.sessionIds(in: root, reusing: &cache).map(\.cli), ["cli-1b"])
        XCTAssertEqual(cache.count, 4)
    }

    func testAConversationInTheClaudeAppCanBeFocused() {
        var session = AgentSession(id: "s", projectDir: nil, projectName: "masko-core", status: .active,
                                   eventCount: 1, startedAt: Date(), lastEventAt: nil)
        XCTAssertFalse(ControlFocusSurface.canFocusSession(session))
        session.hostSessionId = "local_9d1e1308-6f49-4169-a886-0c2e8ac931e7"
        XCTAssertTrue(ControlFocusSurface.canFocusSession(session))
    }

    func testTheToastNamesTheConversation() {
        let input = AgentLifecycleInput(kind: .completed, sessionId: "s", source: "claude-code",
                                        projectName: "masko-core", title: "Masko agent architecture redesign")
        XCTAssertEqual(AgentLifecycleResolver.resolve(input).notificationToast?.title, "Masko agent architecture redesign")
    }
}
