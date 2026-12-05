import XCTest
@testable import masko

/// JSON-RPC handling of the local Masko MCP: what each method answers,
/// notifications, and malformed messages.
@MainActor
final class MaskoMCPRouterTests: XCTestCase {
    private var host: FakeMaskoMCPHost!
    private var router: MaskoMCPRouter!

    override func setUp() async throws {
        host = FakeMaskoMCPHost()
        router = MaskoMCPRouter(toolbox: MaskoMCPToolbox(host: host), serverVersion: "9.9.9")
    }

    private func send(_ data: Data, clientName: String? = nil) async -> [String: Any] {
        MCPJSON.reply(await router.handle(data, clientName: clientName))
    }

    func testInitializeAnswersTheRequestedVersionAndTheInstructions() async throws {
        let reply = await send(MCPJSON.request(method: "initialize", params: [
            "protocolVersion": "2025-03-26",
            "clientInfo": ["name": "claude-code", "version": "2"],
            "capabilities": [:],
        ]))
        XCTAssertEqual(reply["jsonrpc"] as? String, "2.0")
        XCTAssertEqual(reply["id"] as? Int, 1)
        let result = try XCTUnwrap(reply["result"] as? [String: Any])
        XCTAssertEqual(result["protocolVersion"] as? String, "2025-03-26")
        let info = try XCTUnwrap(result["serverInfo"] as? [String: Any])
        XCTAssertEqual(info["name"] as? String, "masko-agent")
        XCTAssertEqual(info["version"] as? String, "9.9.9")
        XCTAssertNotNil((result["capabilities"] as? [String: Any])?["tools"])
        let instructions = try XCTUnwrap(result["instructions"] as? String)
        // A short router; the details are in the guides, read on demand.
        XCTAssertLessThan(instructions.count, 800)
        XCTAssertTrue(instructions.contains("read_guide"))
        for topic in ["show", "talk", "mascots", "tools"] {
            XCTAssertTrue(instructions.contains(topic), topic)
        }
    }

    func testEveryTopicHasAGuideAndDescriptionsStayShort() async throws {
        XCTAssertEqual(Set(MaskoMCPGuides.topics.keys), ["show", "talk", "mascots", "tools"])
        XCTAssertTrue(MaskoMCPGuides.mascots.contains("mcp.masko.ai"))
        XCTAssertTrue(MaskoMCPGuides.show.contains("find_on_screen"))
        // The tools guide gives an agent the three input forms and the way to add one.
        for part in ["action::tool:<server>.<tool>", "action::tool:<server>", "action::tool:<tool>", "tool_animations", "release_canvas", "add_mascot"] {
            XCTAssertTrue(MaskoMCPGuides.tools.contains(part), part)
        }
        let names = MaskoMCPToolbox.tools.map(\.name)
        for tool in MaskoMCPToolbox.tools {
            XCTAssertLessThanOrEqual(tool.description.count, 200, tool.name)
            // A description names no other tool; the one it may name is its guide.
            for other in names where other != tool.name && other != "read_guide" {
                let named = tool.description.range(of: "\\b\(other)\\b", options: .regularExpression) != nil
                XCTAssertFalse(named, "\(tool.name) names \(other)")
            }
        }
        let guide = await send(MCPJSON.request(method: "tools/call", params: ["name": "read_guide", "arguments": ["topic": "show"]]))
        let text = try XCTUnwrap(((guide["result"] as? [String: Any])?["content"] as? [[String: Any]])?.first?["text"] as? String)
        XCTAssertTrue(text.contains("Showing things on screen"))
    }

    func testInitializeWithAnUnknownVersionGetsTheNewest() async throws {
        let reply = await send(MCPJSON.request(method: "initialize", params: ["protocolVersion": "1999-01-01"]))
        let result = try XCTUnwrap(reply["result"] as? [String: Any])
        XCTAssertEqual(result["protocolVersion"] as? String, MaskoMCPRouter.supportedProtocolVersions.first)
    }

    func testPingAnswersAnEmptyResultWithTheStringId() async throws {
        let reply = await send(MCPJSON.request(id: "abc", method: "ping"))
        XCTAssertEqual(reply["id"] as? String, "abc")
        XCTAssertEqual((reply["result"] as? [String: Any])?.count, 0)
    }

