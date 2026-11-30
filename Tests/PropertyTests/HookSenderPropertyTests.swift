import Darwin
import Foundation
import XCTest
@testable import masko

/// Rules of the built hook-sender, checked by running it on generated events
/// against a capture server, in a temporary home folder.
final class HookSenderPropertyTests: PropertySuite {
    private var sandbox: TestSandbox!
    private var home: URL { sandbox.directory }
    private var maskoFolder: URL { home.appendingPathComponent(".masko-agent", isDirectory: true) }

    override func setUpWithError() throws {
        try super.setUpWithError()
        sandbox = TestSandbox()
        try FileManager.default.createDirectory(at: maskoFolder, withIntermediateDirectories: true)
        guard HookSenderRun.binary != nil else {
            throw XCTSkip("hook-sender is not built next to the tests")
        }
    }

    override func tearDown() {
        // Nil when the suite was skipped before setUp ran.
        sandbox?.cleanup()
        super.tearDown()
    }

    private func writePortFile(_ port: UInt16) throws {
        try "\(port)\n".write(to: maskoFolder.appendingPathComponent("port"), atomically: true, encoding: .utf8)
        try "\(getpid())".write(to: maskoFolder.appendingPathComponent("port-owner"), atomically: true, encoding: .utf8)
    }

    private static let sourceTags = ["claude-code", "codex-cli", "cursor", "kimi-code", "grok-build"]

    private static func payload(event: String, sessionId: String, source: String?) -> Data {
        var object: [String: Any] = ["hook_event_name": event, "session_id": sessionId, "cwd": "/tmp/project"]
        if let source { object["source"] = source }
        return try! JSONSerialization.data(withJSONObject: object)
    }

    // HOOK-04 (masko-desktop 6d4fb13, v0.38.1): SessionStart's `source` (startup, resume) was read as the agent.
    func testTheCommandLineTagWinsOverThePayloadSource() throws {
        let server = try CaptureServer().start()
        defer { server.stop() }
        try writePortFile(server.port)
        forAll(runs: 30, generate: { g in
            (tag: g.pick(Self.sourceTags),
             event: g.pick(["SessionStart", "ConfigChange", "Notification", "Stop"]),
             upstream: g.optional(0.8) { g in g.pick(["startup", "resume", "clear", "compact", "user_settings", "claude-code", "codex"] + [g.nastyString(1...10)]) })
        }) { input in
            let session = "s-\(UUID().uuidString)"
            let run = try HookSenderRun.run(
                home: self.home,
                arguments: ["--source", input.tag],
                stdin: Self.payload(event: input.event, sessionId: session, source: input.upstream)
            )
            try expectEqual(run.status, 0, "exit status")
            guard let body = server.waitForBody(containing: session) else {
                throw PropertyFailure(message: "nothing posted")
            }
            let json = try JSONSerialization.jsonObject(with: body) as? [String: Any] ?? [:]
            try expectEqual(json["source"] as? String, input.tag, "source tag")
            if let upstream = input.upstream, upstream != input.tag {
                try expectEqual(json["upstream_source"] as? String, upstream, "upstream source")
            } else {
                try expect(json["upstream_source"] == nil, "upstream_source without a different payload source")
            }
            let event = try JSONDecoder().decode(AgentEvent.self, from: body)
            try expectEqual(AgentSource(rawSource: event.source), AgentSource(rawSource: input.tag), "routing")
        }
    }

    // HOOK-12 (masko-agent working tree; masko-desktop ba44be3): without Masko, hook-sender delayed synchronous hooks.
    func testWithoutAPortFileHookSenderLeavesAtOnceAndSilently() throws {
        forAll(runs: 30, generate: { g in
            (event: g.pick(HookInstaller.claude.events + HookInstaller.cursor.events + ["PermissionRequest"]),
             tag: g.optional(0.9) { g in g.pick(Self.sourceTags) })
        }) { input in
            let run = try HookSenderRun.run(
                home: self.home,
                arguments: input.tag.map { ["--source", $0] } ?? [],
                stdin: Self.payload(event: input.event, sessionId: "s-1", source: nil)
            )
            try expectEqual(run.status, 0, "exit status")
            try expect(run.stdout.isEmpty, "wrote to stdout")
            try expect(run.seconds < 1.0, "took \(run.seconds) s")
            let log = (try? String(contentsOf: self.maskoFolder.appendingPathComponent("hook-sender.log"), encoding: .utf8)) ?? ""
            try expect(log.hasSuffix("Skipped: \(input.event) Masko is not running\n"), "did not skip at once: \(log.suffix(200))")
        }
        // A port file with nothing listening: a permission event waits about
        // a second for the app to start, then lets the agent ask.
        let closedPort = try CaptureServer.unusedPort()
        try writePortFile(closedPort)
        for event in ["PermissionRequest", "PreToolUse"] {
            let run = try HookSenderRun.run(
                home: home,
                arguments: ["--source", "claude-code"],
                stdin: Self.payload(event: event, sessionId: "s-2", source: nil)
            )
            XCTAssertEqual(run.status, 0)
            XCTAssertTrue(run.stdout.isEmpty)
            XCTAssertLessThan(run.seconds, 2.5, event)
        }
    }

