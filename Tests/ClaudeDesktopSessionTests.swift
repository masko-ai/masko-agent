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
