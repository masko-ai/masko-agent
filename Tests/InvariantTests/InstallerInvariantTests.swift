import Foundation
import XCTest
@testable import masko

/// Invariants I16 to I19: what the hook installers and the MCP registrar
/// do to files other tools share. Pure transforms are driven directly; file
/// steps run in a temporary folder (never the real home).
final class InstallerInvariantTests: PropertySuite {
    private var sandbox: TestSandbox!

    override func setUp() {
        super.setUp()
        sandbox = TestSandbox()
    }

    override func tearDown() {
        // Nil when the suite was skipped before setUp ran.
        sandbox?.cleanup()
        super.tearDown()
    }

    private static func same(_ lhs: Any, _ rhs: Any) -> Bool {
        NSArray(array: [lhs]).isEqual(NSArray(array: [rhs]))
    }

    // MARK: - I16: JSON hook settings

    private typealias Config = HookInstaller.AgentConfig

    private func relocated(_ agent: Config) -> Config {
        Config(
            id: agent.id, displayName: agent.displayName,
            settingsPath: sandbox.directory.appendingPathComponent("settings-\(UUID().uuidString).json").path,
            events: agent.events, blockingEvents: agent.blockingEvents, extraArgs: agent.extraArgs,
            supportsAsyncFlag: agent.supportsAsyncFlag, schema: agent.schema
        )
    }

    private static let agents = [HookInstaller.claude, HookInstaller.codex, HookInstaller.cursor]

    private static let foreignCommandPool = [
        "/company/policy-check",
        NSHomeDirectory() + "/.masko-desktop/hooks/hook-sender --source claude-code",
        "/usr/bin/true --flag",
    ]

    /// Settings with no Masko Agent hook, no empty container, and the
    /// `version` key a direct-hooks file needs: the files uninstall can give
    /// back exactly.
    private static func cleanSettings(for agent: Config, _ g: inout Gen) -> [String: Any] {
        var settings: [String: Any] = [:]
        for _ in 0..<g.int(0...2) { settings["key_" + g.identifier()] = g.int(0...99) }
        if agent.schema == .directCommandHooks { settings["version"] = 1 }
        guard g.bool(0.8) else { return settings }
        var hooks: [String: Any] = [:]
        for event in g.subset(Array(agent.events.prefix(4)) + ["CustomEvent"]) {
            hooks[event] = g.array(1...3) { g -> [String: Any] in
                switch agent.schema {
                case .directCommandHooks:
                    return ["command": g.pick(foreignCommandPool)]
                case .nestedCommandHooks:
                    return ["matcher": g.pick(["", "Bash", "Edit|Write"]),
                            "hooks": g.array(1...2) { g in ["type": "command", "command": g.pick(foreignCommandPool)] }]
                }
            }
        }
        if !hooks.isEmpty { settings["hooks"] = hooks }
        return settings
    }

    /// The foreign commands of every event, in order.
    private static func foreignCommands(in settings: [String: Any]) -> [String: [String]] {
        var result: [String: [String]] = [:]
        for (event, value) in settings["hooks"] as? [String: Any] ?? [:] {
            let entries = value as? [[String: Any]] ?? []
            let commands = entries.flatMap { entry in ((entry["hooks"] as? [[String: Any]]) ?? [entry]).compactMap { $0["command"] as? String } }
                .filter { !HookInstaller.isCurrentCommand($0) }
            if !commands.isEmpty { result[event] = commands }
        }
        return result
    }

