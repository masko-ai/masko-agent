import GRDB
import XCTest
@testable import masko

final class AgentSessionTitlesTests: XCTestCase {
    private var home: URL!

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent("titles-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: home)
    }

    private var paths: AgentSessionTitles.Paths {
        AgentSessionTitles.Paths(home: home, claudeSessions: home.appendingPathComponent("claude"))
    }

    private func database(_ url: URL, _ sql: String) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let queue = try DatabaseQueue(path: url.path)
        try queue.write { try $0.execute(sql: sql) }
    }

    func testTheFirstMessageNamesTheSession() {
        XCTAssertEqual(AgentSessionTitles.title(fromPrompt: "\n  Run the shell command:   sleep 6.\nThen reply ok"),
                       "Run the shell command: sleep 6.")
        let long = String(repeating: "word ", count: 30)
        XCTAssertEqual(AgentSessionTitles.title(fromPrompt: long)?.count, 60)
        XCTAssertNil(AgentSessionTitles.title(fromPrompt: "  \n "))
    }

    func testOpenCodeTitleFromItsDatabase() throws {
        try database(paths.openCodeDatabase, """
            CREATE TABLE session (id TEXT PRIMARY KEY, title TEXT);
            INSERT INTO session VALUES ('ses_a', 'Two sequential sleep 6 commands'), ('ses_b', 'New session - 2026-11-27');
            """)
        XCTAssertEqual(AgentSessionTitles.agentTitle(source: .openCode, sessionId: "ses_a", hostSessionId: nil, paths: paths),
                       "Two sequential sleep 6 commands")
        // OpenCode's placeholder is no title.
        XCTAssertNil(AgentSessionTitles.agentTitle(source: .openCode, sessionId: "ses_b", hostSessionId: nil, paths: paths))
    }

    func testHermesTitleFromItsDatabase() throws {
        try database(paths.hermesDatabase, """
            CREATE TABLE sessions (id TEXT PRIMARY KEY, session_key TEXT, title TEXT);
            INSERT INTO sessions VALUES ('local-1', 'key-1', 'Create waving coffee app mascot');
            """)
        XCTAssertEqual(AgentSessionTitles.agentTitle(source: .hermes, sessionId: "local-1", hostSessionId: nil, paths: paths),
                       "Create waving coffee app mascot")
        XCTAssertEqual(AgentSessionTitles.agentTitle(source: .hermes, sessionId: "key-1", hostSessionId: nil, paths: paths),
                       "Create waving coffee app mascot")
    }

    func testCodexKeepsItsLastThreadName() throws {
        try FileManager.default.createDirectory(at: paths.codexIndex.deletingLastPathComponent(), withIntermediateDirectories: true)
        try """
            {"id":"t1","thread_name":"Create a mascot","updated_at":"2026-11-02T14:39:46Z"}
            {"id":"t2","thread_name":"Other thread","updated_at":"2026-11-02T14:40:00Z"}
            {"id":"t1","thread_name":"Create and animate coffee mascot","updated_at":"2026-11-03T09:00:00Z"}
            """.write(to: paths.codexIndex, atomically: true, encoding: .utf8)
        XCTAssertEqual(AgentSessionTitles.agentTitle(source: .codex, sessionId: "t1", hostSessionId: nil, paths: paths),
                       "Create and animate coffee mascot")
    }

    func testAgentsWithoutTitlesHaveNone() {
        XCTAssertNil(AgentSessionTitles.agentTitle(source: .kimiCode, sessionId: "k", hostSessionId: nil, paths: paths))
        XCTAssertNil(AgentSessionTitles.agentTitle(source: .openCode, sessionId: "missing", hostSessionId: nil, paths: paths))
    }
}

final class AgentEventPromptTests: XCTestCase {
    private func event(_ json: String) throws -> AgentEvent {
        try JSONDecoder().decode(AgentEvent.self, from: Data(json.utf8))
    }

    func testAPromptIsTextOrMessageParts() throws {
        XCTAssertEqual(try event(#"{"hook_event_name":"UserPromptSubmit","prompt":"Hello Ko"}"#).prompt, "Hello Ko")
        // Kimi Code sends its input as message parts.
        let kimi = try event(#"{"hook_event_name":"UserPromptSubmit","prompt":[{"type":"text","text":"Say hello to Ko"}],"session_title":"Greeting Ko"}"#)
        XCTAssertEqual(kimi.prompt, "Say hello to Ko")
        XCTAssertEqual(kimi.sessionTitle, "Greeting Ko")
    }
}
