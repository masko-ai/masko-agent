import Darwin
import Foundation
import XCTest
@testable import masko

/// Rules of the loopback server: framing, who may talk to it, ports, the
/// port file and the token file, checked on generated requests and
/// generated sequences of operations.
@MainActor
final class LocalServerPropertyTests: PropertySuite {
    private var sandbox: TestSandbox!
    private var servers: [LocalServer] = []

    override func setUp() async throws {
        sandbox = TestSandbox()
        LocalServer.setRuntimePortDirectoryForTesting(sandbox.directory)
    }

    override func tearDown() async throws {
        servers.forEach { $0.stop() }
        servers = []
        LocalServer.setRuntimePortDirectoryForTesting(nil)
        HTTPTokenFile.directoryOverrideForTesting = nil
        Constants.setServerPort(Constants.defaultServerPort)
        sandbox.cleanup()
    }

    private static func testPort(_ offset: UInt16) -> UInt16 {
        47_100 + UInt16(ProcessInfo.processInfo.processIdentifier % 300) + offset
    }

    private func startServer(port: UInt16, configure: (LocalServer) -> Void = { _ in }) async throws -> LocalServer {
        let server = LocalServer()
        configure(server)
        servers.append(server)
        Constants.setServerPort(port)
        server.restart(port: port)
        try await waitUntil("server running") { server.isRunning }
        return server
    }

    private func waitUntil(_ what: String, timeout: TimeInterval = 6, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        throw PropertyFailure(message: "timed out waiting for \(what)")
    }

    private var portFile: URL { sandbox.directory.appendingPathComponent("port") }
    private var ownerFile: URL { sandbox.directory.appendingPathComponent("port-owner") }

    // MARK: - SRV-01

    // SRV-01 (masko-desktop e5f18b3, v0.30.0): the server listened on every interface, reachable from the LAN.
    func testListenerIsReachableOnLoopbackOnly() async throws {
        let addresses = Self.nonLoopbackIPv4Addresses()
        guard !addresses.isEmpty else { throw XCTSkip("this Mac has no non-loopback IPv4 address") }
        await forAllAsync(runs: 2, generate: { g in UInt16(g.int(0...40)) }) { offset in
            let server = try await self.startServer(port: Self.testPort(offset))
            defer { server.stop() }
            try expect(Self.canConnect(to: "127.0.0.1", port: server.port), "loopback refused")
            for address in addresses {
                try expect(!Self.canConnect(to: address, port: server.port), "reachable on \(address):\(server.port)")
            }
        }
    }

    // MARK: - SRV-02

    private static let protectedRoutes = ["/hook", "/v1/hermes/events", "/v1/opencode/events", "/v1/debug/sessions", "/mcp"]
    private static let lookAlikes = ["/hook/", "/hookx", "/Hook", "/hook?x=1", "//hook", "/hook%20", "/v1/hermes/events/", "/mcpx", "/health/x"]

