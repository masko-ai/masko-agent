import XCTest
@testable import masko

final class LocalServerDevMascotRouteTests: XCTestCase {
    func testDevMascotInstallRejectsMissingBearerToken() async throws {
        let server = LocalServer()
        Constants.setServerPort(Self.testPort(offset: 0))
        server.restart(port: Constants.serverPort)
        defer {
            server.stop()
            Constants.setServerPort(Constants.defaultServerPort)
        }

        try await waitForServer(server)

        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(server.port)/dev/mascots/install")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data("{}".utf8)

        let (_, response) = try await URLSession.shared.data(for: request)

        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 401)
    }

    func testDevMascotInstallWithBearerTokenReachesJSONValidation() async throws {
        let server = LocalServer()
        Constants.setServerPort(Self.testPort(offset: 20))
        server.restart(port: Constants.serverPort)
        defer {
            server.stop()
            Constants.setServerPort(Constants.defaultServerPort)
        }

        try await waitForServer(server)

        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(server.port)/dev/mascots/install")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(HTTPToken.current)", forHTTPHeaderField: "Authorization")
        request.httpBody = Data("{}".utf8)

        let (_, response) = try await URLSession.shared.data(for: request)

        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 400)
    }

    func testHermesEventsRejectMissingBearerToken() async throws {
        let server = LocalServer()
        Constants.setServerPort(Self.testPort(offset: 40))
        server.restart(port: Constants.serverPort)
        defer {
            server.stop()
            Constants.setServerPort(Constants.defaultServerPort)
        }

        try await waitForServer(server)

        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(server.port)/v1/hermes/events")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(#"{"event":"pre_tool_call","session_id":"hermes-route"}"#.utf8)

        let (_, response) = try await URLSession.shared.data(for: request)

        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 401)
    }

    func testHermesEventsWithBearerTokenReachesHandler() async throws {
        let server = LocalServer()
        Constants.setServerPort(Self.testPort(offset: 60))
        let received = expectation(description: "Hermes event handler called")
        var captured: HermesEventRequest?
        server.onHermesEventReceived = { request in
            captured = request
            received.fulfill()
        }
        server.restart(port: Constants.serverPort)
        defer {
            server.stop()
            Constants.setServerPort(Constants.defaultServerPort)
        }

        try await waitForServer(server)

        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(server.port)/v1/hermes/events")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(HTTPToken.current)", forHTTPHeaderField: "Authorization")
        request.httpBody = Data(#"{"event":"pre_tool_call","session_id":"hermes-route","tool_name":"shell","tool_input":{"command":"pwd"}}"#.utf8)

        let (data, response) = try await URLSession.shared.data(for: request)
        await fulfillment(of: [received], timeout: 1)

        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 202)
        XCTAssertEqual(captured?.event, "pre_tool_call")
        XCTAssertEqual(captured?.sessionId, "hermes-route")
        XCTAssertEqual(captured?.toolName, "shell")
        XCTAssertEqual(captured?.toolInput?["command"]?.stringValue, "pwd")
        XCTAssertEqual(String(data: data, encoding: .utf8), #"{"status":"accepted"}"#)
    }

    func testHermesEventsRouteRequiresExactPath() async throws {
        let server = LocalServer()
        Constants.setServerPort(Self.testPort(offset: 80))
        let notReceived = expectation(description: "Hermes handler not called")
        notReceived.isInverted = true
        server.onHermesEventReceived = { _ in
            notReceived.fulfill()
        }
        server.restart(port: Constants.serverPort)
        defer {
            server.stop()
            Constants.setServerPort(Constants.defaultServerPort)
        }

        try await waitForServer(server)

        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(server.port)/v1/hermes/eventsXYZ")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(HTTPToken.current)", forHTTPHeaderField: "Authorization")
        request.httpBody = Data(#"{"event":"pre_tool_call","session_id":"hermes-route"}"#.utf8)

        let (_, response) = try await URLSession.shared.data(for: request)
        await fulfillment(of: [notReceived], timeout: 0.2)

        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 404)
    }

    func testHermesClarifyInteractionReturnsOverlayAnswer() async throws {
        let server = LocalServer()
        Constants.setServerPort(Self.testPort(offset: 100))
        let received = expectation(description: "Hermes clarify handler called")
        server.onHermesInteractionReceived = { request, connection in
            let transport = HermesQuestionTransport(
                connection: connection,
                question: request.question
            )
            transport.sendAllowWithUpdatedInput([
                "answers": [request.question: "Staging"],
            ])
            received.fulfill()
        }
        server.restart(port: Constants.serverPort)
        defer {
            server.stop()
            Constants.setServerPort(Constants.defaultServerPort)
        }

        try await waitForServer(server)

        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(server.port)/v1/hermes/interactions")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(HTTPToken.current)", forHTTPHeaderField: "Authorization")
        request.httpBody = Data(#"{"kind":"clarify","request_id":"call-42","session_id":"hermes-route","question":"Which target?","choices":["Staging","Production"]}"#.utf8)

        let (data, response) = try await URLSession.shared.data(for: request)
        await fulfillment(of: [received], timeout: 1)

        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: String])
        XCTAssertEqual(object["status"], "answered")
        XCTAssertEqual(object["answer"], "Staging")
    }

    func testOpenCodeEventsRejectMissingBearerToken() async throws {
        let server = LocalServer()
        Constants.setServerPort(Self.testPort(offset: 120))
        server.restart(port: Constants.serverPort)
        defer {
            server.stop()
            Constants.setServerPort(Constants.defaultServerPort)
        }
        try await waitForServer(server)

        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(server.port)/v1/opencode/events")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(#"{"event":"session.created","session_id":"opencode-route"}"#.utf8)

        let (_, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 401)
    }

    func testOpenCodeEventsWithBearerTokenReachHandler() async throws {
        let server = LocalServer()
        Constants.setServerPort(Self.testPort(offset: 140))
        let received = expectation(description: "OpenCode event handler called")
        var captured: OpenCodeEventRequest?
        server.onOpenCodeEventReceived = { request in
            captured = request
            received.fulfill()
        }
        server.restart(port: Constants.serverPort)
        defer {
            server.stop()
            Constants.setServerPort(Constants.defaultServerPort)
        }
        try await waitForServer(server)

        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(server.port)/v1/opencode/events")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(HTTPToken.current)", forHTTPHeaderField: "Authorization")
        request.httpBody = Data(#"{"event":"session.status","session_id":"opencode-route","status":"busy","version":"1.18.18","plugin_version":"1.0.0"}"#.utf8)

        let (data, response) = try await URLSession.shared.data(for: request)
        await fulfillment(of: [received], timeout: 1)

        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 202)
        XCTAssertEqual(captured?.event, "session.status")
        XCTAssertEqual(captured?.status, "busy")
        XCTAssertEqual(captured?.version, "1.18.18")
        XCTAssertEqual(String(data: data, encoding: .utf8), #"{"status":"accepted"}"#)
    }

    func testOpenCodeQuestionInteractionReturnsOverlayAnswers() async throws {
        let server = LocalServer()
        Constants.setServerPort(Self.testPort(offset: 160))
        let received = expectation(description: "OpenCode interaction handler called")
        server.onOpenCodeInteractionReceived = { request, connection in
            let transport = OpenCodeQuestionTransport(
                connection: connection,
                questions: request.questions ?? []
            )
            transport.sendAllowWithUpdatedInput([
                "answers": ["Which target?": "Staging"],
            ])
            received.fulfill()
        }
        server.restart(port: Constants.serverPort)
        defer {
            server.stop()
            Constants.setServerPort(Constants.defaultServerPort)
        }
        try await waitForServer(server)

        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(server.port)/v1/opencode/interactions")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(HTTPToken.current)", forHTTPHeaderField: "Authorization")
        request.httpBody = Data(#"{"kind":"question","request_id":"question-42","session_id":"opencode-route","version":"1.18.18","questions":[{"question":"Which target?","header":"Deploy","options":[{"label":"Staging"}],"multiple":false}]}"#.utf8)

        let (data, response) = try await URLSession.shared.data(for: request)
        await fulfillment(of: [received], timeout: 1)

        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["status"] as? String, "answered")
        XCTAssertEqual(object["answers"] as? [[String]], [["Staging"]])
    }

    func testOpenCodeQuestionInteractionReturnsOverlayDismissal() async throws {
        let server = LocalServer()
        Constants.setServerPort(Self.testPort(offset: 161))
        let received = expectation(description: "OpenCode question dismissal called")
        server.onOpenCodeInteractionReceived = { request, connection in
            let transport = OpenCodeQuestionTransport(
                connection: connection,
                questions: request.questions ?? []
            )
            transport.sendDecision(.deny)
            received.fulfill()
        }
        server.restart(port: Constants.serverPort)
        defer {
            server.stop()
            Constants.setServerPort(Constants.defaultServerPort)
        }
        try await waitForServer(server)

        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(server.port)/v1/opencode/interactions")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(HTTPToken.current)", forHTTPHeaderField: "Authorization")
        request.httpBody = Data(#"{"kind":"question","request_id":"question-dismiss","session_id":"opencode-route","version":"1.18.18","questions":[{"question":"Continue?","options":[{"label":"Yes"}],"multiple":false}]}"#.utf8)

        let (data, response) = try await URLSession.shared.data(for: request)
        await fulfillment(of: [received], timeout: 1)

        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["status"] as? String, "dismissed")
    }

    private func waitForServer(_ server: LocalServer) async throws {
        for _ in 0..<50 {
            if server.isRunning { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("LocalServer did not start")
    }

    private static func testPort(offset: UInt16) -> UInt16 {
        let pid = UInt16(ProcessInfo.processInfo.processIdentifier % 400)
        return 47000 + offset + pid
    }
}