    /// HELD on 300 random settings for Claude Code, Codex and Cursor, clean
    /// or with Masko Agent already installed and one of its hooks moved into
    /// a foreign group: install is idempotent, foreign hooks keep their
    /// order, other top-level keys stay, and uninstall after install gives
    /// back the clean settings as a JSON value.
    func testI16_JSONHookInstallKeepsForeignHooksAndUninstallRestores() {
        forAll(runs: 300, generate: { g -> (agent: Int, settings: [String: Any], preinstalled: Bool) in
            let agent = g.int(0..<Self.agents.count)
            return (agent, Self.cleanSettings(for: Self.agents[agent], &g), g.bool(0.4))
        }) { input in
            let agent = self.relocated(Self.agents[input.agent])
            let clean = input.settings
            var start = clean
            if input.preinstalled {
                start = HookInstaller.installingHooks(in: clean, agent: agent)
                // Another tool put one of our hooks into its own group.
                if agent.schema == .nestedCommandHooks, var hooks = start["hooks"] as? [String: Any],
                   let event = agent.events.first, var entries = hooks[event] as? [[String: Any]], entries.count >= 2,
                   var first = entries.first, var inner = first["hooks"] as? [[String: Any]] {
                    inner.append(["type": "command", "command": HookInstaller.commandString(for: agent)])
                    first["hooks"] = inner
                    entries[0] = first
                    hooks[event] = entries
                    start["hooks"] = hooks
                }
            }
            let once = HookInstaller.installingHooks(in: start, agent: agent)
            let twice = HookInstaller.installingHooks(in: once, agent: agent)
            try expect(Self.same(once, twice), "install is not idempotent for \(start)")
            try expectEqual(Self.foreignCommands(in: once), Self.foreignCommands(in: clean), "foreign hooks changed")
            for (key, value) in clean where key != "hooks" {
                try expect(once[key].map { Self.same($0, value) } ?? false, "top-level \(key) changed")
            }
            try HookInstaller.writeSettings(once, settingsPath: agent.settingsPath)
            try HookInstaller.uninstall(agent: agent)
            let back = try HookInstaller.readSettings(settingsPath: agent.settingsPath)
            try expect(Self.same(back, clean), "uninstall(install(s)) = \(back), s = \(clean)")
        }
    }

    /// COUNTEREXAMPLES (open), minimal, all value changes on files the agent
    /// still reads the same way, except the last: Cursor {} comes back as
    /// {"version": 1}; {"hooks": {}} comes back as {}; and an event list
    /// holding a non-object element is read as empty, so install drops the
    /// valid foreign entry next to it. Agents reject such a list, so it is
    /// held open.
    func testI16_EdgeFilesThatDoNotRoundTrip() throws {
        let cursor = relocated(HookInstaller.cursor)
        try HookInstaller.writeSettings(HookInstaller.installingHooks(in: [:], agent: cursor), settingsPath: cursor.settingsPath)
        try HookInstaller.uninstall(agent: cursor)
        let cursorBack = try HookInstaller.readSettings(settingsPath: cursor.settingsPath)

        let claude = relocated(HookInstaller.claude)
        try HookInstaller.writeSettings(HookInstaller.installingHooks(in: ["hooks": [String: Any]()], agent: claude), settingsPath: claude.settingsPath)
        try HookInstaller.uninstall(agent: claude)
        let claudeBack = try HookInstaller.readSettings(settingsPath: claude.settingsPath)

        let foreign: [String: Any] = ["matcher": "Bash", "hooks": [["type": "command", "command": "/company/policy-check"]]]
        let mixed = HookInstaller.installingHooks(in: ["hooks": ["PreToolUse": ["note", foreign]]], agent: claude)

        // One expected failure per open bug, so a fix or a new break in any
        // one of them shows.
        XCTExpectFailure("OPEN I16: Cursor {} comes back as {\"version\": 1}") {
            XCTAssertTrue(Self.same(cursorBack, [String: Any]()), "Cursor {} came back as \(cursorBack)")
        }
        XCTExpectFailure("OPEN I16: {\"hooks\": {}} comes back as {}") {
            XCTAssertTrue(Self.same(claudeBack, ["hooks": [String: Any]()]), "{\"hooks\":{}} came back as \(claudeBack)")
        }
        XCTExpectFailure("OPEN I16: a foreign entry next to a non-object entry is dropped") {
            XCTAssertEqual(Self.foreignCommands(in: mixed)["PreToolUse"], ["/company/policy-check"], "a foreign entry was dropped")
        }
    }

