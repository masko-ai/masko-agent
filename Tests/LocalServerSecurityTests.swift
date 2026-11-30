import Darwin
import Foundation
import XCTest
@testable import masko

/// End-to-end security properties of the loopback server over real TCP:
/// `/hook` needs the token, browser and rebinding requests are refused,
/// malformed or oversized requests are answered without crashing, and slow
/// senders are cut off.
@MainActor
final class LocalServerSecurityTests: XCTestCase {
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

    private func startServer(offset: UInt16, configure: (LocalServer) -> Void = { _ in }) async throws -> UInt16 {
        let server = LocalServer()
        configure(server)
        let port = Self.testPort(offset: offset)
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

    private static func testPort(offset: UInt16) -> UInt16 {
        let pid = UInt16(ProcessInfo.processInfo.processIdentifier % 400)
        return 48_500 + offset + pid
    }

    private let hookBody = #"{"hook_event_name":"Notification","session_id":"s-auth","source":"claude-code","message":"hi"}"#

    // MARK: - /hook authentication

    func testHookWithoutTokenIsRefusedAndNotDelivered() async throws {
        var delivered = false
        let port = try await startServer(offset: 0) { server in
            server.onEventReceived = { _ in delivered = true }
        }
        let response = try await RawHTTP.send(
            port: port,
            "POST /hook HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nContent-Type: text/plain\r\nContent-Length: \(hookBody.utf8.count)\r\n\r\n\(hookBody)"
        )
        XCTAssertTrue(response.hasPrefix("HTTP/1.1 401"), response)
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertFalse(delivered)
    }

    func testHookWithWrongTokenIsRefused() async throws {
        let port = try await startServer(offset: 2)
        let response = try await RawHTTP.send(
            port: port,
            "POST /hook HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nAuthorization: Bearer nope\r\nContent-Length: \(hookBody.utf8.count)\r\n\r\n\(hookBody)"
        )
        XCTAssertTrue(response.hasPrefix("HTTP/1.1 401"), response)
    }

    func testHookWithTokenIsDelivered() async throws {
        let received = expectation(description: "event delivered")
        let port = try await startServer(offset: 4) { server in
            server.onEventReceived = { event in
                XCTAssertEqual(event.sessionId, "s-auth")
                received.fulfill()
            }
        }
        let response = try await RawHTTP.send(
            port: port,
            "POST /hook HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nAuthorization: Bearer \(HTTPToken.current)\r\nContent-Type: application/json\r\nContent-Length: \(hookBody.utf8.count)\r\n\r\n\(hookBody)"
        )
        XCTAssertTrue(response.hasPrefix("HTTP/1.1 200"), response)
        await fulfillment(of: [received], timeout: 2)
    }

    func testHealthStaysOpen() async throws {
        let port = try await startServer(offset: 6)
        let response = try await RawHTTP.send(port: port, "GET /health HTTP/1.1\r\nHost: localhost:\(port)\r\n\r\n")
        XCTAssertTrue(response.hasPrefix("HTTP/1.1 200"), response)
    }

    // MARK: - Browser and rebinding refusals

    func testBrowserNoCorsPostIsRefusedEvenWithToken() async throws {
        var delivered = false
        let port = try await startServer(offset: 8) { server in
            server.onEventReceived = { _ in delivered = true }
        }
        let response = try await RawHTTP.send(
            port: port,
            "POST /hook HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nOrigin: https://evil.example\r\nSec-Fetch-Site: cross-site\r\nAuthorization: Bearer \(HTTPToken.current)\r\nContent-Length: \(hookBody.utf8.count)\r\n\r\n\(hookBody)"
        )
        XCTAssertTrue(response.hasPrefix("HTTP/1.1 400"), response)
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertFalse(delivered)
    }

    func testRebindingHostIsRefused() async throws {
        let port = try await startServer(offset: 10)
        let response = try await RawHTTP.send(port: port, "GET /health HTTP/1.1\r\nHost: evil.example:\(port)\r\n\r\n")
        XCTAssertTrue(response.hasPrefix("HTTP/1.1 421"), response)
    }

    // MARK: - Framing limits

    func testNegativeContentLengthIsAnsweredAndServerStaysUp() async throws {
        let port = try await startServer(offset: 12)
        let response = try await RawHTTP.send(port: port, "POST / HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: -1\r\n\r\nx")
        XCTAssertTrue(response.hasPrefix("HTTP/1.1 400"), response)
        let health = try await RawHTTP.send(port: port, "GET /health HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n")
        XCTAssertTrue(health.hasPrefix("HTTP/1.1 200"), health)
    }

    func testOversizedBodyIsRefusedBeforeReading() async throws {
        let port = try await startServer(offset: 14)
        let response = try await RawHTTP.send(
            port: port,
            "POST /hook HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: 999999999\r\n\r\n"
        )
        XCTAssertTrue(response.hasPrefix("HTTP/1.1 413"), response)
    }

    func testSlowSenderIsCutOffAfterTheReadDeadline() async throws {
        let port = try await startServer(offset: 16) { server in
            server.readDeadline = 0.3
        }
        let started = Date()
        // Headers never finish: the server must close the connection itself.
        let response = try await RawHTTP.send(port: port, "POST /hook HTTP/1.1\r\nHost: 127.0.0.1\r\n", readTimeout: 5)
        XCTAssertEqual(response, "")
        XCTAssertLessThan(Date().timeIntervalSince(started), 3)
    }

    func testConnectionsAboveTheReadingCapAreRefused() async throws {
        let port = try await startServer(offset: 18) { server in
            server.maxReadingConnections = 1
            server.readDeadline = 5
        }
        // Occupy the only reading slot with an unfinished request.
        let holder = try RawHTTP.open(port: port)
        defer { close(holder) }
        _ = "POST /hook HTTP/1.1\r\n".withCString { send(holder, $0, strlen($0), 0) }
        try await Task.sleep(nanoseconds: 200_000_000)

        let refused = try await RawHTTP.send(port: port, "GET /health HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n", readTimeout: 2)
        XCTAssertEqual(refused, "")
    }

    func testHeldPermissionConnectionOutlivesTheReadDeadline() async throws {
        let held = expectation(description: "permission request held")
        var heldConnection: AnyObject?
        let port = try await startServer(offset: 20) { server in
            server.readDeadline = 0.2
            server.onPermissionRequest = { _, connection in
                heldConnection = connection
                held.fulfill()
            }
        }
        let body = #"{"hook_event_name":"PermissionRequest","session_id":"s-held","tool_name":"Bash","tool_input":{"command":"ls"}}"#
        let fd = try RawHTTP.open(port: port)
        defer { close(fd) }
        let request = "POST /hook HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer \(HTTPToken.current)\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)"
        _ = request.withCString { send(fd, $0, strlen($0), 0) }
        await fulfillment(of: [held], timeout: 2)

        // Well past the read deadline the held connection is still open:
        // a read times out instead of seeing the server close it.
        try await Task.sleep(nanoseconds: 350_000_000)
        XCTAssertNotNil(heldConnection)
        let stillOpen = await Task.detached { RawHTTP.isOpen(fd) }.value
        XCTAssertTrue(stillOpen)
    }
}

/// Minimal blocking socket client so tests can send exactly the bytes a
/// hostile or broken client would.
enum RawHTTP {
    struct Failure: Error { let message: String }

