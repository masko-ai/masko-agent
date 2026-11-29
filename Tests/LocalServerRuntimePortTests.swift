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

    private func waitUntil(
        _ description: String,
        condition: @escaping @MainActor () -> Bool
    ) async throws {
        for _ in 0..<30 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTFail("Timed out waiting for \(description)")
    }
}