    // SRV-02 (masko-desktop 8af7ddf, masko-agent 43ed93b): any local page could post hooks.
    func testOnlyExactRoutesWithTheTokenFromNonBrowsersReachAHandler() async throws {
        var delivered: [String] = []
        let server = try await startServer(port: Self.testPort(60)) { server in
            server.onEventReceived = { delivered.append($0.sessionId ?? "") }
            server.onPermissionRequest = { event, _ in delivered.append(event.sessionId ?? "") }
            server.onHermesEventReceived = { _ in delivered.append("hermes") }
            server.onOpenCodeEventReceived = { _ in delivered.append("opencode") }
            server.onSessionsSnapshotRequested = { _ in delivered.append("sessions") }
            server.onMCPRequest = { _, _ in delivered.append("mcp"); return .accepted }
        }
        let port = server.port
        await forAllAsync(runs: 60, generate: { g in
            (path: g.bool(0.6) ? g.pick(Self.protectedRoutes) : g.pick(Self.lookAlikes),
             auth: g.int(0..<4),
             browser: g.bool(0.3) ? g.pick(["Origin: https://evil.example", "Sec-Fetch-Site: cross-site", "Origin: null"]) : nil,
             host: g.bool(0.25) ? g.pick(["evil.example", "127.0.0.1.evil.example", "localhost.attacker", "10.0.0.2"]) : "127.0.0.1",
             method: g.bool(0.85) ? "POST" : "GET")
        }) { input in
            delivered.removeAll()
            let session = "srv02-\(UUID().uuidString)"
            let body = #"{"hook_event_name":"Notification","session_id":"\#(session)","source":"claude-code"}"#
            var headers = ["Host: \(input.host):\(port)"]
            let token = HTTPToken.current
            switch input.auth {
            case 0: break
            case 1: headers.append("Authorization: Bearer \(token)x")
            case 2: headers.append("Authorization: \(token)")
            default: headers.append("Authorization: Bearer \(token)")
            }
            if let browser = input.browser { headers.append(browser) }
            headers.append("Content-Length: \(body.utf8.count)")
            let request = "\(input.method) \(input.path) HTTP/1.1\r\n" + headers.joined(separator: "\r\n") + "\r\n\r\n" + body
            let response = try await RawHTTP.send(port: port, request, readTimeout: 2)
            try await Task.sleep(nanoseconds: 30_000_000)
            let exact = Self.protectedRoutes.contains(input.path)
            let allowedSender = input.browser == nil && input.host == "127.0.0.1"
            let mayReach = exact && input.auth == 3 && allowedSender && (input.method == "POST" || input.path == "/v1/debug/sessions")
            if !mayReach {
                try expect(delivered.isEmpty, "handler ran: \(delivered) for \(request)")
            }
            if exact, allowedSender, input.auth != 3, input.method == "POST" {
                try expect(response.hasPrefix("HTTP/1.1 401"), "expected 401, got \(response.prefix(40))")
            }
            if !allowedSender {
                try expect(!response.hasPrefix("HTTP/1.1 2"), "browser or foreign host accepted: \(response.prefix(40))")
            }
            if mayReach, input.path == "/hook" {
                try expectEqual(delivered, [session], "a clean request with the token was not delivered")
            }
        }

        forAll(runs: 300, generate: { g -> (String, Bool) in
            let port = g.bool() ? ":" + String(g.int(1...65_535)) : ""
            if g.bool() { return (g.pick(["127.0.0.1", "localhost", "LOCALHOST", "[::1]"]) + port, true) }
            let bad = g.pick([
                "127.0.0.1.evil.example", "localhost.evil", "127.0.0.2", "evil.example", "[::2]", "[::1",
                "localhost:", "localhost:abc", "127.0.0.1:123456", "localhost:80:80", g.nastyString(1...12)
            ])
            return (bad + (g.bool(0.3) ? port : ""), false)
        }) { host, loopback in
            if !loopback, ["127.0.0.1", "localhost", "[::1]"].contains(host.lowercased()) { return }
            try expectEqual(LocalHTTPRequestOriginPolicy.isLoopbackHost(host), loopback, host)
            let request = LocalHTTPRequest(
                method: "POST", path: "/hook", version: "HTTP/1.1", headerBlock: "",
                headers: [("host", host)], body: Data()
            )
            try expectEqual(LocalHTTPRequestOriginPolicy.evaluate(request) == .allowed, loopback, host)
            let browser = LocalHTTPRequest(
                method: "POST", path: "/hook", version: "HTTP/1.1", headerBlock: "",
                headers: [("host", "127.0.0.1"), ("origin", host)], body: Data()
            )
            try expect(LocalHTTPRequestOriginPolicy.evaluate(browser) != .allowed, "Origin accepted")
        }
    }

    // MARK: - SRV-03

