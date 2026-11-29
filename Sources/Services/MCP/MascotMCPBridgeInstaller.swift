import Foundation

/// Puts the stdio bridge `masko-agent-mcp` at `~/.masko-agent/bin/` and
/// adds the local Masko MCP to every agent that is already connected.
///
/// Runs at every launch, like the hook-sender install: an update replaces
/// an older bridge, and an agent connected before the bridge existed (or by
/// the launch hook sync, as Claude Code is) gets its MCP entry. Agents the
/// person disconnected are left alone.
///
/// Performance: one compare of two small binaries, then one read of each
/// agent's MCP config. The Claude CLI only runs when its entry is missing.
enum MascotMCPBridgeInstaller {
    static let binaryName = "masko-agent-mcp"

    enum InstallError: Error, LocalizedError {
        case bundledBinaryNotFound

        var errorDescription: String? {
            "masko-agent-mcp binary not found in app bundle (packaging error)"
        }
    }

    static func ensureBinaryExists(
        bridgePath: String = MascotMCPRegistrar.defaultBridgePath,
        source: URL? = HookInstaller.bundledHelperURL(named: binaryName)
    ) throws {
        guard let source else { throw InstallError.bundledBinaryNotFound }
        try HookInstaller.installBinary(from: source, to: URL(fileURLWithPath: bridgePath))
    }

    /// Registers our MCP entry for each connected agent. Returns the
    /// errors, one line per agent, for the launch error the Connection
    /// Doctor reports.
    @discardableResult
    static func registerConnectedAgents(
        registrar: MascotMCPRegistrar = .live,
        isConnected: (AgentConnectionTarget) -> Bool = { AgentConnectionInstallers.live.read($0).connected }
    ) -> [String] {
        var errors: [String] = []
        for target in AgentConnectionTarget.allCases where isConnected(target) {
            do {
                try registrar.registerMascotMCP(for: target)
            } catch {
                errors.append("\(target.displayName): \(error.localizedDescription)")
                AnalyticsService.shared.captureOperationalError(
                    error,
                    operation: "mascot_mcp_register",
                    properties: ["app_id": target.rawValue, "trigger": "launch"]
                )
            }
        }
        return errors
    }

    /// The launch step: install the bridge, then register. Off the main
    /// thread, since the Claude CLI can take seconds.
    static func syncAtLaunch() async {
        await Task.detached(priority: .utility) {
            do {
                try ensureBinaryExists()
            } catch {
                print("\(AppIdentity.logTag) Masko MCP bridge install failed: \(error.localizedDescription)")
                return
            }
            let errors = registerConnectedAgents()
            for error in errors {
                print("\(AppIdentity.logTag) Masko MCP register failed: \(error)")
            }
        }.value
    }
}