    // MARK: - I17: Kimi Code config.toml

    private static let kimiCommand = KimiHookInstaller.commandString

    /// A config.toml made of top-level keys, comments, tables, foreign
    /// [[hooks]] tables (Masko for Mac's included) and blank lines.
    private static func toml(_ g: inout Gen, pieces: [[String]], endings: [String] = ["\n", "\r\n"]) -> String {
        let eol = g.pick(endings)
        let lines = g.array(0...6) { $0.pick(pieces) }.flatMap { $0 }
        guard !lines.isEmpty else { return "" }
        return lines.joined(separator: eol) + String(repeating: eol, count: g.int(0...2))
    }

    private static let kimiPieces: [[String]] = [
        ["model = \"kimi\""],
        ["# a comment"],
        [""],
        ["[tools]", "name = \"x\""],
        ["[[hooks]]", "event = \"Stop\"", "command = \"/usr/bin/other\""],
        ["[[hooks]]", "# Masko Desktop managed Kimi Code hook.", "event = \"PreToolUse\"",
         "command = \"~/.masko-desktop/hooks/hook-sender --source kimi-code\""],
    ]

    /// HELD on 500 random configs, LF or CRLF, with 0 to 2 final line ends:
    /// install is idempotent, keeps the text before it byte for byte, is
    /// recognized as every event, and uninstall after install gives the text
    /// back whenever it ended with a blank line (or was empty).
    func testI17_KimiInstallKeepsEveryForeignByte() {
        forAll(runs: 500, generate: { g in Self.toml(&g, pieces: Self.kimiPieces) }) { text in
            let once = try KimiHookInstaller.installingManagedHooks(in: text, managedCommand: Self.kimiCommand)
            let twice = try KimiHookInstaller.installingManagedHooks(in: once, managedCommand: Self.kimiCommand)
            try expectEqual(twice, once, "install is not idempotent")
            try expect(once.hasPrefix(text), "install changed the text before its tables")
            try expectEqual(try KimiHookInstaller.managedEvents(in: once, managedCommand: Self.kimiCommand),
                            Set(KimiHookInstaller.events), "managed events")
            let back = try KimiHookInstaller.removingManagedHooks(from: once, managedCommand: Self.kimiCommand)
            if text.isEmpty || (text.count >= 2 && text.suffix(2).allSatisfy(\.isNewline)) {
                try expectEqual(back, text, "uninstall did not give the text back")
            }
            try expect(back.hasPrefix(text), "uninstall changed foreign text")
        }
    }

    /// COUNTEREXAMPLE (fixed): a file saved with CRLF line ends. Our tables
    /// were not found, so a second Connect appended a second full set and
    /// every Kimi event fired twice.
    func testI17_CRLFConfigIsRecognized() throws {
        let text = "model = \"kimi\"\n\n"
        // The whole file saved again by an editor with CRLF line ends.
        let crlf = try KimiHookInstaller.installingManagedHooks(in: text, managedCommand: Self.kimiCommand)
            .replacingOccurrences(of: "\n", with: "\r\n")
        XCTAssertEqual(try KimiHookInstaller.managedEvents(in: crlf, managedCommand: Self.kimiCommand), Set(KimiHookInstaller.events))
        XCTAssertEqual(try KimiHookInstaller.removingManagedHooks(from: crlf, managedCommand: Self.kimiCommand),
                       text.replacingOccurrences(of: "\n", with: "\r\n"))
        XCTAssertEqual(try KimiHookInstaller.installingManagedHooks(in: crlf, managedCommand: Self.kimiCommand),
                       try KimiHookInstaller.installingManagedHooks(in: text.replacingOccurrences(of: "\n", with: "\r\n"), managedCommand: Self.kimiCommand),
                       "a second Connect added a second set")
    }

