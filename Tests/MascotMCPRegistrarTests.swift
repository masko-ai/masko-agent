import Foundation
import Testing
@testable import masko

/// `registerMascotMCP(for:)` and `unregisterMascotMCP(for:)` against a
/// temporary home folder: each agent's format, other servers kept, a
/// backup before a change, and entries we did not write left alone.
struct MascotMCPRegistrarTests {
    private final class Commands: @unchecked Sendable {
        let lock = NSLock()
        var calls: [[String]] = []
        var status: Int32 = 0
        func record(_ arguments: [String]) -> Int32 {
            lock.withLock {
                calls.append(arguments)
                return status
            }
        }
        var recorded: [[String]] { lock.withLock { calls } }
    }

    private let home: String
    private let bridge = "/opt/masko test/bin/masko-agent-mcp"

    init() throws {
        home = FileManager.default.temporaryDirectory
            .appendingPathComponent("mascot-mcp-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
    }

    private func registrar(
        claude: String? = nil,
        commands: Commands = Commands(),
        requiresBridge: Bool = false
    ) -> MascotMCPRegistrar {
        MascotMCPRegistrar(
            homeDirectory: home,
            environment: [:],
            bridgePath: bridge,
            requiresInstalledBridge: requiresBridge,
            claudeExecutable: { claude },
            runCommand: { _, arguments in commands.record(arguments) }
        )
    }

    private func write(_ text: String, _ relative: String) throws {
        let path = home + "/" + relative
        try FileManager.default.createDirectory(
            atPath: (path as NSString).deletingLastPathComponent,
            withIntermediateDirectories: true
        )
        try text.write(toFile: path, atomically: true, encoding: .utf8)
    }

    private func read(_ relative: String) -> String? {
        try? String(contentsOfFile: home + "/" + relative, encoding: .utf8)
    }

    private func json(_ relative: String) -> [String: Any]? {
        guard let data = FileManager.default.contents(atPath: home + "/" + relative) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    @Test
    func eachAgentHasItsDocumentedConfigFile() {
        let r = registrar()
        #expect(r.configFormat(for: .claudeCode) == .claudeUserJSON(path: home + "/.claude.json"))
        #expect(r.configFormat(for: .codex) == .mcpServersTOML(path: home + "/.codex/config.toml"))
        #expect(r.configFormat(for: .cursor) == .mcpServersJSON(path: home + "/.cursor/mcp.json"))
        #expect(r.configFormat(for: .kimiCode) == .mcpServersJSON(path: home + "/.kimi-code/mcp.json"))
        #expect(r.configFormat(for: .grokBuild) == .mcpServersTOML(path: home + "/.grok/config.toml"))
        #expect(r.configFormat(for: .openCode) == .openCodeJSON(path: home + "/.config/opencode/opencode.json"))
        #expect(r.configFormat(for: .hermes) == .hermesYAML(path: home + "/.hermes/config.yaml"))
        #expect(MascotMCPRegistrar.defaultBridgePath.hasSuffix("/.masko-agent/bin/masko-agent-mcp"))
    }

    @Test
    func nothingIsWrittenWhileTheBridgeIsMissing() throws {
        let r = registrar(requiresBridge: true)
        #expect(try r.registerMascotMCP(for: .cursor) == .bridgeMissing)
        #expect(read(".cursor/mcp.json") == nil)
    }

    @Test
    func claudeCodeUsesTheCLIWhenItIsInstalled() throws {
        let commands = Commands()
        let r = registrar(claude: "/usr/local/bin/claude", commands: commands)

        #expect(try r.registerMascotMCP(for: .claudeCode) == .registered)
        #expect(commands.recorded == [["mcp", "add", "--scope", "user", "masko-agent", "--", bridge]])
        // The CLI writes ~/.claude.json itself; the fake did not, so nothing
        // of ours is there to remove.
        #expect(try r.unregisterMascotMCP(for: .claudeCode) == .notRegistered)
    }

    @Test
    func claudeCodeFallsBackToItsUserConfigAndKeepsOtherServers() throws {
        try write(#"{"numStartups": 3, "mcpServers": {"github": {"command": "gh-mcp"}}}"#, ".claude.json")
        let commands = Commands()
        commands.status = 1
        let r = registrar(claude: "/usr/local/bin/claude", commands: commands)

        #expect(try r.registerMascotMCP(for: .claudeCode) == .registered)
        let root = try #require(json(".claude.json"))
        let servers = try #require(root["mcpServers"] as? [String: Any])
        #expect((servers["masko-agent"] as? [String: Any])?["command"] as? String == bridge)
        #expect((servers["masko-agent"] as? [String: Any])?["type"] as? String == "stdio")
        #expect(servers["github"] != nil)
        #expect(root["numStartups"] as? Int == 3)
        #expect(read(".claude.json.masko-agent-bak")?.contains("numStartups") == true)
        #expect(try r.isMascotMCPRegistered(for: .claudeCode))

        // A second connect changes nothing and runs nothing.
        let callsBefore = commands.recorded.count
        #expect(try r.registerMascotMCP(for: .claudeCode) == .alreadyRegistered)
        #expect(commands.recorded.count == callsBefore)
    }

    @Test
    func cursorAndKimiAddAndRemoveOnlyTheirEntry() throws {
        try write(#"{"mcpServers": {"linear": {"url": "https://mcp.linear.app"}}}"#, ".cursor/mcp.json")
        let r = registrar()

        #expect(try r.registerMascotMCP(for: .cursor) == .registered)
        #expect(try r.registerMascotMCP(for: .kimiCode) == .registered)
        let cursorServers = try #require(json(".cursor/mcp.json")?["mcpServers"] as? [String: Any])
        #expect(cursorServers.keys.sorted() == ["linear", "masko-agent"])
        #expect(json(".kimi-code/mcp.json") != nil)

        #expect(try r.unregisterMascotMCP(for: .cursor) == .removed)
        let after = try #require(json(".cursor/mcp.json")?["mcpServers"] as? [String: Any])
        #expect(after.keys.sorted() == ["linear"])
        #expect(try r.unregisterMascotMCP(for: .cursor) == .notRegistered)
    }

    @Test
    func anEntryWeDidNotWriteIsLeftAlone() throws {
        let original = #"{"mcpServers": {"masko-agent": {"command": "/usr/bin/something-else"}}}"#
        try write(original, ".cursor/mcp.json")
        let r = registrar()

        #expect(throws: MascotMCPRegistrar.RegistrationError.self) {
            try r.registerMascotMCP(for: .cursor)
        }
        #expect(try r.unregisterMascotMCP(for: .cursor) == .notRegistered)
        #expect(read(".cursor/mcp.json") == original)
    }

    @Test
    func aFileThatIsNotPlainJSONIsNeverReplaced() throws {
        let original = "{\n  // my servers\n  \"mcp\": {}\n}\n"
        try write(original, ".config/opencode/opencode.json")
        #expect(throws: MascotMCPRegistrar.RegistrationError.self) {
            try registrar().registerMascotMCP(for: .openCode)
        }
        #expect(read(".config/opencode/opencode.json") == original)
    }

    @Test
    func openCodeGetsALocalCommandArray() throws {
        try write(#"{"$schema": "https://opencode.ai/config.json", "model": "x"}"#, ".config/opencode/opencode.json")
        let r = registrar()

        #expect(try r.registerMascotMCP(for: .openCode) == .registered)
        let entry = try #require((json(".config/opencode/opencode.json")?["mcp"] as? [String: Any])?["masko-agent"] as? [String: Any])
        #expect(entry["type"] as? String == "local")
        #expect(entry["command"] as? [String] == [bridge])

        #expect(try r.unregisterMascotMCP(for: .openCode) == .removed)
        let root = try #require(json(".config/opencode/opencode.json"))
        #expect(root["mcp"] == nil)
        #expect(root["model"] as? String == "x")
    }

    @Test
    func codexGetsAManagedTableAtTheEndAndGetsItsFileBack() throws {
        let original = "model = \"gpt-5\"\n\n[mcp_servers.docs]\ncommand = \"docs-mcp\"\n"
        try write(original, ".codex/config.toml")
        let r = registrar()

        #expect(try r.registerMascotMCP(for: .codex) == .registered)
        let text = try #require(read(".codex/config.toml"))
        #expect(text.hasPrefix(original))
        #expect(text.contains("[mcp_servers.masko-agent]\ncommand = \"\(bridge)\"\nargs = []"))
        #expect(text.hasSuffix(MascotMCPRegistrar.blockEnd + "\n"))
        #expect(read(".codex/config.toml.masko-agent-bak") == original)
        #expect(try r.registerMascotMCP(for: .codex) == .alreadyRegistered)

        #expect(try r.unregisterMascotMCP(for: .codex) == .removed)
        #expect(read(".codex/config.toml") == original)
    }

    @Test
    func aTOMLTableWeDidNotWriteIsLeftAlone() throws {
        for original in [
            "[mcp_servers.masko-agent]\ncommand = \"other\"\n",
            "[mcp_servers]\nmasko-agent = { command = \"other\" }\n",
        ] {
            try write(original, ".grok/config.toml")
            #expect(throws: MascotMCPRegistrar.RegistrationError.self) {
                try registrar().registerMascotMCP(for: .grokBuild)
            }
            #expect(read(".grok/config.toml") == original)
        }
    }

    @Test
    func grokGetsTheSameTableInItsOwnConfig() throws {
        try write("[cli]\nuse_leader = true\n", ".grok/config.toml")
        let r = registrar()
        #expect(try r.registerMascotMCP(for: .grokBuild) == .registered)
        #expect(read(".grok/config.toml")?.contains("[mcp_servers.masko-agent]") == true)
        #expect(read(".grok/config.toml")?.hasPrefix("[cli]\nuse_leader = true\n") == true)
    }

    @Test
    func hermesGetsAYAMLBlockOnlyWhenItHasNoServersYet() throws {
        try write("model: hermes-4\n", ".hermes/config.yaml")
        let r = registrar()
        #expect(try r.registerMascotMCP(for: .hermes) == .registered)
        let text = try #require(read(".hermes/config.yaml"))
        #expect(text.contains("mcp_servers:\n  masko-agent:\n    command: \"\(bridge)\"\n    args: []"))
        #expect(try r.unregisterMascotMCP(for: .hermes) == .removed)
        #expect(read(".hermes/config.yaml") == "model: hermes-4\n")

        let withServers = "mcp_servers:\n  fs:\n    command: npx\n"
        try write(withServers, ".hermes/config.yaml")
        #expect(throws: MascotMCPRegistrar.RegistrationError.needsManualEdit(path: home + "/.hermes/config.yaml")) {
            try r.registerMascotMCP(for: .hermes)
        }
        #expect(read(".hermes/config.yaml") == withServers)
    }

    @Test
    func aMissingFileIsCreated() throws {
        let r = registrar()
        #expect(try r.registerMascotMCP(for: .codex) == .registered)
        #expect(read(".codex/config.toml") == r.managedBlockText(for: .mcpServersTOML(path: "")) + "\n")
        #expect(read(".codex/config.toml.masko-agent-bak") == nil)
        #expect(try r.unregisterMascotMCP(for: .codex) == .removed)
        // A file register created is not left behind (invariant I19).
        #expect(read(".codex/config.toml") == nil)
    }
}
