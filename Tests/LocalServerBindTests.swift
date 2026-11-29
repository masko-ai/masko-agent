import XCTest
@testable import masko

/// Pins the security property that ``LocalServer`` listens on IPv4 loopback
/// only: reachable via `127.0.0.1`, refused on `::1` (and therefore on any
/// non-loopback interface). `/hook` and `/health` are deliberately
/// unauthenticated, so the bind is what keeps them off the network.
@MainActor
final class LocalServerBindTests: XCTestCase {
    private var sandbox: TestSandbox!

    override func setUp() async throws {
        sandbox = TestSandbox()
        LocalServer.setRuntimePortDirectoryForTesting(sandbox.directory)
    }

    override func tearDown() async throws {
        LocalServer.setRuntimePortDirectoryForTesting(nil)
        Constants.setServerPort(Constants.defaultServerPort)
        sandbox.cleanup()
    }

    func testListenerAcceptsIPv4LoopbackAndRefusesIPv6Loopback() async throws {
        let server = LocalServer()
        let requestedPort: UInt16 = 45993
        Constants.setServerPort(requestedPort)
        server.restart(port: requestedPort)
        defer { server.stop() }

        try await waitUntil("server writes runtime port") {
            server.isRunning && LocalServer.runtimePortFileValue() == server.port
        }
        let port = try XCTUnwrap(LocalServer.runtimePortFileValue())

        let session = URLSession(configuration: {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 3
            return config
        }())

        let ipv4URL = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/health"))
        let (_, ipv4Response) = try await session.data(from: ipv4URL)
        XCTAssertEqual((ipv4Response as? HTTPURLResponse)?.statusCode, 200)

        let ipv6URL = try XCTUnwrap(URL(string: "http://[::1]:\(port)/health"))
        do {
            _ = try await session.data(from: ipv6URL)
            XCTFail("LocalServer must not accept connections on ::1 — loopback bind is IPv4-only")
        } catch {
            // Expected: connection refused — nothing listens on the IPv6 side.
        }
    }

    func testRepeatedStartWhileListenerIsPreparingKeepsRequestedPort() async throws {
        let requestedPort: UInt16 = 45994
        Constants.setServerPort(requestedPort)
        let server = LocalServer()
        defer { server.stop() }

        try server.start()
        try server.start()

        try await waitUntil("server becomes ready after repeated start") {
            server.isRunning
        }
        XCTAssertEqual(server.port, requestedPort)
        XCTAssertEqual(server.lifecycleState, .running)
    }

    private func waitUntil(
        _ description: String,
        condition: @escaping @MainActor () -> Bool
    ) async throws {
        for _ in 0..<50 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTFail("Timed out waiting for \(description)")
    }
}