    /// COUNTEREXAMPLES (open), minimal: "a = 1" (no final line end) comes
    /// back as "a = 1\n\n"; and a comment another tool wrote between our
    /// last table and its own header is removed with our table.
    func testI17_EdgeTextsThatDoNotRoundTrip() throws {
        let plain = try KimiHookInstaller.removingManagedHooks(
            from: try KimiHookInstaller.installingManagedHooks(in: "a = 1", managedCommand: Self.kimiCommand),
            managedCommand: Self.kimiCommand
        )
        let installed = try KimiHookInstaller.installingManagedHooks(in: "", managedCommand: Self.kimiCommand)
        let tail = "# other tool\n[[hooks]]\nevent = \"Stop\"\ncommand = \"/usr/bin/other\"\n"
        let removed = try KimiHookInstaller.removingManagedHooks(from: installed + tail, managedCommand: Self.kimiCommand)
        XCTExpectFailure("OPEN I17: a text without a final line end gets separators") {
            XCTAssertEqual(plain, "a = 1")
        }
        XCTExpectFailure("OPEN I17: a neighbor's comment is removed with our table") {
            XCTAssertEqual(removed, tail)
        }
    }

    // MARK: - I18: Grok Build

    private static let grokPieces: [[String]] = [
        ["model = \"grok\""],
        ["# a comment"],
        [""],
        ["[cli]"],
        ["[ cli ]", "theme = \"dark\""],
        ["[cli] # main settings", "theme = \"dark\""],
        ["[cli.sub]", "x = 1"],
        ["[other]", "y = 2"],
    ]