    /// A port file whose owner has stopped: events that do not wait leave at
    /// once, and a permission request still waits for a Masko that may be
    /// starting again (it re-reads the port file meanwhile).
    func testAPortFileLeftBehindSkipsOnlyEventsThatDoNotWait() throws {
        let finished = Process()
        finished.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try finished.run()
        finished.waitUntilExit()
        try "\(try CaptureServer.unusedPort())\n".write(to: maskoFolder.appendingPathComponent("port"), atomically: true, encoding: .utf8)
        try "\(finished.processIdentifier)".write(to: maskoFolder.appendingPathComponent("port-owner"), atomically: true, encoding: .utf8)
        let logFile = maskoFolder.appendingPathComponent("hook-sender.log")
        for event in ["PreToolUse", "PermissionRequest"] {
            try? FileManager.default.removeItem(at: logFile)
            let run = try HookSenderRun.run(
                home: home,
                arguments: ["--source", "claude-code"],
                stdin: Self.payload(event: event, sessionId: "s-3", source: nil)
            )
            XCTAssertEqual(run.status, 0, event)
            XCTAssertTrue(run.stdout.isEmpty, event)
            let log = (try? String(contentsOf: logFile, encoding: .utf8)) ?? ""
            if event == "PermissionRequest" {
                XCTAssertTrue(log.contains("PermissionRequest dropped: server not healthy"), log)
            } else {
                XCTAssertTrue(log.contains("Skipped: \(event) Masko is not running (port file left behind)"), log)
                XCTAssertLessThan(run.seconds, 1.0, event)
            }
        }
    }

    // HOOK-14 (masko-desktop 27b62d1, v0.16.3): the walk stored the terminal's parent instead of the terminal.
    func testTheTerminalPidIsTheTerminalProcessItselfForAnyProcessChain() throws {
        let server = try CaptureServer().start()
        defer { server.stop() }
        try writePortFile(server.port)
        let terminals = ["kitty", "ghostty", "iTerm2", "Warp"]
        let shells = ["zsh", "bash", "fish"]
        let others = ["node", "claude-wrapper", "make"]
        forAll(runs: 12, generate: { g -> [String] in
            var chain = g.array(1...4) { g in g.pick(terminals + shells + others) }
            if !chain.contains(where: terminals.contains) {
                chain.insert(g.pick(terminals), at: g.int(0...chain.count))
            }
            return chain
        }) { chain in
            let session = "walk-\(UUID().uuidString)"
            let pids = try HookSenderRun.runInChain(
                names: chain,
                home: self.home,
                stdin: Self.payload(event: "PreToolUse", sessionId: session, source: nil),
                folder: self.sandbox.directory.appendingPathComponent(UUID().uuidString)
            )
            guard let body = server.waitForBody(containing: session),
                  let json = try JSONSerialization.jsonObject(with: body) as? [String: Any] else {
                throw PropertyFailure(message: "nothing posted")
            }
            // Walk up from hook-sender's parent: the first terminal wins, the
            // shell closest to it is the shell.
            var expectedTerminal: Int?
            var expectedShell: Int?
            for (name, pid) in zip(chain, pids).reversed() {
                if shells.contains(name) { expectedShell = pid }
                if terminals.contains(name) { expectedTerminal = pid; break }
            }
            try expectEqual(json["terminal_pid"] as? Int, expectedTerminal, "terminal pid, chain \(chain) pids \(pids)")
            try expectEqual(json["shell_pid"] as? Int, expectedShell, "shell pid, chain \(chain) pids \(pids)")
        }
    }
}

/// One run of the built hook-sender.
enum HookSenderRun {
    static var binary: URL? { HookInstaller.bundledHelperURL(named: "hook-sender") }

