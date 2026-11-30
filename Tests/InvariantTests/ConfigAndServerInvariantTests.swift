import Darwin
import Foundation
import XCTest
@testable import masko

/// Invariants I20 to I22: what the Hermes installer does to config.yaml,
/// who the loopback server answers, and the token file local clients read.
@MainActor
final class ConfigAndServerInvariantTests: PropertySuite {
    private var sandbox: TestSandbox!
    private var server: LocalServer?

    override func setUp() async throws {
        sandbox = TestSandbox()
    }

    override func tearDown() async throws {
        server?.stop()
        server = nil
        HTTPTokenFile.directoryOverrideForTesting = nil
        LocalServer.setRuntimePortDirectoryForTesting(nil)
        Constants.setServerPort(Constants.defaultServerPort)
        sandbox.cleanup()
    }

    // MARK: - I20: config.yaml keeps every byte but the masko-agent entries

    private struct Config: CustomStringConvertible {
        enum Line { case keep(String), blockItem(String), inlineHeader(String) }
        let lines: [Line]
        let separator: String
        var text: String {
            lines.map { line -> String in
                switch line {
                case .keep(let raw), .blockItem(let raw), .inlineHeader(let raw): return raw
                }
            }.map { separator == "\r\n" ? $0 + "\r" : $0 }.joined(separator: "\n")
        }
        var description: String { text.debugDescription }
    }

    private static let pluginPool = ["alpha", "zeta", "masko-agent", "masko", "beta-x"]
    private static let name = HermesPluginInstaller.pluginName

    private static func quoted(_ plugin: String, _ g: inout Gen) -> String {
        switch g.int(0..<3) {
        case 0: return plugin
        case 1: return "\"\(plugin)\""
        default: return "'\(plugin)'"
        }
    }

    private static func comment(_ g: inout Gen) -> String {
        g.bool(0.3) ? "  # " + g.pick(["keep", "note: x", "[a, b]", "#"]) : ""
    }

    private static func config(_ g: inout Gen) -> Config {
        var lines: [Config.Line] = []
        for _ in 0..<g.int(0...2) { lines.append(.keep("\(g.identifier()): \(g.int(0...9))\(comment(&g))")) }
        lines.append(.keep("plugins:\(comment(&g))"))
        if g.bool(0.3) { lines.append(.keep("  auto_update: true")) }
        for list in g.shuffled(["enabled", "disabled"]) where g.bool(0.85) {
            let plugins = g.subset(pluginPool)
            if g.bool() {
                let header = "  \(list): [" + plugins.map { quoted($0, &g) }.joined(separator: g.pick([", ", ","])) + "]" + comment(&g)
                lines.append(plugins.contains(name) ? .inlineHeader(header) : .keep(header))
            } else {
                lines.append(.keep("  \(list):\(comment(&g))"))
                for plugin in plugins {
                    if g.bool(0.2) { lines.append(.keep("")) }
                    let item = "    - \(quoted(plugin, &g))\(comment(&g))"
                    lines.append(plugin == name ? .blockItem(item) : .keep(item))
                }
            }
        }
        for _ in 0..<g.int(0...2) {
            lines.append(.keep("\(g.identifier()):"))
            lines.append(.keep("  nested: \(g.int(0...9))"))
        }
        return Config(lines: lines, separator: g.bool(0.3) ? "\r\n" : "\n")
    }

