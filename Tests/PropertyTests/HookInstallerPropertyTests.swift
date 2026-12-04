import Foundation
import XCTest
@testable import masko

/// Rules of hook installation, checked on generated settings files.
final class HookInstallerPropertyTests: PropertySuite {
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

    private typealias Config = HookInstaller.AgentConfig
    private static let bin = HookInstaller.binaryPath

    private var agents: [Config] { [HookInstaller.claude, HookInstaller.codex, HookInstaller.cursor] }

    private func relocated(_ agent: Config, to path: String) -> Config {
        Config(
            id: agent.id,
            displayName: agent.displayName,
            settingsPath: path,
            events: agent.events,
            blockingEvents: agent.blockingEvents,
            extraArgs: agent.extraArgs,
            supportsAsyncFlag: agent.supportsAsyncFlag,
            schema: agent.schema
        )
    }

    private func freshPath() -> String {
        sandbox.directory.appendingPathComponent("settings-\(UUID().uuidString).json").path
    }

    // MARK: - Generators

    /// Ownership as the rule states it, written independently of the code.
    private static func ownedByRule(_ command: String?) -> Bool {
        guard let command else { return false }
        let quoted = HookInstaller.shellEscaped(bin)
        return command == bin || command.hasPrefix(bin + " ") || command == quoted || command.hasPrefix(quoted + " ")
    }

    private static func foreignCommand(_ g: inout Gen) -> String {
        let candidates = [
            "/company/policy-check",
            NSHomeDirectory() + "/.masko-desktop/hooks/hook-sender --source claude-code",
            "~/.masko-desktop/hooks/hook-sender.sh",
            bin + "2",
            bin + ".sh --source claude-code",
            "echo " + bin,
            "/opt" + bin,
            g.nastyString(1...24),
        ]
        let command = jsonSafe(g.pick(candidates))
        return ownedByRule(command) ? "/usr/bin/true" : command
    }

    /// A JSON leaf that survives a write and read unchanged.
    private static func leaf(_ g: inout Gen) -> Any {
        switch g.int(0..<4) {
        case 0: return g.int(-50...50)
        case 1: return g.bool()
        case 2: return NSNull()
        default: return jsonSafe(g.nastyString())
        }
    }

    /// JSONSerialization drops a leading U+FEFF from strings it reads, so
    /// generated file content leaves that one character out.
    private static func jsonSafe(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{FEFF}", with: "")
    }

    private static func ownedHook(_ agent: Config, _ g: inout Gen) -> [String: Any] {
        var hook: [String: Any] = ["type": "command", "command": HookInstaller.commandString(for: agent)]
        if g.bool(0.3) { hook["command"] = bin }
        if g.bool(0.3) { hook["timeout"] = g.int(1...30) }
        return hook
    }

    private static func foreignHook(_ g: inout Gen) -> [String: Any] {
        var hook: [String: Any] = ["type": "command", "command": foreignCommand(&g)]
        if g.bool(0.4) { hook[g.identifier()] = leaf(&g) }
        return hook
    }

    private static func entries(for agent: Config, _ g: inout Gen) -> [[String: Any]] {
        g.array(0...4) { g -> [String: Any] in
            switch agent.schema {
            case .directCommandHooks:
                return g.bool(0.4) ? ownedHook(agent, &g) : foreignHook(&g)
            case .nestedCommandHooks:
                var group: [String: Any] = [
                    "hooks": g.array(1...4) { g in g.bool(0.4) ? ownedHook(agent, &g) : foreignHook(&g) }
                ]
                if g.bool(0.7) { group["matcher"] = jsonSafe(g.pick(["", "Bash", "Edit|Write", g.nastyString(0...6)])) }
                if g.bool(0.3) { group[g.identifier()] = leaf(&g) }
                if g.bool(0.1) { group.removeValue(forKey: "hooks") }
                return group
            }
        }
    }

    private static func settings(for agent: Config, _ g: inout Gen) -> [String: Any] {
        var settings: [String: Any] = [:]
        for _ in 0..<g.int(0...3) { settings[g.identifier()] = leaf(&g) }
        guard g.bool(0.9) else { return settings }
        var hooks: [String: Any] = [:]
        let keys = agent.events + HookInstaller.retiredEvents + ["CustomEvent", "beforeReadFile"]
        for key in g.subset(keys) {
            hooks[key] = entries(for: agent, &g)
        }
        settings["hooks"] = hooks
        return settings
    }