    // SRV-03 (masko-desktop 7898b2d, 8af7ddf): a body after the headers read as empty; Content-Length -1 crashed.
    nonisolated func testFramerWaitsForExactlyContentLengthBytesWhateverTheChunks() {
        forAll(runs: 300, generate: { g in
            (method: g.pick(["POST", "GET", "PUT"]),
             path: "/" + g.identifier(),
             extra: g.array(0...3) { g in "X-\(g.identifier()): \(g.string(0...10))" },
             body: Data((0..<g.int(0...400)).map { _ in UInt8(g.int(0...255)) }),
             trailing: g.bool(0.2) ? Data("GET /next HTTP/1.1\r\n".utf8) : Data(),
             seed: g.int(0...Int(Int32.max)))
        }) { input in
            let head = "\(input.method) \(input.path) HTTP/1.1\r\n"
                + (input.extra + ["Content-Length: \(input.body.count)"]).joined(separator: "\r\n") + "\r\n\r\n"
            let full = Data(head.utf8) + input.body
            let bytes = full + input.trailing
            var g = Gen(seed: UInt64(input.seed))
            var offset = 0
            for size in g.cuts(of: bytes.count, maxPieces: 12) {
                offset += size
                let prefix = bytes.prefix(offset)
                let result = LocalHTTPRequestFramer.frame(Data(prefix))
                if offset < full.count {
                    try expectEqual(result, .needMore, "after \(offset) of \(full.count) bytes")
                } else {
                    guard case .complete(let request) = result else {
                        throw PropertyFailure(message: "not complete after \(offset) bytes: \(result)")
                    }
                    try expectEqual(request.body, input.body, "body")
                    try expectEqual(request.method, input.method, "method")
                }
            }
        }

        forAll(runs: 300, generate: { g -> (String, Bool) in
            let lengths: [String] = [
                "Content-Length: -1", "Content-Length: +5", "Content-Length: 5a", "Content-Length: 0x10",
                "Content-Length: 1e3", "Content-Length: ", "Content-Length: 99999999999999",
                "Content-Length: 5\r\nContent-Length: 5", "Transfer-Encoding: chunked",
                "Content-Length: \(g.int(-1_000_000 ... -1))", "Content-Length: \(16 * 1_024 * 1_024 + g.int(1...1_000))"
            ]
            if g.bool(0.2) { return ("POST /hook HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\nhello", true) }
            return ("POST /hook HTTP/1.1\r\n\(g.pick(lengths))\r\n\r\nhello", true)
        }) { request, mustReject in
            let result = LocalHTTPRequestFramer.frame(Data(request.utf8))
            guard case .reject(let status, _) = result else {
                throw PropertyFailure(message: "accepted: \(result)")
            }
            try expect(mustReject && !status.hasPrefix("403"), "status \(status)")
        }
    }

    // MARK: - SRV-04

    // SRV-04 (masko-desktop 8af7ddf): slow senders held connections forever.
    func testSlowSendersAreCutOffAndHeldAnswersAreNot() async throws {
        await forAllAsync(runs: 2, generate: { g in
            (deadline: Double(g.int(10...25)) / 100, slots: g.int(1...3), partial: g.pick(["POST /hook HTTP/1.1\r\n", "P", "GET /health HTTP/1.1\r\nHost: 127.0.0.1\r\n"]))
        }) { input in
            var held: [AnyObject] = []
            let server = try await self.startServer(port: Self.testPort(80 + UInt16(input.slots))) { server in
                server.readDeadline = input.deadline
                server.maxReadingConnections = input.slots
                server.onPermissionRequest = { _, connection in held.append(connection) }
            }
            defer { server.stop() }
            let holders = try (0..<input.slots).map { _ in try RawHTTP.open(port: server.port) }
            defer { holders.forEach { close($0) } }
            for fd in holders { _ = input.partial.withCString { send(fd, $0, strlen($0), 0) } }
            try await Task.sleep(nanoseconds: 50_000_000)
            let refused = try await RawHTTP.send(port: server.port, "GET /health HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n", readTimeout: 0.5)
            try expectEqual(refused, "", "a connection above the cap was read")

            // Cut off at the deadline: waited for, not slept for a fixed time.
            let cutOffBy = Date().addingTimeInterval(input.deadline + 3)
            for fd in holders {
                var open = true
                while open, Date() < cutOffBy {
                    open = await Task.detached { RawHTTP.isOpen(fd) }.value
                    if open { try await Task.sleep(nanoseconds: 20_000_000) }
                }
                try expect(!open, "a slow sender outlived the read deadline")
            }
            let health = try await RawHTTP.send(port: server.port, "GET /health HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n")
            try expect(health.hasPrefix("HTTP/1.1 200"), "slots were not released: \(health.prefix(30))")

            let body = #"{"hook_event_name":"PermissionRequest","session_id":"s-held","tool_name":"Bash"}"#
            let fd = try RawHTTP.open(port: server.port)
            defer { close(fd) }
            let request = "POST /hook HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer \(HTTPToken.current)\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)"
            _ = request.withCString { send(fd, $0, strlen($0), 0) }
            try await self.waitUntil("permission held") { !held.isEmpty }
            try await Task.sleep(nanoseconds: UInt64((input.deadline + 0.2) * 1_000_000_000))
            let stillOpen = await Task.detached { RawHTTP.isOpen(fd) }.value
            try expect(stillOpen, "a held permission connection was closed by the read deadline")
        }
    }