    /// HELD on 600 random configs (list and inline form, quotes, comments,
    /// blank lines, LF and CRLF): masko-agent is gone, the other plugins are
    /// the same, every other line is byte-identical, and a second pass changes
    /// nothing. Was: inline lists were rebuilt sorted and unquoted, comments
    /// dropped, and a CRLF file got a blank line after every line.
    func testI20_RemovingThePluginChangesOnlyItsOwnLines() {
        forAll(runs: 600, generate: Self.config) { config in
            let input = config.text
            let output = HermesPluginInstaller.configRemovingPlugin(input)
            let before = HermesPluginInstaller.pluginConfig(in: input)
            let after = HermesPluginInstaller.pluginConfig(in: output)
            try expect(!after.enabled.contains(Self.name) && !after.disabled.contains(Self.name), "still enabled")
            try expectEqual(after.enabled, before.enabled.subtracting([Self.name]), "enabled")
            try expectEqual(after.disabled, before.disabled.subtracting([Self.name]), "disabled")
            try expectEqual(HermesPluginInstaller.configRemovingPlugin(output), output, "not idempotent")
            if !input.contains(Self.name) { try expectEqual(output, input, "a config without it changed") }

            // Line by line: kept lines equal, block items gone, inline headers
            // only lose the item.
            var outLines = output.components(separatedBy: "\n")[...]
            for (index, line) in config.lines.enumerated() {
                let raw = input.components(separatedBy: "\n")[index]
                switch line {
                case .keep:
                    try expectEqual(outLines.popFirst(), raw, "line \(index)")
                case .blockItem:
                    break
                case .inlineHeader:
                    let changed = try XCTUnwrap(outLines.popFirst())
                    try expect(!changed.contains(Self.name), "inline line kept the plugin: \(changed)")
                    let strip: (String) -> String = { $0.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: ",", with: "") }
                    let removed = raw.replacingOccurrences(of: "\"\(Self.name)\"", with: "")
                        .replacingOccurrences(of: "'\(Self.name)'", with: "")
                        .replacingOccurrences(of: Self.name, with: "")
                    try expectEqual(strip(changed), strip(removed), "inline line changed more than the item")
                }
            }
            try expect(outLines.isEmpty, "extra lines")
        }
    }

    func testI20_TheSuspectedCounterexamplesNowHold() {
        let inline = "plugins:\n  enabled: [zeta, \"alpha\"]  # keep\n"
        XCTAssertEqual(HermesPluginInstaller.configRemovingPlugin(inline), inline)
        let crlf = "plugins:\r\n  enabled:\r\n    - masko-agent\r\n    - alpha\r\nmodel: x\r\n"
        XCTAssertEqual(HermesPluginInstaller.configRemovingPlugin(crlf), "plugins:\r\n  enabled:\r\n    - alpha\r\nmodel: x\r\n")
        XCTAssertEqual(
            HermesPluginInstaller.configRemovingPlugin("plugins:\n  enabled: [masko-agent, 'b']  # c\n"),
            "plugins:\n  enabled: ['b']  # c\n"
        )
    }

    /// PROVED: install stages and backs up beside the plugins folder, so no
    /// crash point leaves a second copy where Hermes loads plugins.
    func testI20_InstallNeverStagesInsideThePluginsFolder() {
        let plugins = HermesPluginInstaller.hermesPluginsDir
        let paths = HermesPluginInstaller.installStagingPaths(pluginsDir: plugins)
        for path in [paths.temp, paths.backup] {
            XCTAssertFalse(path.hasPrefix(plugins + "/"), path)
            XCTAssertEqual((path as NSString).deletingLastPathComponent, (plugins as NSString).deletingLastPathComponent)
        }
    }

    // MARK: - I21: the server refuses before routing, never with 403

    private static let routeTable: [(method: String, path: String)] = [
        ("GET", "/health"), ("POST", "/health"), ("POST", "/hook"), ("GET", "/hook"),
        ("POST", "/mcp"), ("GET", "/mcp"), ("POST", "/mcp?session=1"),
        ("POST", "/v1/hermes/events"), ("POST", "/v1/hermes/interactions"),
        ("POST", "/v1/opencode/events"), ("POST", "/v1/opencode/interactions"),
        ("GET", "/v1/debug/sessions"), ("GET", "/v1/debug/desktop-state"),
        ("POST", "/v1/debug/surface-command"), ("POST", "/v1/debug/interaction-response"),
        ("POST", "/v1/debug/raw-input"), ("POST", "/v1/debug/connection-doctor/report"),
        ("POST", "/v1/debug/crash-test"), ("POST", "/dev/mascots/install"), ("POST", "/dev/mascots/remove"),
    ]

    private func startServer() async throws -> UInt16 {
        LocalServer.setRuntimePortDirectoryForTesting(sandbox.directory)
        let server = LocalServer()
        let port = UInt16(49_300 + Int(ProcessInfo.processInfo.processIdentifier % 300))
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

    /// PROVED for the bound: every route in the table plus 20 random paths
    /// (2 methods each), times no token, a wrong token of the right length,
    /// and the right token with `Origin: null`: the status is one of
    /// 400/401/404/405/421, never 200, 202 or 403, except an open GET /health.
    func testI21_EveryRouteButHealthNeedsTheTokenAndBrowsersAreRefused() async throws {
        let port = try await startServer()
        var gen = Gen(seed: 0x21)
        var routes = Self.routeTable
        for _ in 0..<20 {
            let path = "/" + gen.array(1...3) { $0.identifier() }.joined(separator: "/")
            routes.append(("GET", path))
            routes.append(("POST", gen.bool() ? "/v1/" + path.dropFirst() : path))
        }
        let right = "Bearer \(HTTPToken.current)"
        let wrong = "Bearer " + String(repeating: "x", count: HTTPToken.current.count)
        let modes: [(name: String, headers: String)] = [
            ("no token", ""),
            ("wrong token", "Authorization: \(wrong)\r\n"),
            ("token from a page", "Authorization: \(right)\r\nOrigin: null\r\n"),
        ]
        for route in routes {
            for mode in modes {
                let body = route.method == "POST" ? "{}" : ""
                let length = route.method == "POST" ? "Content-Length: \(body.utf8.count)\r\n" : ""
                let response = try await RawHTTP.send(
                    port: port,
                    "\(route.method) \(route.path) HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\n\(mode.headers)\(length)\r\n\(body)"
                )
                let status = Int(response.split(separator: " ").dropFirst().first ?? "") ?? -1
                let openHealth = route.method == "GET" && route.path == "/health" && mode.name != "token from a page"
                if openHealth {
                    XCTAssertEqual(status, 200, "\(route) \(mode.name)")
                } else {
                    XCTAssertTrue([400, 401, 404, 405, 421].contains(status), "\(route) \(mode.name): \(response.prefix(80))")
                }
            }
        }
    }

    /// PROVED for the table: /hook (framer headers) and /v1 (its own header
    /// scan) read the same Authorization value when a request sends two.
    func testI21_HookAndV1ReadTheSameAuthorizationHeader() throws {
        let server = LocalServer()
        let pairs = [
            ("Authorization: Bearer a", "Authorization: Bearer b"),
            ("authorization: Bearer a", "AUTHORIZATION: Bearer b"),
            ("Authorization:Bearer a", "Authorization: Bearer b"),
            ("Authorization:   Bearer a  ", "authorization: Bearer b"),
            ("X-Authorization: c", "Authorization: Bearer b"),
        ]
        for (first, second) in pairs {
            let text = "POST /hook HTTP/1.1\r\nHost: 127.0.0.1\r\n\(first)\r\n\(second)\r\nContent-Length: 0\r\n\r\n"
            guard case .complete(let request) = LocalHTTPRequestFramer.frame(Data(text.utf8)) else {
                return XCTFail("did not frame \(first)")
            }
            XCTAssertEqual(request.header("authorization"), server.extractAuthorizationHeader(request.headerBlock), first)
        }
    }

    private enum Frame: Equatable {
        case needMore, complete(LocalHTTPRequest), reject(String)
        init(_ result: LocalHTTPRequestFramer.Result) {
            switch result {
            case .needMore: self = .needMore
            case .complete(let request): self = .complete(request)
            case .reject(let status, _): self = .reject(status)
            }
        }
    }

    private static let smallLimits = LocalHTTPRequestFramer.Limits(maxHeaderBytes: 64, maxBodyBytes: 32)

    private static func request(_ g: inout Gen) -> [UInt8] {
        if g.bool(0.15) {
            let alphabet: [UInt8] = Array("GET POST /hx:\r\n0123456789Content-Length".utf8)
            return g.array(0...90) { $0.pick(alphabet) }
        }
        let method = g.pick(["GET", "POST", "get", "PUT"])
        var head = "\(method) /\(g.identifier(0...6)) HTTP/1.1\r\n"
        let body = g.string(0...40)
        var headers = g.array(0...3) { g in "X-\(g.identifier(1...4)): \(g.string(0...30))" }
        switch g.int(0..<6) {
        case 0: break
        case 1: headers.append("Content-Length: \(body.utf8.count)"); headers.append("Content-Length: \(body.utf8.count)")
        case 2: headers.append("Content-Length: \(g.pick(["-1", "abc", "+3", "999999"]))")
        default: headers.append("Content-Length: \(body.utf8.count)")
        }
        head += headers.joined(separator: "\r\n") + "\r\n\r\n"
        return Array((head + body).utf8) + g.array(0...4) { $0.pick(Array("xyz\r\n".utf8)) }
    }

    /// HELD on 2000 random inputs (valid requests near the limits, odd
    /// lengths, random bytes), each cut at every prefix length: no trap, and
    /// once a prefix gets a verdict every longer prefix gets the same one.
    func testI21_TheFramerVerdictIsStableAsBytesArrive() {
        forAll(runs: 2000, generate: Self.request) { bytes in
            var verdict: Frame?
            for length in 0...bytes.count {
                let frame = Frame(LocalHTTPRequestFramer.frame(Data(bytes[0..<length]), limits: Self.smallLimits))
                if let verdict {
                    try expectEqual(frame, verdict, "prefix \(length) of \(String(decoding: bytes, as: UTF8.self).debugDescription)")
                } else if frame != .needMore {
                    verdict = frame
                }
                if case .complete(let request) = frame, let length = request.header("content-length") {
                    try expectEqual(request.body.count, Int(length) ?? -1, "body length")
                }
            }
        }
    }

    /// Was COUNTEREXAMPLE, fixed: headers of 64 bytes whose terminator came
    /// in two chunks were refused at "\r\n\r" (67 bytes > 64) and accepted
    /// once the "\n" arrived.
    func testI21_HeadersAtTheLimitSplitInsideTheTerminator() {
        let head = "GET / HTTP/1.1\r\nX: " + String(repeating: "a", count: 64 - 19)
        XCTAssertEqual(head.utf8.count, 64)
        let full = Array((head + "\r\n\r\n").utf8)
        let early = Frame(LocalHTTPRequestFramer.frame(Data(full.dropLast()), limits: Self.smallLimits))
        let late = Frame(LocalHTTPRequestFramer.frame(Data(full), limits: Self.smallLimits))
        XCTAssertEqual(early, .needMore)
        if case .complete = late {} else { XCTFail("\(late)") }
    }

    // MARK: - I22: the token file and the token

    /// PROVED: the whole table of store reads x mirror.
    func testI22_ResolveTable() {
        let reads: [HTTPToken.StoreRead] = [.found("stored"), .notFound, .failed(-25308)]
        for read in reads {
            for mirrored in [nil, "mirror"] as [String?] {
                var generated = 0
                let resolution = HTTPToken.resolve(stored: read, mirrored: mirrored) {
                    generated += 1
                    return "fresh"
                }
                switch read {
                case .found:
                    XCTAssertEqual(resolution, .init(token: "stored", persist: false))
                case .notFound:
                    XCTAssertEqual(resolution, .init(token: "fresh", persist: true))
                case .failed:
                    // A failed read never persists, so it never replaces a stored token.
                    XCTAssertEqual(resolution, .init(token: mirrored ?? "fresh", persist: false))
                }
                XCTAssertEqual(generated, resolution.token == "fresh" ? 1 : 0)
            }
        }
    }

    private func useTokenDirectory() -> URL {
        let directory = sandbox.directory.appendingPathComponent(".masko-agent", isDirectory: true)
        HTTPTokenFile.directoryOverrideForTesting = directory
        return directory
    }

    private static func mode(_ path: String) -> Int {
        var info = stat()
        guard lstat(path, &info) == 0 else { return -1 }
        return Int(info.st_mode & 0o777)
    }

    /// PROVED for the cases: round trip, 0600 file in a 0700 folder, the
    /// launch write leaves exactly the current token, a second write of the same token is a
    /// no-op, and a symlink at the path is replaced, never followed.
    func testI22_TokenFileHoldsTheCurrentTokenPrivately() throws {
        let directory = useTokenDirectory()
        try HTTPTokenFile.write("tok-1")
        XCTAssertEqual(HTTPTokenFile.read(), "tok-1")
        XCTAssertEqual(Self.mode(HTTPTokenFile.path), 0o600)
        XCTAssertEqual(Self.mode(directory.path), 0o700)

        var before = stat()
        lstat(HTTPTokenFile.path, &before)
        try HTTPTokenFile.write("tok-1")
        var after = stat()
        lstat(HTTPTokenFile.path, &after)
        XCTAssertEqual(before.st_ino, after.st_ino, "a write of the same token replaced the file")

        // What LocalAgentLink.prepareForLaunch does first (its second step
        // writes hook-sender into the real home folder, so it is not run here).
        try HTTPTokenFile.writeCurrent()
        XCTAssertEqual(HTTPTokenFile.read(), HTTPToken.current)
        XCTAssertTrue(HTTPTokenFile.isCurrent())

        let target = sandbox.directory.appendingPathComponent("elsewhere")
        try Data("other\n".utf8).write(to: target)
        try FileManager.default.removeItem(at: HTTPTokenFile.url)
        try FileManager.default.createSymbolicLink(at: HTTPTokenFile.url, withDestinationURL: target)
        XCTAssertNil(HTTPTokenFile.read(), "a symlink was followed on read")
        try HTTPTokenFile.write("tok-2")
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "other\n", "a symlink was followed on write")
        XCTAssertEqual(HTTPTokenFile.read(), "tok-2")
        XCTAssertEqual(Self.mode(HTTPTokenFile.path), 0o600)
    }
}
