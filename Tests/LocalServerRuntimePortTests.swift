import XCTest
@testable import masko

@MainActor
final class LocalServerRuntimePortTests: XCTestCase {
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

    func testRunningServerRecreatesDeletedRuntimePortFile() async throws {
        let server = LocalServer()
        server.runtimePortFileCheckInterval = 0.05
        let port: UInt16 = 45991
        Constants.setServerPort(port)
        server.restart(port: port)
        defer { server.stop() }

        try await waitUntil("server writes initial runtime port") {
            server.isRunning && LocalServer.runtimePortFileValue() == server.port
        }

        try FileManager.default.removeItem(at: sandbox.directory.appendingPathComponent("port"))
        XCTAssertFalse(server.isRunning && LocalServer.runtimePortFileValue() == server.port)

        try await waitUntil("server recreates missing runtime port") {
            server.isRunning && LocalServer.runtimePortFileValue() == server.port
        }
        XCTAssertEqual(LocalServer.runtimePortFileValue(), port)
    }

    /// The once-a-second check must leave right files alone: it used to
    /// replace both of them every second.
    func testRunningServerDoesNotRewriteACorrectRuntimePortFile() async throws {
        let server = LocalServer()
        server.runtimePortFileCheckInterval = 0.05
        let port: UInt16 = 45992
        Constants.setServerPort(port)
        server.restart(port: port)
        defer { server.stop() }

        try await waitUntil("server writes initial runtime port") {
            server.isRunning && LocalServer.runtimePortFileValue() == server.port
        }
        let portFile = sandbox.directory.appendingPathComponent("port")
        func fileNumber() throws -> UInt64? {
            try FileManager.default.attributesOfItem(atPath: portFile.path)[.systemFileNumber] as? UInt64
        }
        let before = try fileNumber()
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertNotNil(before)
        XCTAssertEqual(try fileNumber(), before)
    }

    private func waitUntil(
        _ description: String,
        condition: @escaping @MainActor () -> Bool
    ) async throws {
        for _ in 0..<300 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("Timed out waiting for \(description)")
    }
}
