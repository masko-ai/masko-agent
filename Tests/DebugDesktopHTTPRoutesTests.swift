import XCTest
@testable import masko

#if DEBUG
@MainActor
final class DebugDesktopHTTPRoutesTests: XCTestCase {
    func testDesktopStateRejectsMissingBearerToken() async throws {
        try await withServer(offset: 0) { server in
            let (_, response) = try await URLSession.shared.data(
                for: URLRequest(url: self.url(server, path: "/v1/debug/desktop-state"))
            )

            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 401)
        }
    }

    func testDesktopStateReturnsWiredSnapshot() async throws {
        try await withServer(offset: 20, configure: { server in
            server.onDebugDesktopStateRequested = {
                DebugDesktopStateResponse(
                    status: "ok",
                    capturedAt: Date(timeIntervalSince1970: 1_800),
                    apps: [DebugDesktopAppState(appId: "codex", running: true)],
                    sessions: [],
                    stats: DebugDesktopStatsState(
                        isVisible: true,
                        sourceAppIds: ["codex"],
                        activeSessionCount: 1,
                        runningSessionCount: 1,
                        activeSubagentCount: 0,
                        compactCount: 0,
                        activeInteractionCount: 0
                    ),
                    interactions: [],
                    mascotRequests: [],
                    health: []
                )
            }
        }) { server in
            let (data, response) = try await URLSession.shared.data(
                for: authenticatedRequest(server, path: "/v1/debug/desktop-state")
            )
            let state = try JSONDecoder().decode(DebugDesktopStateResponse.self, from: data)

            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            XCTAssertEqual(state.apps.first?.appId, "codex")
            XCTAssertTrue(state.stats.isVisible)
        }
    }

    func testInteractionResponseValidatesPayloadAndInvokesHandler() async throws {
        var received: DebugInteractionResponseRequest?
        try await withServer(offset: 80, configure: { server in
            server.onDebugInteractionResponseRequested = { request in
                received = request
                return true
            }
        }) { server in
            let invalidRequest = authenticatedRequest(
                server,
                path: "/v1/debug/interaction-response",
                method: "POST",
                body: #"{"action":"answers","answers":{}}"#
            )
            let (_, invalidResponse) = try await URLSession.shared.data(for: invalidRequest)
            XCTAssertEqual((invalidResponse as? HTTPURLResponse)?.statusCode, 400)
            XCTAssertNil(received)

            let request = authenticatedRequest(
                server,
                path: "/v1/debug/interaction-response",
                method: "POST",
                body: #"{"action":"answers","answers":{"Color?":"Blue"}}"#
            )
            let (data, response) = try await URLSession.shared.data(for: request)

            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            XCTAssertEqual(received?.action, .answers)
            XCTAssertEqual(received?.answers, ["Color?": "Blue"])
            XCTAssertEqual(
                try JSONSerialization.jsonObject(with: data) as? [String: AnyHashable],
                ["status": "handled", "handled": true]
            )
        }
    }

    private func withServer(
        offset: UInt16,
        configure: (LocalServer) -> Void = { _ in },
        operation: (LocalServer) async throws -> Void
    ) async throws {
        let server = LocalServer()
        Constants.setServerPort(Self.testPort(offset: offset))
        configure(server)
        server.restart(port: Constants.serverPort)
        defer {
            server.stop()
            Constants.setServerPort(Constants.defaultServerPort)
        }
        try await waitForServer(server)
        try await operation(server)
    }

    private func waitForServer(_ server: LocalServer) async throws {
        for _ in 0..<50 {
            if server.isRunning { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("LocalServer did not start")
    }

    private func url(_ server: LocalServer, path: String) -> URL {
        URL(string: "http://127.0.0.1:\(server.port)\(path)")!
    }

    private func authenticatedRequest(
        _ server: LocalServer,
        path: String,
        method: String = "GET",
        body: String? = nil
    ) -> URLRequest {
        var request = URLRequest(url: url(server, path: path))
        request.httpMethod = method
        request.setValue("Bearer \(HTTPToken.current)", forHTTPHeaderField: "Authorization")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data(body.utf8)
        }
        return request
    }

    private static func testPort(offset: UInt16) -> UInt16 {
        let pid = UInt16(ProcessInfo.processInfo.processIdentifier % 400)
        return 47500 + offset + pid
    }
}
#endif