    // MARK: - SRV-05 / SRV-06

    // SRV-05 (masko-desktop cbbf041, v0.10.3): a busy default port left the server stopped.
    func testServerEndsOnAFreePortOfTheRangeWhateverPortsAreBusy() async throws {
        await forAllAsync(runs: 4, generate: { g in
            g.subset(Array(0..<6)).map { Constants.defaultServerPort + UInt16($0) }
        }) { busy in
            let blockers = busy.compactMap(Self.occupy)
            defer { blockers.forEach { close($0) } }
            let server = try await self.startServer(port: Constants.defaultServerPort)
            defer { server.stop() }
            let range = Constants.defaultServerPort..<(Constants.defaultServerPort + 10)
            try expect(range.contains(server.port), "port \(server.port) outside the range")
            try expect(!busy.contains(server.port), "landed on busy port \(server.port)")
            try await self.waitUntil("port file") { LocalServer.runtimePortFileValue() == server.port }
            for config in [HookInstaller.claude, HookInstaller.codex, HookInstaller.cursor] {
                try expect(!HookInstaller.commandString(for: config).contains(String(server.port)), "a hook names the port")
            }
            server.stop()
        }
    }

    // SRV-06 (masko-desktop ec68fa4): the default port sat in the ephemeral range.
    nonisolated func testStoredPortIsKeptWhenPositiveAndTheDefaultRangeIsSafe() {
        let ours = Constants.defaultServerPort..<(Constants.defaultServerPort + 10)
        XCTAssertFalse(ours.overlaps(49_152..<65_535))
        XCTAssertFalse(ours.overlaps(45_832..<45_842))
        forAll(generate: { g in g.pick([0, -1, g.int(-100_000 ... -1), g.int(1...65_535), g.int(65_536...200_000)]) }) { stored in
            UserDefaults.app.set(stored, forKey: "serverPort")
            defer { UserDefaults.app.removeObject(forKey: "serverPort") }
            let expected = stored > 0 ? UInt16(clamping: stored) : Constants.defaultServerPort
            try expectEqual(Constants.serverPort, expected, "stored \(stored)")
        }
    }

    // MARK: - SRV-07 / SRV-11

    // SRV-07 (masko-desktop a868314 v0.7.0, 28f92d1 v0.5.1): retries stopped early or replaced a live listener.
    func testRepeatedStartsNeverReplaceALiveOrStartingListener() async throws {
        await forAllAsync(runs: 6, generate: { g in
            (steps: g.array(1...8) { g in (g.int(1...3), g.int(0...20)) }, offset: UInt16(g.int(0...40)))
        }) { input in
            let steps = input.steps
            let port = Self.testPort(200 + input.offset)
            Constants.setServerPort(port)
            let server = LocalServer()
            self.servers.append(server)
            defer { server.stop() }
            for (burst, pauseMs) in steps {
                for _ in 0..<burst { try server.start() }
                try expect([.starting, .running].contains(server.lifecycleState), "state \(server.lifecycleState)")
                try await Task.sleep(nanoseconds: UInt64(pauseMs) * 1_000_000)
            }
            try await self.waitUntil("running") { server.isRunning }
            try expectEqual(server.port, port, "port moved")
        }
    }