    struct Result {
        let status: Int32
        let stdout: Data
        let seconds: Double
    }

    private static func environment(home: URL) -> [String: String] {
        ["CFFIXED_USER_HOME": home.path, "HOME": home.path, "PATH": "/usr/bin:/bin"]
    }

    static func run(home: URL, arguments: [String], stdin: Data) throws -> Result {
        let process = Process()
        process.executableURL = binary
        process.arguments = arguments
        process.environment = environment(home: home)
        let input = Pipe()
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        let start = Date()
        try process.run()
        input.fileHandleForWriting.write(stdin)
        try input.fileHandleForWriting.close()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return Result(status: process.terminationStatus, stdout: data, seconds: Date().timeIntervalSince(start))
    }

    /// Runs hook-sender below a chain of shells whose `argv[0]` are `names`
    /// (outermost first). Returns the process id of each level.
    static func runInChain(names: [String], home: URL, stdin: Data, folder: URL) throws -> [Int] {
        guard let binary else { throw PropertyFailure(message: "no hook-sender") }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let payload = folder.appendingPathComponent("payload.json")
        try stdin.write(to: payload)
        for index in names.indices {
            let pidFile = folder.appendingPathComponent("pid-\(index)").path
            let next: String
            if index + 1 < names.count {
                next = "ARGV0=\(names[index + 1]) /bin/zsh -f \(folder.appendingPathComponent("level-\(index + 1).sh").path)"
            } else {
                next = "\(binary.path) < \(payload.path)"
            }
            let script = "echo $$ > \(pidFile)\n\(next)\ntrue\n"
            try script.write(to: folder.appendingPathComponent("level-\(index).sh"), atomically: true, encoding: .utf8)
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-f", "-c", "ARGV0=\(names[0]) /bin/zsh -f \(folder.appendingPathComponent("level-0.sh").path); true"]
        process.environment = environment(home: home)
        try process.run()
        process.waitUntilExit()
        return try names.indices.map { index in
            let text = try String(contentsOf: folder.appendingPathComponent("pid-\(index)"), encoding: .utf8)
            guard let pid = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) else {
                throw PropertyFailure(message: "no pid for level \(index)")
            }
            return pid
        }
    }
}

/// A loopback HTTP server that answers /health and records /hook bodies.
final class CaptureServer {
    let port: UInt16
    private let fd: Int32
    private let lock = NSLock()
    private var bodies: [Data] = []
    private var stopped = false

    init() throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        self.fd = fd
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bound == 0, listen(fd, 16) == 0 else {
            close(fd)
            throw PropertyFailure(message: "capture server bind failed")
        }
        port = Self.localPort(of: fd)
    }

    /// Starts answering. Separate from init so the thread never sees a
    /// half-built server.
    func start() -> CaptureServer {
        let thread = Thread { [weak self] in self?.acceptLoop() }
        thread.start()
        return self
    }

    static func localPort(of fd: Int32) -> UInt16 {
        var address = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
        }
        return UInt16(bigEndian: address.sin_port)
    }

    /// A loopback port nothing listens on right now.
    static func unusedPort() throws -> UInt16 {
        let probe = try CaptureServer()
        let port = probe.port
        probe.stop()
        return port
    }

    func stop() {
        lock.lock()
        stopped = true
        lock.unlock()
        shutdown(fd, SHUT_RDWR)
        close(fd)
    }

    func waitForBody(containing marker: String, timeout: TimeInterval = 3) -> Data? {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            lock.lock()
            let found = bodies.first { String(decoding: $0, as: UTF8.self).contains(marker) }
            lock.unlock()
            if let found { return found }
            usleep(5_000)
        }
        return nil
    }

    private func acceptLoop() {
        while true {
            let client = accept(fd, nil, nil)
            if client < 0 {
                lock.lock()
                let done = stopped
                lock.unlock()
                if done { return }
                continue
            }
            handle(client)
        }
    }

    private func handle(_ client: Int32) {
        defer { close(client) }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = recv(client, &buffer, buffer.count, 0)
            if count <= 0 { return }
            data.append(contentsOf: buffer[0..<count])
            guard case .complete(let request) = LocalHTTPRequestFramer.frame(data) else { continue }
            if request.method == "POST" {
                lock.lock()
                bodies.append(request.body)
                lock.unlock()
            }
            let reply = Array("HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nOK".utf8)
            _ = reply.withUnsafeBytes { send(client, $0.baseAddress, reply.count, 0) }
            return
        }
    }
}