    private static func headerCount(_ text: String) -> Int {
        text.split(whereSeparator: \.isNewline).filter { line in
            let code = line.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)[0]
            return code.filter { $0 != " " && $0 != "\t" } == "[cli]"
        }.count
    }

    /// HELD on 500 random config.toml texts, LF or CRLF: enabling the leader
    /// is idempotent, reads back as on, keeps every original line in order,
    /// and never adds a second [cli] table (fixed for `[ cli ]` and for a
    /// header on the last line with no line end).
    func testI18_EnablingTheLeaderKeepsTheFileValid() {
        forAll(runs: 500, generate: { g in Self.toml(&g, pieces: Self.grokPieces) }) { text in
            let headers = Self.headerCount(text)
            let once = try GrokHookInstaller.enablingLeaderMode(in: text)
            try expectEqual(try GrokHookInstaller.enablingLeaderMode(in: once), once, "not idempotent")
            try expectEqual(GrokHookInstaller.leaderSetting(in: once), true, "the leader does not read as on")
            try expectEqual(Self.headerCount(once), max(1, headers), "[cli] tables")
            var remaining = once.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)[...]
            for line in text.split(whereSeparator: \.isNewline) {
                guard let index = remaining.firstIndex(of: line) else {
                    throw PropertyFailure(message: "line \(line) lost or reordered in \(once)")
                }
                remaining = remaining[(index + 1)...]
            }
        }
        XCTAssertThrowsError(try GrokHookInstaller.enablingLeaderMode(in: "[cli]\nuse_leader = false\n"))
    }

    private func withGrokHome(_ body: (String) throws -> Void) rethrows {
        let previous = ProcessInfo.processInfo.environment["GROK_HOME"]
        let home = sandbox.directory.appendingPathComponent("grok").path
        setenv("GROK_HOME", home, 1)
        defer {
            if let previous { setenv("GROK_HOME", previous, 1) } else { unsetenv("GROK_HOME") }
        }
        try body(home)
    }

    private static func grokHookFile(events: [String], command: String) throws -> Data {
        let hooks = Dictionary(uniqueKeysWithValues: events.map { event in
            (event, [["hooks": [["type": "command", "command": command, "timeout": 5]]]])
        })
        return try JSONSerialization.data(withJSONObject: ["hooks": hooks], options: [.prettyPrinted, .sortedKeys])
    }

    /// COUNTEREXAMPLE (fixed): a release that adds a Grok event. The older
    /// file of ours did not pass isRegistered, so install refused it as a
    /// "non-Masko hook" and uninstall left it (hooks kept firing). PROVED for
    /// every older file missing one event, and for a foreign file.
    func testI18_AnOlderHookFileOfOursIsStillOurs() throws {
        try withGrokHome { home in
            let path = GrokHookInstaller.hooksPath
            XCTAssertTrue(path.hasPrefix(home))
            try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            for missing in GrokHookInstaller.events {
                let older = GrokHookInstaller.events.filter { $0 != missing }
                try Self.grokHookFile(events: older, command: GrokHookInstaller.commandString).write(to: URL(fileURLWithPath: path))
                XCTAssertFalse(GrokHookInstaller.isRegistered())
                XCTAssertTrue(GrokHookInstaller.ownsHookFile(), "an older file without \(missing) is not ours")
                try GrokHookInstaller.uninstall()
                XCTAssertFalse(FileManager.default.fileExists(atPath: path), "uninstall left the older file without \(missing)")
            }
            let foreign = try Self.grokHookFile(events: GrokHookInstaller.events, command: "/usr/local/bin/other-tool")
            try foreign.write(to: URL(fileURLWithPath: path))
            XCTAssertFalse(GrokHookInstaller.ownsHookFile())
            try GrokHookInstaller.uninstall()
            XCTAssertEqual(FileManager.default.contents(atPath: path), foreign, "uninstall touched another tool's file")
        }
    }

    /// COUNTEREXAMPLES (open), minimal: uninstall never takes back the
    /// `use_leader = true` lines install added to config.toml; and a config
    /// that sets cli through a dotted key (`cli.theme = "dark"`) gets a
    /// second cli table, which TOML rejects.
    func testI18_EdgesThatStayOpen() throws {
        try withGrokHome { home in
            let config = GrokHookInstaller.configPath
            try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
            let original = "model = \"grok\"\n"
            try Data(try GrokHookInstaller.enablingLeaderMode(in: original).utf8).write(to: URL(fileURLWithPath: config))
            try GrokHookInstaller.uninstall()
            let after = try String(contentsOfFile: config, encoding: .utf8)
            let dotted = try GrokHookInstaller.enablingLeaderMode(in: "cli.theme = \"dark\"\n")
            XCTExpectFailure("OPEN I18: use_leader is kept after uninstall") {
                XCTAssertEqual(after, original)
            }
            XCTExpectFailure("OPEN I18: dotted cli keys get a second cli table (invalid TOML)") {
                XCTAssertEqual(Self.headerCount(dotted), 0, "a [cli] table next to dotted cli keys: \(dotted)")
            }
        }
    }

    // MARK: - I19: the MCP registrar

    private func registrar(home: String) -> MascotMCPRegistrar {
        MascotMCPRegistrar(
            homeDirectory: home, environment: [:], bridgePath: "/opt/masko test/bin/masko-agent-mcp",
            requiresInstalledBridge: false, claudeExecutable: { nil }, runCommand: { _, _ in 1 }
        )
    }

    private static func path(of format: MascotMCPRegistrar.ConfigFormat) -> String {
        switch format {
        case let .claudeUserJSON(path), let .mcpServersJSON(path), let .mcpServersTOML(path),
             let .openCodeJSON(path), let .hermesYAML(path):
            return path
        }
    }

    private enum Initial { case absent, text(String) }

    private enum Expected {
        /// Unregister gives back these bytes.
        case bytes
        /// Unregister gives back the same JSON value.
        case value
        /// Register throws, and nothing changes.
        case refused
    }

    private static func cases(for target: AgentConnectionTarget) -> [(Initial, Expected)] {
        switch target {
        case .codex, .grokBuild:
            return [
                (.text(""), .bytes), (.text("model = \"x\"\n"), .bytes), (.text("model = \"x\"\n\n\n"), .bytes),
                (.text("[mcp_servers.docs]\ncommand = \"docs\"\n"), .bytes),
                (.text("a = 1\r\n[mcp_servers.docs]\r\ncommand = \"d\"\r\n"), .bytes),
                (.text("[mcp_servers.masko-agent]\ncommand = \"other\"\n"), .refused),
                (.text("[mcp_servers]\r\nmasko-agent = { command = \"x\" }\r\n"), .refused),
            ]
        case .hermes:
            return [
                (.text(""), .bytes), (.text("model: x\n"), .bytes), (.text("model: x\n\n\n"), .bytes),
                (.text("mcp_servers:\n  docs:\n    command: d\n"), .refused),
                (.text("mcp_servers :\n  docs: {}\n"), .refused),
                (.text("model: x\r\nmcp_servers:\r\n  d: {}\r\n"), .refused),
            ]
        case .claudeCode, .cursor, .kimiCode:
            return [
                (.text("{\"mcpServers\":{\"docs\":{\"command\":\"d\"}},\"x\":1}"), .value),
                (.text("{\"mcpServers\":{\"masko-agent\":{\"command\":\"/other\"}}}"), .refused),
            ]
        case .openCode:
            return [
                (.absent, .value), (.text("{}"), .value),
                (.text("{\"mcp\":{\"docs\":{\"type\":\"local\",\"command\":[\"d\"]}},\"theme\":\"x\"}"), .value),
                (.text("{\"mcp\":{\"masko-agent\":{\"type\":\"local\",\"command\":[\"/other\"]}}}"), .refused),
            ]
        }
    }

    private func checkRegistrar(_ target: AgentConnectionTarget, _ initial: Initial, _ expected: Expected) throws {
        let home = sandbox.directory.appendingPathComponent("home-\(UUID().uuidString)").path
        let registrar = registrar(home: home)
        let path = Self.path(of: registrar.configFormat(for: target))
        var before: Data?
        if case let .text(text) = initial {
            try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            before = Data(text.utf8)
            try before!.write(to: URL(fileURLWithPath: path))
        }
        if case .refused = expected {
            XCTAssertThrowsError(try registrar.registerMascotMCP(for: target), "\(target) \(initial)")
            XCTAssertEqual(FileManager.default.contents(atPath: path), before, "\(target): a refused register changed the file")
            return
        }
        XCTAssertEqual(try registrar.registerMascotMCP(for: target), .registered, "\(target) \(initial)")
        let registered = FileManager.default.contents(atPath: path)
        XCTAssertEqual(try registrar.registerMascotMCP(for: target), .alreadyRegistered, "\(target) \(initial)")
        XCTAssertEqual(FileManager.default.contents(atPath: path), registered, "\(target): a second register rewrote the file")
        XCTAssertTrue(try registrar.isMascotMCPRegistered(for: target))
        XCTAssertEqual(try registrar.unregisterMascotMCP(for: target), .removed, "\(target) \(initial)")
        let after = FileManager.default.contents(atPath: path) ?? Data()
        switch expected {
        case .bytes:
            XCTAssertEqual(String(decoding: after, as: UTF8.self), String(decoding: before ?? Data(), as: UTF8.self), "\(target) \(initial)")
        case .value:
            let back = try JSONSerialization.jsonObject(with: after)
            let original: Any = try before.map { try JSONSerialization.jsonObject(with: $0) } ?? [String: Any]()
            XCTAssertTrue(Self.same(back, original), "\(target): \(back) != \(original)")
        case .refused:
            break
        }
    }

    /// PROVED for the 7 targets x their listed starting files (empty, with
    /// and without blank lines, foreign servers, CRLF, a foreign
    /// "masko-agent" entry, and Hermes `mcp_servers :`): a second register
    /// rewrites nothing, unregister after register gives the file back
    /// (bytes for TOML and YAML, value for JSON), and a foreign entry is
    /// refused with the file unchanged. Fixed on the way: the TOML and YAML
    /// removal dropped every final blank line, and `mcp_servers :` or a CRLF
    /// file hid Hermes' own servers, so a second top-level key was added.
    func testI19_RegisterIsIdempotentAndUnregisterRestores() throws {
        for target in AgentConnectionTarget.allCases {
            for (initial, expected) in Self.cases(for: target) {
                try checkRegistrar(target, initial, expected)
            }
        }
    }

    /// HELD on 200 random TOML and YAML files that end with 1 to 3 line
    /// ends: unregister after register gives the bytes back.
    func testI19_TextBlocksRoundTripByteForByte() {
        forAll(runs: 200, generate: { g -> (target: AgentConnectionTarget, text: String) in
            let target = g.pick([AgentConnectionTarget.codex, .grokBuild, .hermes])
            let lines = target == .hermes
                ? g.array(1...4) { $0.pick(["model: x", "# note", "", "other:", "  a: 1"]) }
                : g.array(1...4) { $0.pick(["model = \"x\"", "# note", "", "[mcp_servers.docs]", "command = \"d\""]) }
            return (target, lines.joined(separator: "\n") + String(repeating: "\n", count: g.int(1...3)))
        }) { input in
            try self.checkRegistrar(input.target, .text(input.text), .bytes)
        }
    }

    /// COUNTEREXAMPLES (open), minimal: a TOML or YAML file with no final
    /// line end comes back with one; an absent file comes back empty; a
    /// JSON file without servers comes back with an empty server map; and a
    /// config another tool rewrote without our comment lines keeps an entry
    /// that register then refuses forever.
    func testI19_EdgeFilesThatDoNotRoundTrip() throws {
        let home = sandbox.directory.appendingPathComponent("edges").path
        let registrar = registrar(home: home)
        let toml = Self.path(of: registrar.configFormat(for: .codex))
        try FileManager.default.createDirectory(atPath: (toml as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try "a = 1".write(toFile: toml, atomically: true, encoding: .utf8)
        try registrar.registerMascotMCP(for: .codex)
        try registrar.unregisterMascotMCP(for: .codex)
        let noFinalNewline = try String(contentsOfFile: toml, encoding: .utf8)

        let yaml = Self.path(of: registrar.configFormat(for: .hermes))
        try registrar.registerMascotMCP(for: .hermes)
        try registrar.unregisterMascotMCP(for: .hermes)
        let absentExists = FileManager.default.fileExists(atPath: yaml)

        let json = Self.path(of: registrar.configFormat(for: .cursor))
        try FileManager.default.createDirectory(atPath: (json as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try "{}".write(toFile: json, atomically: true, encoding: .utf8)
        try registrar.registerMascotMCP(for: .cursor)
        try registrar.unregisterMascotMCP(for: .cursor)
        let jsonBack = try JSONSerialization.jsonObject(with: FileManager.default.contents(atPath: json) ?? Data())

        try registrar.registerMascotMCP(for: .codex)
        let stripped = try String(contentsOfFile: toml, encoding: .utf8)
            .split(separator: "\n").filter { !$0.hasPrefix("# ") }.joined(separator: "\n") + "\n"
        try stripped.write(toFile: toml, atomically: true, encoding: .utf8)
        let refusedForever = (try? registrar.registerMascotMCP(for: .codex)) == nil

        XCTExpectFailure("OPEN I19: a text without a final line end does not come back") {
            XCTAssertEqual(noFinalNewline, "a = 1")
        }
        XCTExpectFailure("OPEN I19: an absent file is left behind") {
            XCTAssertFalse(absentExists)
        }
        XCTExpectFailure("OPEN I19: an empty server map is left behind") {
            XCTAssertTrue(Self.same(jsonBack, [String: Any]()), "\(jsonBack)")
        }
        XCTExpectFailure("OPEN I19: register is refused forever once another tool strips our markers") {
            XCTAssertFalse(refusedForever)
        }
    }
}