    // SRV-11 (masko-desktop bb709e2, a805192, v1.2.0): quitting left the listener and timers behind.
    func testStopFromAnyStateLeavesNothingRunning() async throws {
        await forAllAsync(runs: 6, generate: { g in
            (ops: g.array(0...5) { g in g.int(0..<3) }, stops: g.int(1...3), pause: g.int(0...60))
        }) { input in
            let port = Self.testPort(140)
            Constants.setServerPort(port)
            let server = LocalServer()
            server.runtimePortFileCheckInterval = 0.05
            self.servers.append(server)
            for op in input.ops {
                switch op {
                case 0: try server.start()
                case 1: server.stop()
                default: server.restart(port: port)
                }
            }
            try await Task.sleep(nanoseconds: UInt64(input.pause) * 1_000_000)
            let started = Date()
            for _ in 0..<input.stops { server.stop() }
            try expect(Date().timeIntervalSince(started) < 0.2, "stop waited")
            try expectEqual(server.lifecycleState, .stopped, "state")
            try await Task.sleep(nanoseconds: 300_000_000)
            try expectEqual(server.lifecycleState, .stopped, "a retry started again")
            try expect(!FileManager.default.fileExists(atPath: self.portFile.path), "port file left behind")
            try expect(!Self.canConnect(to: "127.0.0.1", port: server.port), "still listening")
        }
    }

    // MARK: - SRV-08 / SRV-09

    // SRV-08 (masko-desktop 3c1ac65, 7d76c0a): a deleted port file left hooks silent until relaunch.
    func testPortFileComesBackAfterAnyDeletionOrOverwrite() async throws {
        let server = try await startServer(port: Self.testPort(160)) { $0.runtimePortFileCheckInterval = 0.05 }
        try await waitUntil("port file") { LocalServer.runtimePortFileValue() == server.port }
        let me = "\(ProcessInfo.processInfo.processIdentifier)"
        await forAllAsync(runs: 25, generate: { g in g.int(0..<4) }) { damage in
            switch damage {
            case 0: try? FileManager.default.removeItem(at: self.portFile)
            case 1: try "\(Int(server.port) + 1)".write(to: self.portFile, atomically: true, encoding: .utf8)
            case 2: try? FileManager.default.removeItem(at: self.ownerFile)
            default: try "999999".write(to: self.ownerFile, atomically: true, encoding: .utf8)
            }
            try await self.waitUntil("port file restored", timeout: 1) {
                LocalServer.runtimePortFileValue() == server.port
                    && (try? String(contentsOf: self.ownerFile, encoding: .utf8)) == me
            }
        }
        // Another Masko owns the file now: stopping leaves it alone.
        try "999999".write(to: ownerFile, atomically: true, encoding: .utf8)
        server.runtimePortFileCheckInterval = 60
        server.stop()
        XCTAssertTrue(FileManager.default.fileExists(atPath: portFile.path))
    }

    // SRV-09 (masko-desktop cfdef13, v0.26.6): the port file write failed when the hidden folder was missing.
    func testPortFileIsWrittenWhateverFoldersAreMissing() async throws {
        await forAllAsync(runs: 4, generate: { g in g.array(0...3) { g in g.identifier() } }) { segments in
            let folder = segments.reduce(self.sandbox.directory.appendingPathComponent(UUID().uuidString)) {
                $0.appendingPathComponent($1, isDirectory: true)
            }
            LocalServer.setRuntimePortDirectoryForTesting(folder)
            defer { LocalServer.setRuntimePortDirectoryForTesting(self.sandbox.directory) }
            let server = try await self.startServer(port: Self.testPort(180))
            defer { server.stop() }
            try await self.waitUntil("port file", timeout: 2) {
                (try? String(contentsOf: folder.appendingPathComponent("port"), encoding: .utf8)) == "\(server.port)"
            }
        }
    }

