import XCTest
import MCPBridgeCore

/// The stdio bridge's framing, config reading and its own answers when
/// Masko Agent cannot answer.
final class MCPBridgeCoreTests: XCTestCase {
    private func object(_ data: Data?) -> [String: Any] {
        data.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] } ?? [:]
    }

    // MARK: - Framing

    func testTakesCompleteLinesAndKeepsThePartialOne() {
        var buffer = Data("{\"a\":1}\n\r\n  {\"b\":2}\r\n{\"c\":".utf8)
        let messages = MCPBridgeCore.takeMessages(from: &buffer)
        XCTAssertEqual(messages.map { String(decoding: $0, as: UTF8.self) }, ["{\"a\":1}", "{\"b\":2}"])
        XCTAssertEqual(String(decoding: buffer, as: UTF8.self), "{\"c\":")
        buffer.append(Data("3}\n".utf8))
        XCTAssertEqual(MCPBridgeCore.takeMessages(from: &buffer).map { String(decoding: $0, as: UTF8.self) }, ["{\"c\":3}"])
        XCTAssertTrue(buffer.isEmpty)
    }

    func testOutputIsOneLine() {
        XCTAssertEqual(String(decoding: MCPBridgeCore.outputLine(Data("{\"a\":1}\n\n".utf8)), as: UTF8.self), "{\"a\":1}\n")
        let pretty = Data("{\n  \"a\" : \"x\"\n}".utf8)
        let line = MCPBridgeCore.outputLine(pretty)
        XCTAssertEqual(line.filter { $0 == 0x0A }.count, 1)
        XCTAssertEqual(line.last, 0x0A)
        XCTAssertEqual(object(line.dropLast())["a"] as? String, "x")
    }

    // MARK: - Config

    func testReadsThePortAndRefusesJunk() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mcp-bridge-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("port").path
        XCTAssertNil(MCPBridgeCore.readPort(atPath: path))
        try "46833\n".write(toFile: path, atomically: true, encoding: .utf8)
        XCTAssertEqual(MCPBridgeCore.readPort(atPath: path), 46833)
        try "0".write(toFile: path, atomically: true, encoding: .utf8)
        XCTAssertNil(MCPBridgeCore.readPort(atPath: path))
        XCTAssertEqual(MCPBridgeCore.portFilePath(home: "/Users/x"), "/Users/x/.masko-agent/port")
        XCTAssertEqual(MCPBridgeCore.tokenFilePath(home: "/Users/x"), "/Users/x/.masko-agent/http-api-token")
    }

    func testReadsTheTokenFromTheEnvironmentThenTheFile() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mcp-bridge-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("http-api-token").path
        try "file_Token-1\n".write(toFile: path, atomically: true, encoding: .utf8)
        XCTAssertEqual(MCPBridgeCore.readToken(environment: [:], atPath: path), "file_Token-1")
        XCTAssertEqual(MCPBridgeCore.readToken(environment: ["MASKO_AGENT_API_TOKEN": "env_1"], atPath: path), "env_1")
        // A value that would break the header is ignored.
        XCTAssertEqual(MCPBridgeCore.readToken(environment: ["MASKO_AGENT_API_TOKEN": "a\"b"], atPath: path), "file_Token-1")
        try "bad token".write(toFile: path, atomically: true, encoding: .utf8)
        XCTAssertNil(MCPBridgeCore.readToken(environment: [:], atPath: path))
    }

    // MARK: - Messages

    func testClientNameComesFromInitializeOnly() {
        let initialize = Data(#"{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"clientInfo":{"name":"claude-code","title":"Claude Code\r\nX: y"}}}"#.utf8)
        XCTAssertEqual(MCPBridgeCore.clientName(fromInitialize: initialize), "Claude CodeX: y")
        let named = Data(#"{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"clientInfo":{"name":"codex-mcp-client"}}}"#.utf8)
        XCTAssertEqual(MCPBridgeCore.clientName(fromInitialize: named), "codex-mcp-client")
        XCTAssertNil(MCPBridgeCore.clientName(fromInitialize: Data(#"{"jsonrpc":"2.0","id":1,"method":"ping"}"#.utf8)))
    }

    func testWhenTheAppIsNotRunningAToolCallGetsAnErrorResult() throws {
        let call = Data(#"{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"say"}}"#.utf8)
        let reply = object(MCPBridgeCore.failureReply(for: call, failure: .notRunning))
        XCTAssertEqual(reply["id"] as? Int, 7)
        let result = try XCTUnwrap(reply["result"] as? [String: Any])
        XCTAssertEqual(result["isError"] as? Bool, true)
        let text = try XCTUnwrap((result["content"] as? [[String: Any]])?.first?["text"] as? String)
        XCTAssertTrue(text.contains("open -a \"Masko Agent\""), text)
    }

    func testWhenTheAppIsNotRunningOtherRequestsGetAJSONRPCError() throws {
        let initialize = Data(#"{"jsonrpc":"2.0","id":"init","method":"initialize","params":{}}"#.utf8)
        let reply = object(MCPBridgeCore.failureReply(for: initialize, failure: .notRunning))
        XCTAssertEqual(reply["id"] as? String, "init")
        let error = try XCTUnwrap(reply["error"] as? [String: Any])
        XCTAssertEqual(error["code"] as? Int, -32000)
        XCTAssertEqual(error["message"] as? String, MCPBridgeCore.notRunningText)
    }

    func testNotificationsGetNothingBack() {
        let notification = Data(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#.utf8)
        XCTAssertNil(MCPBridgeCore.failureReply(for: notification, failure: .notRunning))
        XCTAssertNil(MCPBridgeCore.reply(for: notification, status: 202, body: nil))
        XCTAssertTrue(MCPBridgeCore.info(of: notification)?.isNotification ?? false)
    }

    func testTheAppsAnswerIsPassedThroughOrMapped() throws {
        let ping = Data(#"{"jsonrpc":"2.0","id":2,"method":"ping"}"#.utf8)
        let body = Data(#"{"jsonrpc":"2.0","id":2,"result":{}}"#.utf8)
        XCTAssertEqual(MCPBridgeCore.reply(for: ping, status: 200, body: body), body)
        let refused = object(MCPBridgeCore.reply(for: ping, status: 401, body: Data("Missing".utf8)))
        XCTAssertTrue(((refused["error"] as? [String: Any])?["message"] as? String)?.contains("reopen") ?? false)
        let broken = object(MCPBridgeCore.reply(for: ping, status: 503, body: nil))
        XCTAssertTrue(((broken["error"] as? [String: Any])?["message"] as? String)?.contains("503") ?? false)
        let empty = object(MCPBridgeCore.reply(for: ping, status: 200, body: Data()))
        XCTAssertNotNil(empty["error"])
    }

    func testNonJSONInputIsAParseError() {
        let reply = object(MCPBridgeCore.failureReply(for: Data("hello".utf8), failure: .notRunning))
        XCTAssertEqual((reply["error"] as? [String: Any])?["code"] as? Int, -32700)
    }
}