    static func open(port: UInt16) throws -> Int32 {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw Failure(message: "socket") }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard result == 0 else {
            close(fd)
            throw Failure(message: "connect failed: \(errno)")
        }
        return fd
    }

    /// Send `text` and read until the server closes or `readTimeout` passes.
    static func send(port: UInt16, _ text: String, readTimeout: TimeInterval = 3) async throws -> String {
        try await Task.detached {
            let fd = try Self.open(port: port)
            defer { close(fd) }
            setReadTimeout(fd, readTimeout)
            let bytes = Array(text.utf8)
            _ = bytes.withUnsafeBytes { Darwin.send(fd, $0.baseAddress, bytes.count, 0) }
            var received = Data()
            var buffer = [UInt8](repeating: 0, count: 4_096)
            while true {
                let count = recv(fd, &buffer, buffer.count, 0)
                if count <= 0 { break }
                received.append(contentsOf: buffer[0..<count])
            }
            return String(decoding: received, as: UTF8.self)
        }.value
    }

    /// True when a short read times out (the peer keeps the socket open).
    static func isOpen(_ fd: Int32) -> Bool {
        setReadTimeout(fd, 0.2)
        var byte: UInt8 = 0
        let count = recv(fd, &byte, 1, 0)
        return count < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)
    }

    private static func setReadTimeout(_ fd: Int32, _ seconds: TimeInterval) {
        var timeout = timeval(
            tv_sec: Int(seconds),
            tv_usec: Int32((seconds - floor(seconds)) * 1_000_000)
        )
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    }
}
