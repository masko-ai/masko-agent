import XCTest
@testable import masko

final class AgentToolReactionTests: XCTestCase {
    func testAnMCPToolGivesTheToolThenTheServer() {
        XCTAssertEqual(AgentToolReaction.candidates(forToolName: "mcp__linear__create_issue"),
                       ["tool:linear.create_issue", "tool:linear"])
    }

    func testMaskoIsRecognisedByNameOrByItsTools() {
        XCTAssertEqual(AgentToolReaction.candidates(forToolName: "mcp__masko__generate_canvas").last, "tool:masko")
        XCTAssertEqual(AgentToolReaction.candidates(forToolName: "mcp__36120491-e357-4975-be9b-cd52ae1c12ca__generate_canvas"),
                       ["tool:masko.generate_canvas", "tool:masko"])
        // An unknown connector with a non-Masko tool keeps its id.
        XCTAssertEqual(AgentToolReaction.candidates(forToolName: "mcp__36120491-e357-4975-be9b-cd52ae1c12ca__search").last,
                       "tool:36120491-e357-4975-be9b-cd52ae1c12ca")
    }

    func testABuiltInToolIsItsName() {
        XCTAssertEqual(AgentToolReaction.candidates(forToolName: "Bash"), ["tool:bash"])
    }

    func testTheMostSpecificInputTheCanvasUsesWins() {
        let detail = AgentSessionActivity.Detail.tool(candidates: ["tool:linear.create_issue", "tool:linear"])
        XCTAssertEqual(detail.resolvedActionName { $0 == "action::tool:linear" }, "tool:linear")
        XCTAssertEqual(detail.resolvedActionName { _ in true }, "tool:linear.create_issue")
        XCTAssertNil(detail.resolvedActionName { _ in false })
    }

    func testReadingAndThinkingAreUnchanged() {
        XCTAssertEqual(AgentSessionActivity.Detail.reading.resolvedActionName { _ in false }, "reading")
        XCTAssertEqual(AgentSessionActivity.Detail.thinking.resolvedActionName { _ in false }, "thinking")
    }

    func testOpenCodeMCPToolsTakeTheCommonName() {
        XCTAssertEqual(OpenCodeEventMapper.mcpToolName("masko_get_job"), "mcp__masko__get_job")
        XCTAssertEqual(AgentToolReaction.candidates(forToolName: OpenCodeEventMapper.mcpToolName("masko_get_job")),
                       ["tool:masko.get_job", "tool:masko"])
        // OpenCode's own tools have no underscore and keep their name.
        XCTAssertEqual(OpenCodeEventMapper.mcpToolName("bash"), "bash")
        XCTAssertEqual(OpenCodeEventMapper.mcpToolName("mcp__linear__create_issue"), "mcp__linear__create_issue")
    }

    func testCursorMCPToolsWithoutAServer() {
        XCTAssertEqual(AgentToolReaction.candidates(forToolName: "MCP:generate_canvas"),
                       ["tool:masko.generate_canvas", "tool:masko"])
        XCTAssertEqual(AgentToolReaction.candidates(forToolName: "MCP:create_issue"),
                       ["tool:mcp.create_issue", "tool:mcp"])
    }

    func testEveryAgentsReadingToolsRead() {
        for name in ["Read", "Grep", "list", "read_file", "search_files"] as [String] {
            XCTAssertEqual(AgentEventLifecycleMapper.readingToolNames.contains(name.lowercased()), true, name)
        }
    }
}
