import XCTest
@testable import masko

/// The `ask` card's answer path, and `POST /mcp` on the real loopback
/// server: the key, the browser refusal, and a tool call end to end.
@MainActor
final class MaskoMCPAskAndRouteTests: XCTestCase {
    // MARK: - Question transport

    func testTheAnswerForTheQuestionIsReturned() async {
        let transport = MaskoMCPQuestionTransport(question: "Ship?")
        transport.sendAllowWithUpdatedInput(["answers": ["Ship?": " Yes "]])
        let outcome = await transport.waitForOutcome()
        XCTAssertEqual(outcome, .answered("Yes"))
        XCTAssertFalse(transport.isAlive)
        // Later outcomes are ignored.
        transport.expire()
        let again = await transport.waitForOutcome()
        XCTAssertEqual(again, .answered("Yes"))
    }

    func testTheOnlyAnswerOrTypedFeedbackCounts() {
        XCTAssertEqual(MaskoMCPQuestionTransport.answer(from: ["answers": ["Other": "Red"]], question: "Ship?"), "Red")
        XCTAssertEqual(MaskoMCPQuestionTransport.answer(from: ["userFeedback": "Wait"], question: "Ship?"), "Wait")
        XCTAssertNil(MaskoMCPQuestionTransport.answer(from: ["answers": ["a": "1", "b": "2"]], question: "Ship?"))
    }

    func testClosingTheCardIsDismissed() async {
        let transport = MaskoMCPQuestionTransport(question: "Ship?")
        let waiting = Task { await transport.waitForOutcome() }
        transport.sendDecision(.deny)
        let outcome = await waiting.value
        XCTAssertEqual(outcome, .dismissed)
    }

    func testTheTimeoutTakesTheCardAway() async {
        let transport = MaskoMCPQuestionTransport(question: "Ship?")
        let removed = expectation(description: "card removed")
        transport.onRemoteClose { removed.fulfill() }
        transport.expire(.noAnswer)
        let outcome = await transport.waitForOutcome()
        XCTAssertEqual(outcome, .noAnswer)
        await fulfillment(of: [removed], timeout: 1)
    }

    func testAnInteractionThatEndedElsewhereDoesNotWaitForTheTimeout() async {
        let transport = MaskoMCPQuestionTransport(question: "Ship?")
        transport.finishIfPending()
        let outcome = await transport.waitForOutcome()
        XCTAssertEqual(outcome, .dismissed)
    }

    // MARK: - POST /mcp on the loopback server

    private var sandbox: TestSandbox!
    private var server: LocalServer!

    override func setUp() async throws {
        sandbox = TestSandbox()
        LocalServer.setRuntimePortDirectoryForTesting(sandbox.directory)
    }

    override func tearDown() async throws {
        server?.stop()
        server = nil
        LocalServer.setRuntimePortDirectoryForTesting(nil)
        Constants.setServerPort(Constants.defaultServerPort)
        sandbox.cleanup()
    }

    private func startServer(offset: UInt16, router: MaskoMCPRouter?) async throws -> UInt16 {
        let server = LocalServer()
        if let router {
            server.onMCPRequest = { body, clientName in await router.handle(body, clientName: clientName) }
        }
        let port = UInt16(48_500) + offset + UInt16(ProcessInfo.processInfo.processIdentifier % 400)
        Constants.setServerPort(port)
        server.restart(port: port)
        self.server = server
        for _ in 0..<100 {
            if server.isRunning { return server.port }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("LocalServer did not start")
        return server.port
    }

    private func post(_ port: UInt16, body: String, headers: String) async throws -> String {
        try await RawHTTP.send(
            port: port,
            "POST /mcp HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\n\(headers)Content-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)"
        )
    }

    private let pingBody = #"{"jsonrpc":"2.0","id":1,"method":"ping"}"#

    func testMCPNeedsTheKey() async throws {
        let host = FakeMaskoMCPHost()
        let port = try await startServer(offset: 200, router: MaskoMCPRouter(toolbox: MaskoMCPToolbox(host: host)))
        let response = try await post(port, body: pingBody, headers: "")
        XCTAssertTrue(response.hasPrefix("HTTP/1.1 401"), response)
    }

    func testMCPRefusesBrowsersEvenWithTheKey() async throws {
        let host = FakeMaskoMCPHost()
        let port = try await startServer(offset: 202, router: MaskoMCPRouter(toolbox: MaskoMCPToolbox(host: host)))
        let response = try await post(
            port,
            body: pingBody,
            headers: "Origin: https://evil.example\r\nAuthorization: Bearer \(HTTPToken.current)\r\n"
        )
        XCTAssertTrue(response.hasPrefix("HTTP/1.1 400"), response)
    }

    func testAToolCallGoesThroughWithTheClientName() async throws {
        let host = FakeMaskoMCPHost()
        let port = try await startServer(offset: 204, router: MaskoMCPRouter(toolbox: MaskoMCPToolbox(host: host)))
        let body = #"{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"say","arguments":{"text":"Done"}}}"#
        let response = try await post(
            port,
            body: body,
            headers: "Authorization: Bearer \(HTTPToken.current)\r\nMasko-Agent-Client: Codex\r\n"
        )
        XCTAssertTrue(response.hasPrefix("HTTP/1.1 200"), response)
        XCTAssertTrue(response.contains("Content-Type: application/json"), response)
        XCTAssertTrue(response.contains(#""id":5"#), response)
        XCTAssertTrue(response.contains("The mascot said it."), response)
        XCTAssertEqual(host.said.first?.0, "Done")
    }

    func testANotificationIsAcceptedAndGetMethodIsRefused() async throws {
        let host = FakeMaskoMCPHost()
        let port = try await startServer(offset: 206, router: MaskoMCPRouter(toolbox: MaskoMCPToolbox(host: host)))
        let notification = try await post(
            port,
            body: #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#,
            headers: "Authorization: Bearer \(HTTPToken.current)\r\n"
        )
        XCTAssertTrue(notification.hasPrefix("HTTP/1.1 202"), notification)
        let get = try await RawHTTP.send(
            port: port,
            "GET /mcp HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nAuthorization: Bearer \(HTTPToken.current)\r\n\r\n"
        )
        XCTAssertTrue(get.hasPrefix("HTTP/1.1 405"), get)
    }

    func testWithoutARouterMCPIsUnavailable() async throws {
        let port = try await startServer(offset: 208, router: nil)
        let response = try await post(port, body: pingBody, headers: "Authorization: Bearer \(HTTPToken.current)\r\n")
        XCTAssertTrue(response.hasPrefix("HTTP/1.1 503"), response)
    }
}