    /// The rule's own model of removing Masko's hooks from one event list.
    private static func withoutOwned(_ list: [[String: Any]], _ schema: Config.Schema) -> [[String: Any]] {
        list.compactMap { entry in
            switch schema {
            case .directCommandHooks:
                return ownedByRule(entry["command"] as? String) ? nil : entry
            case .nestedCommandHooks:
                guard let hooks = entry["hooks"] as? [[String: Any]] else { return entry }
                let foreign = hooks.filter { !ownedByRule($0["command"] as? String) }
                if foreign.count == hooks.count { return entry }
                if foreign.isEmpty { return nil }
                var kept = entry
                kept["hooks"] = foreign
                return kept
            }
        }
    }

    private static func same(_ lhs: Any?, _ rhs: Any?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil): return true
        case let (l?, r?): return NSArray(array: [l]).isEqual(NSArray(array: [r]))
        default: return false
        }
    }

    private static func ownedCount(_ list: Any?) -> Int {
        guard let list = list as? [[String: Any]] else { return 0 }
        return list.reduce(0) { count, entry in
            let inner = (entry["hooks"] as? [[String: Any]]) ?? [entry]
            return count + inner.filter { ownedByRule($0["command"] as? String) }.count
        }
    }

    private func read(_ path: String) throws -> [String: Any] {
        try HookInstaller.readSettings(settingsPath: path)
    }

    // MARK: - Properties

    // HOOK-01 (masko-desktop ba851cc, v0.40.2): WorktreeCreate hooks broke every Claude worktree.
    func testRetiredEventsNeverKeepAMaskoHookAndKeepForeignOnes() {
        forAll(generate: { g -> (Int, [String: Any]) in
            let index = g.int(0..<3)
            return (index, Self.settings(for: self.agents[index], &g))
        }) { index, original in
            let agent = self.relocated(self.agents[index], to: self.freshPath())
            try expect(Set(agent.events).isDisjoint(with: HookInstaller.retiredEvents), "agent registers a retired event")
            let installed = HookInstaller.installingHooks(in: original, agent: agent)
            try HookInstaller.writeSettings(original, settingsPath: agent.settingsPath)
            try HookInstaller.uninstall(agent: agent)
            let uninstalled = try self.read(agent.settingsPath)
            let originalHooks = original["hooks"] as? [String: Any] ?? [:]
            for result in [installed, uninstalled] {
                let hooks = result["hooks"] as? [String: Any] ?? [:]
                for event in HookInstaller.retiredEvents {
                    try expectEqual(Self.ownedCount(hooks[event]), 0, "Masko hook left under \(event)")
                    let expected = Self.withoutOwned(originalHooks[event] as? [[String: Any]] ?? [], agent.schema)
                    let kept = hooks[event] as? [[String: Any]] ?? []
                    try expect(Self.same(expected, kept), "foreign entries under \(event) changed: \(kept)")
                    if expected.isEmpty { try expect(hooks[event] == nil, "empty \(event) left behind") }
                }
            }
        }
    }

    // HOOK-02 (masko-desktop 6d4fb13, v0.38.1): an update removed the user's hooks sharing a group with Masko's.
    func testInstallThenUninstallKeepsEveryForeignHookAndGroupField() {
        forAll(generate: { g -> (Int, [String: Any]) in
            let index = g.int(0..<3)
            return (index, Self.settings(for: self.agents[index], &g))
        }) { index, original in
            let agent = self.relocated(self.agents[index], to: self.freshPath())
            let installed = HookInstaller.installingHooks(in: original, agent: agent)
            try HookInstaller.writeSettings(installed, settingsPath: agent.settingsPath)
            try HookInstaller.uninstall(agent: agent)
            let result = try self.read(agent.settingsPath)

            for (key, value) in original where key != "hooks" {
                try expect(Self.same(value, result[key]), "top-level \(key) changed")
            }
            let originalHooks = original["hooks"] as? [String: Any] ?? [:]
            let hooks = result["hooks"] as? [String: Any] ?? [:]
            let managed = Set(agent.events + HookInstaller.retiredEvents)
            for key in Set(originalHooks.keys).union(hooks.keys) {
                guard managed.contains(key) else {
                    try expect(Self.same(originalHooks[key], hooks[key]), "unmanaged event \(key) changed")
                    continue
                }
                let expected = Self.withoutOwned(originalHooks[key] as? [[String: Any]] ?? [], agent.schema)
                if expected.isEmpty {
                    try expect(hooks[key] == nil, "\(key) kept although only Masko hooks were there")
                } else {
                    try expect(Self.same(expected, hooks[key]), "\(key): \(hooks[key] ?? "nil") != \(expected)")
                }
            }
        }
    }

    // HOOK-03 (masko-desktop 6d4fb13, v0.38.1): substring ownership matched unrelated commands.
    func testOwnershipMatchesOnlyTheExactBinaryFollowedByArguments() {
        let quoted = HookInstaller.shellEscaped(Self.bin)
        forAll(runs: 400, generate: { g -> (String, Bool) in
            let args = g.array(0...3) { g in g.nastyString(1...8) }.joined(separator: " ")
            switch g.int(0..<9) {
            case 0: return (Self.bin, true)
            case 1: return (quoted, true)
            case 2: return (Self.bin + " " + args, true)
            case 3: return (quoted + " " + args, true)
            case 4:
                let suffix = g.string(1...6, from: Gen.alphanumeric + [".", "-", "_", "/", "'", "\""])
                return (Self.bin + suffix + (g.bool() ? " " + args : ""), false)
            case 5: return (g.nastyString(1...6).replacingOccurrences(of: " ", with: "") + Self.bin, false)
            case 6: return (g.nastyString(0...6) + " " + Self.bin + " " + args, false)
            case 7:
                let other = NSHomeDirectory() + "/.masko-desktop/hooks/hook-sender"
                return (g.bool() ? other : other + " --source " + g.identifier(), false)
            default:
                let text = g.nastyString(0...30)
                return (text, Self.ownedByRule(text))
            }
        }) { command, expected in
            try expectEqual(HookInstaller.isCurrentCommand(command), expected, "for \(command.debugDescription)")
        }
    }

    // HOOK-04 (masko-desktop 6d4fb13, v0.38.1): SessionStart's own `source` field was read as the agent.
    func testEveryHookCommandCarriesItsAgentSourceTag() throws {
        var configs = agents
        var g = Gen(seed: PropertySeeds.standard[0])
        configs += (0..<20).map { _ in HookInstaller.claudeConfig(configDir: g.path()) }
        let commands = configs.map(HookInstaller.commandString(for:))
            + ["kimi-code", "grok-build"].map(HookInstaller.command(source:))
        let ids = configs.map(\.id) + ["kimi-code", "grok-build"]
        let argvs = try ShellProbe.words(of: commands)
        XCTAssertEqual(argvs.count, commands.count, "the shell could not read every command")
        for (argv, id) in zip(argvs, ids) {
            XCTAssertEqual(argv, [Self.bin, "--source", id])
        }
    }

    // HOOK-05 (masko-desktop 6d4fb13 and 65fab3b, v0.38.1): launch sync and Repair re-enabled disconnected agents.
    func testLaunchSyncAndRepairOnlyTouchConnectedAgents() {
        forAll(generate: { g in
            (claude: g.bool(), claudeDisabled: g.bool(), codex: g.bool(), cursor: g.bool(), extras: g.int(0...3),
             doctor: AgentConnectionTarget.allCases.map { ($0, g.bool(), g.bool()) })
        }) { input in
            let extras = (0..<input.extras).map { HookInstaller.claudeConfig(configDir: "/tmp/account-\($0)") }
            let targets = HookInstaller.launchSyncTargets(
                claudeRegistered: input.claude,
                claudeDisabled: input.claudeDisabled,
                codexRegistered: input.codex,
                cursorRegistered: input.cursor,
                extraClaudeConfigs: extras
            )
            let paths = targets.map(\.settingsPath)
            try expectEqual(paths.contains(HookInstaller.claude.settingsPath), input.claude && !input.claudeDisabled, "Claude")
            try expectEqual(paths.contains(HookInstaller.codex.settingsPath), input.codex, "Codex")
            try expectEqual(paths.contains(HookInstaller.cursor.settingsPath), input.cursor, "Cursor")
            try expectEqual(Array(paths.suffix(extras.count)), extras.map(\.settingsPath), "extra accounts")
            for (target, connected, disconnected) in input.doctor {
                let repaired = ConnectionDoctor.connectionIntended(target, connected: connected, explicitlyDisconnected: disconnected)
                if disconnected { try expect(!repaired, "repair touches disconnected \(target)") }
                if !connected { try expect(!repaired, "repair connects unused \(target)") }
            }
        }
    }

    // HOOK-06 (masko-desktop 65fab3b, v0.26.9): an unparsable settings file was overwritten.
    func testUnreadableSettingsThrowAndStayByteEqual() {
        forAll(generate: { g -> Data in
            switch g.int(0..<5) {
            case 0: return Data((0..<g.int(1...64)).map { _ in UInt8(g.int(0...255)) })
            case 1: return Data("[\(g.int(0...9)), \"\(g.identifier())\"]".utf8)
            case 2: return Data(g.pick(["null", "true", "42", "\"text\"", " ", "\n"]).utf8)
            case 3:
                let full = "{\"hooks\": {\"\(g.identifier())\": [], \"model\": \"\(g.identifier())\"}}"
                return Data(full.prefix(g.int(1..<full.count)).utf8)
            default: return Data(("{" + g.nastyString(1...20)).utf8)
            }
        }) { content in
            if let parsed = try? JSONSerialization.jsonObject(with: content), parsed is [String: Any] { return }
            let path = self.freshPath()
            try content.write(to: URL(fileURLWithPath: path))
            do {
                _ = try HookInstaller.readSettings(settingsPath: path)
                throw PropertyFailure(message: "readSettings accepted a non-object file")
            } catch is HookInstaller.InstallError {}
            try expectEqual(try Data(contentsOf: URL(fileURLWithPath: path)), content, "file changed")
        }
        XCTAssertTrue(try HookInstaller.readSettings(settingsPath: freshPath()).isEmpty)
        let empty = freshPath()
        FileManager.default.createFile(atPath: empty, contents: Data())
        XCTAssertTrue(try HookInstaller.readSettings(settingsPath: empty).isEmpty)
    }

    // HOOK-07 (masko-desktop 65fab3b, v0.26.9): settings were rewritten non-atomically, without backup, every launch.
    func testSettingsWritesAreIdempotentAndBackUpThePreviousContent() {
        forAll(runs: 120, generate: { g in
            (Self.settings(for: HookInstaller.claude, &g), Self.settings(for: HookInstaller.cursor, &g))
        }) { first, second in
            let path = self.freshPath()
            let backup = path + ".masko-agent-bak"
            try HookInstaller.writeSettings(first, settingsPath: path)
            let firstBytes = try Data(contentsOf: URL(fileURLWithPath: path))
            try expect(Self.same(try self.read(path), first), "keys do not round-trip")
            try HookInstaller.writeSettings(first, settingsPath: path)
            try expectEqual(try Data(contentsOf: URL(fileURLWithPath: path)), firstBytes, "unchanged write changed bytes")
            try expect(!FileManager.default.fileExists(atPath: backup), "unchanged write made a backup")

            try HookInstaller.writeSettings(second, settingsPath: path)
            let secondBytes = try Data(contentsOf: URL(fileURLWithPath: path))
            guard secondBytes != firstBytes else { return }
            try expectEqual(try Data(contentsOf: URL(fileURLWithPath: backup)), firstBytes, "backup is not the previous content")
            try HookInstaller.writeSettings(second, settingsPath: path)
            try expectEqual(try Data(contentsOf: URL(fileURLWithPath: backup)), firstBytes, "unchanged write replaced the backup")
        }
    }

    // HOOK-08 (masko-desktop 0d36c56 v0.16.5, 51203cb v0.16.7): the doctor checked a path the installer no longer used.
    func testDoctorCheckIsOkExactlyWhenEveryEventRunsTheCurrentCommand() {
        forAll(generate: { g -> (Int, [String: Any], [Bool]) in
            let index = g.int(0..<3)
            let agent = self.agents[index]
            return (index, Self.settings(for: agent, &g), agent.events.map { _ in g.bool(0.2) })
        }) { index, original, broken in
            let agent = self.relocated(self.agents[index], to: self.freshPath())
            let installed = HookInstaller.installingHooks(in: original, agent: agent)
            try HookInstaller.writeSettings(installed, settingsPath: agent.settingsPath)
            try expectEqual(HookInstaller.registeredEvents(agent: agent), Set(agent.events), "after install")
            try expectEqual(HookInstaller.checkHooksRegistered(agent: agent).status, .ok, "after install")

            var hooks = installed["hooks"] as? [String: Any] ?? [:]
            for (event, isBroken) in zip(agent.events, broken) where isBroken {
                hooks[event] = Self.withoutOwned(hooks[event] as? [[String: Any]] ?? [], agent.schema)
            }
            var damaged = installed
            damaged["hooks"] = hooks
            try HookInstaller.writeSettings(damaged, settingsPath: agent.settingsPath)
            let registered = HookInstaller.registeredEvents(agent: agent) ?? []
            let expected = Set(zip(agent.events, broken).filter { !$0.1 }.map(\.0))
            try expectEqual(registered, expected, "registered events")
            let status = HookInstaller.checkHooksRegistered(agent: agent).status
            try expectEqual(status == .ok, registered == Set(agent.events), "status \(status)")
        }
    }

    // HOOK-09 (masko-desktop 2d4c821, v0.16.6): the app installed a fallback stub instead of hook-sender.
    func testInstalledBinaryIsAlwaysTheSourceBytesAndExecutable() {
        forAll(runs: 80, generate: { g in
            (source: Data((0..<g.int(1...300)).map { _ in UInt8(g.int(0...255)) }),
             prior: g.int(0..<5), executable: g.bool())
        }) { input in
            let folder = self.sandbox.directory.appendingPathComponent(UUID().uuidString)
            let source = self.sandbox.directory.appendingPathComponent("source-\(UUID().uuidString)")
            try input.source.write(to: source)
            let dest = folder.appendingPathComponent("hooks/hook-sender")
            if input.prior > 0 {
                try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                let prior: Data
                switch input.prior {
                case 1, 2: prior = input.source
                case 3: prior = Data("#!/bin/sh\nexit 0\n".utf8)
                default: prior = input.source + Data([0])
                }
                try prior.write(to: dest)
                try FileManager.default.setAttributes(
                    [.posixPermissions: input.executable ? 0o755 : 0o644], ofItemAtPath: dest.path)
            }
            try HookInstaller.installBinary(from: source, to: dest)
            try expect(HookInstaller.isSameBinary(source, dest), "destination differs from source")
            try expect(FileManager.default.isExecutableFile(atPath: dest.path), "destination is not executable")
        }
    }

    // HOOK-15 (masko-desktop 2d4c821, 9a210ab): an async permission hook returned before the answer.
    func testHookEntryIsAsyncExactlyWhenNotBlockingAndSupported() {
        let questionLike = ["PermissionRequest", "AskUserQuestion"]
        for agent in agents {
            for event in agent.events where questionLike.contains(where: event.contains) {
                XCTAssertTrue(agent.blockingEvents.contains(event), "\(agent.id) \(event) must block")
            }
        }
        forAll(generate: { g -> (Config, String) in
            if g.bool(0.6) {
                let agent = g.pick(self.agents)
                return (agent, g.pick(agent.events))
            }
            let events = g.array(1...5) { $0.identifier() }
            let agent = Config(
                id: g.identifier(), displayName: "Agent", settingsPath: "/tmp/x", events: events,
                blockingEvents: Set(g.subset(events)), extraArgs: [], supportsAsyncFlag: g.bool(),
                schema: g.bool() ? .nestedCommandHooks : .directCommandHooks
            )
            return (agent, g.pick(events))
        }) { agent, event in
            let entry = HookInstaller.hookEntry(for: agent, event: event)
            let hook = (entry["hooks"] as? [[String: Any]])?.first ?? entry
            let isAsync = hook["async"] as? Bool == true
            let expected = agent.schema == .nestedCommandHooks
                && agent.supportsAsyncFlag && !agent.blockingEvents.contains(event)
            try expectEqual(isAsync, expected, "\(agent.id) \(event)")
            if !expected { try expect(hook["async"] == nil, "async key written when unsupported") }
        }
    }

    // HOOK-16 (masko-desktop 65fab3b, v0.26.9): Codex hooks ignored CODEX_HOME.
    func testCodexPathsAllDeriveFromOneFolder() {
        forAll(generate: { g -> [String: String] in
            switch g.int(0..<4) {
            case 0: return [:]
            case 1: return ["CODEX_HOME": ""]
            case 2: return ["CODEX_HOME": g.pick([" ", "\n", " \t "])]
            default:
                let path = g.path()
                return ["CODEX_HOME": g.bool(0.2) ? " " + path + "\n" : path]
            }
        }) { environment in
            let home = "/Users/someone"
            let folder = HookInstaller.codexHome(environment: environment, home: home)
            var registrar = MascotMCPRegistrar.live
            registrar.homeDirectory = home
            registrar.environment = environment
            guard case let .mcpServersTOML(mcpPath) = registrar.configFormat(for: .codex) else {
                throw PropertyFailure(message: "Codex is not a TOML config")
            }
            try expectEqual(mcpPath, folder + "/config.toml", "MCP config")
            try expectEqual(CodexSessionMonitor.sessionsRoot(codexHome: folder).path, folder + "/sessions", "session logs")
            let set = environment["CODEX_HOME"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            try expectEqual(folder, set.isEmpty ? home + "/.codex" : set, "folder")
        }
        XCTAssertEqual(HookInstaller.codex.settingsPath, HookInstaller.codexHome + "/hooks.json")

        // The live readers, with CODEX_HOME set in this process.
        let saved = ProcessInfo.processInfo.environment["CODEX_HOME"]
        defer {
            if let saved { setenv("CODEX_HOME", saved, 1) } else { unsetenv("CODEX_HOME") }
        }
        forAll(runs: 40, generate: { g in g.optional(0.8) { g in g.bool(0.2) ? "" : g.path() } }) { value in
            if let value { setenv("CODEX_HOME", value, 1) } else { unsetenv("CODEX_HOME") }
            let folder = HookInstaller.codexHome
            try expectEqual(CodexSessionMonitor.defaultSessionsRoot.path, folder + "/sessions", "session logs")
            guard case let .mcpServersTOML(mcpPath) = MascotMCPRegistrar.live.configFormat(for: .codex) else {
                throw PropertyFailure(message: "Codex is not a TOML config")
            }
            try expectEqual(mcpPath, folder + "/config.toml", "MCP config")
        }
    }

    // HOOK-18 (masko-desktop 8af7ddf, masko-agent 43ed93b): quotes or shell characters broke out of commands.
    func testShellEscapingAndConfigQuotingRoundTripAnyString() throws {
        var g = Gen(seed: PropertySeeds.standard[1])
        let samples = [""] + (0..<300).map { _ in g.nastyString(0...24) }
            .map { $0.replacingOccurrences(of: "\0", with: "") }
        let words = try ShellProbe.words(of: samples.map(HookInstaller.shellEscaped))
        XCTAssertEqual(words.count, samples.count, "the shell could not read every escaped string")
        for (sample, argv) in zip(samples, words) {
            XCTAssertEqual(argv, [sample], "shellEscaped(\(sample.debugDescription))")
        }
        let controls = (0..<40).map { index in "a\(Character(Unicode.Scalar(UInt8(index % 32))))b\u{7F}\u{2028}" }
        for sample in samples + controls {
            let quoted = MascotMCPRegistrar.quoted(sample)
            // A TOML basic string and a YAML double-quoted scalar both read
            // like this JSON string when no raw control character is left.
            let decoded = try? JSONDecoder().decode(String.self, from: Data(quoted.utf8))
            XCTAssertEqual(decoded, sample, "quoted(\(sample.debugDescription)) = \(quoted)")
            XCTAssertFalse(quoted.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F || $0 == "\u{2028}" })
        }
    }
}

/// Runs a POSIX shell once to see how it splits command lines into words.
enum ShellProbe {
    /// The argv a POSIX shell builds from each command line.
    static func words(of commandLines: [String]) throws -> [[String]] {
        var script = ""
        for line in commandLines {
            script += "set -- \(line)\nprintf '%s\\001' \"$#\"\nfor a in \"$@\"; do printf '%s\\001' \"$a\"; done\nprintf '\\002'\n"
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let output = String(decoding: data, as: UTF8.self)
        return output.split(separator: "\u{02}", omittingEmptySubsequences: false).dropLast().map { record in
            let fields = record.split(separator: "\u{01}", omittingEmptySubsequences: false).dropLast().map(String.init)
            return Array(fields.dropFirst())
        }
    }
}