    func testToolsListHasEveryToolWithAnObjectSchema() async throws {
        let reply = await send(MCPJSON.request(method: "tools/list"))
        let tools = try XCTUnwrap((reply["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        XCTAssertEqual(tools.compactMap { $0["name"] as? String }, [
            "read_guide", "get_status", "get_diagnostics", "list_mascots", "use_mascot", "remove_mascot", "add_mascot",
            "show_mascot", "hide_mascot", "say", "set_bubble_style", "ask", "play", "move_to", "find_on_screen", "debug_motion",
            "pair_remote_agent", "list_remote_agents", "unpair_remote_agent", "list_agents", "connect_agent", "disconnect_agent",
        ])
        for tool in tools {
            let schema = try XCTUnwrap(tool["inputSchema"] as? [String: Any])
            XCTAssertEqual(schema["type"] as? String, "object")
            let description = try XCTUnwrap(tool["description"] as? String)
            XCTAssertFalse(description.isEmpty)
            XCTAssertLessThan(description.count, 400)
            for required in schema["required"] as? [String] ?? [] {
                XCTAssertNotNil((schema["properties"] as? [String: Any])?[required], "\(tool["name"] ?? "")")
            }
        }
    }

    func testNotificationsAreAcceptedWithNoBody() async {
        let notification = try! JSONSerialization.data(withJSONObject: [
            "jsonrpc": "2.0", "method": "notifications/initialized",
        ])
        let reply = await router.handle(notification)
        XCTAssertEqual(reply, .accepted)
    }

    func testUnknownMethodIsMethodNotFound() async {
        let reply = await send(MCPJSON.request(method: "resources/list"))
        XCTAssertEqual((reply["error"] as? [String: Any])?["code"] as? Int, -32601)
    }

    func testNonJSONIsAParseError() async {
        let reply = await send(Data("not json".utf8))
        XCTAssertEqual((reply["error"] as? [String: Any])?["code"] as? Int, -32700)
        XCTAssertTrue(reply["id"] is NSNull)
    }

    func testABatchIsRefused() async {
        let batch = try! JSONSerialization.data(withJSONObject: [["jsonrpc": "2.0", "id": 1, "method": "ping"]])
        let reply = await send(batch)
        XCTAssertEqual((reply["error"] as? [String: Any])?["code"] as? Int, -32600)
    }

    func testAMessageWithoutJSONRPCVersionIsInvalid() async {
        let message = try! JSONSerialization.data(withJSONObject: ["id": 3, "method": "ping"])
        let reply = await send(message)
        XCTAssertEqual((reply["error"] as? [String: Any])?["code"] as? Int, -32600)
        XCTAssertEqual(reply["id"] as? Int, 3)
    }

    func testUnknownToolIsInvalidParams() async {
        let reply = await send(MCPJSON.request(method: "tools/call", params: ["name": "launch_rockets"]))
        XCTAssertEqual((reply["error"] as? [String: Any])?["code"] as? Int, -32602)
    }

    func testToolsCallReturnsTheToolResultAndPassesTheClientName() async throws {
        host.askResult = .answered("Ship it")
        let reply = await send(
            MCPJSON.request(method: "tools/call", params: ["name": "ask", "arguments": ["question": "Ship?"]]),
            clientName: "Claude Code"
        )
        let result = try XCTUnwrap(reply["result"] as? [String: Any])
        XCTAssertEqual(result["isError"] as? Bool, false)
        let content = try XCTUnwrap(result["content"] as? [[String: Any]])
        XCTAssertEqual(content.first?["type"] as? String, "text")
        XCTAssertEqual(content.first?["text"] as? String, "Ship it")
        XCTAssertEqual(host.asked.first?.askedBy, "Claude Code")
    }

    func testRemoteAgentsCanBeListedAndUnpaired() async throws {
        host.remoteLinks = [RemoteAgentLink(id: "link-1", label: "Hermes on box", lastUsedAt: nil)]
        func call(_ name: String, _ arguments: [String: Any] = [:]) async throws -> (text: String, isError: Bool) {
            let reply = await send(MCPJSON.request(method: "tools/call", params: ["name": name, "arguments": arguments]))
            let result = try XCTUnwrap(reply["result"] as? [String: Any])
            let text = try XCTUnwrap((result["content"] as? [[String: Any]])?.first?["text"] as? String)
            return (text, result["isError"] as? Bool ?? false)
        }
        let listed = try await call("list_remote_agents")
        XCTAssertTrue(listed.text.contains("Hermes on box (id link-1)"))
        let unpaired = try await call("unpair_remote_agent", ["id": "link-1"])
        XCTAssertFalse(unpaired.isError)
        XCTAssertEqual(host.remoteLinks, [])
        let again = try await call("unpair_remote_agent", ["id": "link-1"])
        XCTAssertTrue(again.isError)
        let empty = try await call("list_remote_agents")
        XCTAssertEqual(empty.text, "No remote agent is paired with this Mac.")
    }
}