    // MARK: - SRV-12

    // SRV-12 (CHANGELOG 0.35.0, masko-desktop 8af7ddf): clients kept an old token; a failed read replaced the stored one.
    nonisolated func testTokenFileAlwaysHoldsTheTokenPrivatelyAndAFailedReadKeepsIt() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("token-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent(".masko-agent", isDirectory: true)
        HTTPTokenFile.directoryOverrideForTesting = folder
        defer {
            HTTPTokenFile.directoryOverrideForTesting = nil
            try? FileManager.default.removeItem(at: folder.deletingLastPathComponent())
        }
        forAll(runs: 60, generate: { g in
            (token: g.string(8...43, from: Gen.alphanumeric + ["-", "_"]), symlink: g.bool(0.25))
        }) { input in
            try HTTPTokenFile.write(input.token)
            try expectEqual(HTTPTokenFile.read(), input.token, "mirror")
            try expectEqual(HTTPTokenFile.filePermissions(), 0o600, "file mode")
            let folderMode = try FileManager.default.attributesOfItem(atPath: folder.path)[.posixPermissions] as? Int
            try expectEqual(folderMode, 0o700, "folder mode")
            if input.symlink {
                let target = folder.deletingLastPathComponent().appendingPathComponent("elsewhere")
                try "secret".write(to: target, atomically: true, encoding: .utf8)
                try FileManager.default.removeItem(at: HTTPTokenFile.url)
                try FileManager.default.createSymbolicLink(at: HTTPTokenFile.url, withDestinationURL: target)
                try expect(HTTPTokenFile.read() == nil, "followed a symlinked token file")
                try FileManager.default.removeItem(at: HTTPTokenFile.url)
            }
        }
        forAll(generate: { g in
            (stored: g.pick([HTTPToken.StoreRead.found(g.identifier()), .notFound, .failed(OSStatus(g.int(-30_000 ... -1)))]),
             mirrored: g.optional { $0.identifier() }, fresh: g.identifier())
        }) { input in
            let resolution = HTTPToken.resolve(stored: input.stored, mirrored: input.mirrored, generate: { input.fresh })
            switch input.stored {
            case .found(let token):
                try expectEqual(resolution, .init(token: token, persist: false), "found")
            case .notFound:
                try expectEqual(resolution, .init(token: input.fresh, persist: true), "not found")
            case .failed:
                try expect(!resolution.persist, "a failed read replaced the stored token")
                try expectEqual(resolution.token, input.mirrored ?? input.fresh, "failed read")
            }
        }
    }

    // MARK: - Sockets

    /// True when a TCP connection to host:port opens within half a second.
    static func canConnect(to host: String, port: UInt16) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr(host)
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if result == 0 { return true }
        guard errno == EINPROGRESS else { return false }
        var pollFd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        // A connect to this Mac's own address completes in well under 150 ms
        // when something listens there.
        guard poll(&pollFd, 1, 150) == 1 else { return false }
        var error: Int32 = 0
        var length = socklen_t(MemoryLayout<Int32>.size)
        getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &length)
        return error == 0
    }

    /// Binds and listens on 127.0.0.1:port, or nil when that fails.
    static func occupy(_ port: UInt16) -> Int32? {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bound == 0, listen(fd, 4) == 0 else {
            close(fd)
            return nil
        }
        return fd
    }

    static func nonLoopbackIPv4Addresses() -> [String] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(list) }
        var result: [String] = []
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            guard let address = pointer.pointee.ifa_addr, address.pointee.sa_family == sa_family_t(AF_INET),
                  pointer.pointee.ifa_flags & UInt32(IFF_UP) != 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let text = String(cString: host)
            if !text.hasPrefix("127.") { result.append(text) }
        }
        return result
    }
}
