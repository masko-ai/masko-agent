import Foundation

/// One agent Masko can connect, keyed by the id of the system app that owns
/// it. The menu bar's "Connect agents" menu and the connection doctor both
/// list agents from here, in this order.
enum AgentConnectionTarget: String, CaseIterable, Identifiable, Sendable {
    case claudeCode = "claude-code"
    case codex
    case cursor
    case kimiCode = "kimi-code"
    case grokBuild = "grok-build"
    case openCode = "opencode"
    case hermes

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .claudeCode: return "Claude Code"
        case .codex: return "Codex"
        case .cursor: return "Cursor"
        case .kimiCode: return "Kimi Code"
        case .grokBuild: return "Grok Build"
        case .openCode: return "OpenCode"
        case .hermes: return "Hermes"
        }
    }

    var source: AgentSource {
        switch self {
        case .claudeCode: return .claudeCode
        case .codex: return .codex
        case .cursor: return .cursor
        case .kimiCode: return .kimiCode
        case .grokBuild: return .grokBuild
        case .openCode: return .openCode
        case .hermes: return .hermes
        }
    }

    init?(source: AgentSource) {
        guard let target = Self.allCases.first(where: { $0.source == source }) else { return nil }
        self = target
    }

    /// True when the user disconnected this agent in the menu bar's Connect
    /// agents while keeping its app. Hermes has no disconnect flag: repair
    /// only refreshes an existing Hermes install.
    var isDisconnected: Bool {
        switch self {
        case .claudeCode: return HookInstaller.isExplicitlyDisabled(source: .claudeCode)
        case .codex: return HookInstaller.isExplicitlyDisabled(source: .codex)
        case .cursor: return HookInstaller.isExplicitlyDisabled(source: .cursor)
        case .kimiCode: return KimiHookInstaller.isExplicitlyDisabled
        case .grokBuild: return GrokHookInstaller.isExplicitlyDisabled
        case .openCode: return OpenCodePluginInstaller.isExplicitlyDisabled
        case .hermes: return false
        }
    }
}

/// What the menu shows for one agent. Pure value.
struct AgentConnectionState: Equatable, Sendable {
    /// Masko's hooks or plugin are in place and current.
    let connected: Bool
    /// The agent is installed on this Mac, so it can be connected. A
    /// connected agent that is no longer found can still be disconnected.
    let available: Bool

    /// The three states the dial and the menu bar show.
    var status: AgentConnectionStatus {
        if connected { return .connected }
        return available ? .notConnected : .notInstalled
    }
}

/// Whether an agent is connected, can be connected, or is not on this Mac.
enum AgentConnectionStatus: String, Equatable, Sendable {
    case connected
    case notConnected = "not_connected"
    case notInstalled = "not_installed"

    var label: String {
        switch self {
        case .connected: return "connected"
        case .notConnected: return "not connected"
        case .notInstalled: return "not installed"
        }
    }
}

/// What happened when a person chose an agent to connect or disconnect.
enum AgentConnectionOutcome: Equatable, Sendable {
    case connected
    case disconnected
    /// Nothing ran: the agent is not installed on this Mac.
    case notInstalled
    /// Nothing ran: another agent's installer was still running.
    case busy
    case failed(String)

    /// The short toast text shown next to the mascot.
    func toastTitle(for target: AgentConnectionTarget) -> String {
        switch self {
        case .connected: return "\(target.displayName) connected"
        case .disconnected: return "\(target.displayName) disconnected"
        case .notInstalled: return "\(target.displayName) is not installed on this Mac"
        case .busy: return "Still connecting another agent"
        case .failed: return "Could not change \(target.displayName)"
        }
    }

    var toastBody: String? {
        if case let .failed(message) = self { return message }
        return nil
    }
}

/// Whether each agent is on this Mac. Cheap: file and PATH lookups, no
/// subprocess. An agent counts as installed when its program or its own
/// config folder is there, because GUI apps do not see the shell's PATH
/// and a CLI found only by a login shell would otherwise read as missing.
enum AgentInstallDetector {
    static func isInstalled(_ target: AgentConnectionTarget) -> Bool {
        let home = NSHomeDirectory()
        let fileManager = FileManager.default
        switch target {
        case .claudeCode:
            return LocalBinaryResolver.resolve(
                "claude",
                explicitPaths: [home + "/.local/bin/claude", home + "/.claude/local/claude"]
            ) != nil || fileManager.fileExists(atPath: home + "/.claude")
        case .codex:
            return CodexSource.isAvailable()
                || fileManager.fileExists(atPath: HookInstaller.codexHome)
                || fileManager.fileExists(atPath: "/Applications/Codex.app")
        case .cursor:
            return fileManager.fileExists(atPath: "/Applications/Cursor.app")
                || fileManager.fileExists(atPath: home + "/Applications/Cursor.app")
                || LocalBinaryResolver.resolve("cursor-agent") != nil
                || fileManager.fileExists(atPath: home + "/.cursor")
        case .kimiCode:
            return KimiCodeSource.isBinaryAvailable()
                || fileManager.fileExists(atPath: URL(fileURLWithPath: KimiHookInstaller.settingsPath)
                    .deletingLastPathComponent().path)
        case .grokBuild:
            return GrokACPBridge.resolveExecutable() != nil
                || fileManager.fileExists(atPath: GrokHookInstaller.grokHome.path)
        case .openCode:
            return OpenCodePluginInstaller.isOpenCodeAvailable()
        case .hermes:
            return HermesPluginInstaller.isHermesAvailable()
        }
    }
}

/// The installers behind the "Connect agents" menu, injectable for tests.
struct AgentConnectionInstallers: Sendable {
    var read: @Sendable (AgentConnectionTarget) -> AgentConnectionState
    var connect: @Sendable (AgentConnectionTarget) throws -> Void
    var disconnect: @Sendable (AgentConnectionTarget) throws -> Void

    /// The real installers. Connecting clears the agent's "explicitly
    /// disabled" flag and disconnecting sets it, so the launch sync in
    /// `AppStore` keeps following the user's choice.
    static let live = AgentConnectionInstallers(
        read: { target in
            let installed = AgentInstallDetector.isInstalled(target)
            switch target {
            case .claudeCode:
                return AgentConnectionState(connected: HookInstaller.isRegistered(), available: installed)
            case .codex:
                return AgentConnectionState(connected: HookInstaller.isCodexRegistered(), available: installed)
            case .cursor:
                return AgentConnectionState(connected: HookInstaller.isCursorRegistered(), available: installed)
            case .kimiCode:
                return AgentConnectionState(connected: KimiHookInstaller.isRegistered(), available: installed)
            case .grokBuild:
                return AgentConnectionState(
                    connected: GrokHookInstaller.isRegistered() && GrokHookInstaller.isLeaderEnabled(),
                    available: installed
                )
            case .openCode:
                let status = OpenCodePluginInstaller.status()
                return AgentConnectionState(connected: status.registered, available: status.openCodeAvailable)
            case .hermes:
                let status = HermesPluginInstaller.status()
                return AgentConnectionState(connected: status.registered, available: status.hermesAvailable)
            }
        },
        connect: { target in
            switch target {
            case .claudeCode: try HookInstaller.install()
            case .codex: try HookInstaller.installCodex()
            case .cursor: try HookInstaller.installCursor()
            case .kimiCode: try KimiHookInstaller.install()
            case .grokBuild: try GrokHookInstaller.install()
            case .openCode: try OpenCodePluginInstaller.install()
            case .hermes: try HermesPluginInstaller.install()
            }
            syncMascotMCP(target, register: true)
        },
        disconnect: { target in
            switch target {
            case .claudeCode: try HookInstaller.uninstall()
            case .codex: try HookInstaller.uninstallCodex()
            case .cursor: try HookInstaller.uninstallCursor()
            case .kimiCode: try KimiHookInstaller.uninstall()
            case .grokBuild: try GrokHookInstaller.uninstall()
            case .openCode: try OpenCodePluginInstaller.uninstall()
            case .hermes: try HermesPluginInstaller.uninstall()
            }
            syncMascotMCP(target, register: false)
        }
    )

    /// The local Masko MCP follows the agent's connection. Its failure
    /// never undoes the hooks: the mascot still reacts without it, and the
    /// error is reported for the connection doctor's history.
    private static func syncMascotMCP(_ target: AgentConnectionTarget, register: Bool) {
        let registrar = MascotMCPRegistrar.live
        do {
            if register {
                try registrar.registerMascotMCP(for: target)
            } else {
                try registrar.unregisterMascotMCP(for: target)
            }
        } catch {
            print("\(AppIdentity.logTag) Masko MCP \(register ? "register" : "unregister") failed for \(target.rawValue): \(error.localizedDescription)")
            AnalyticsService.shared.captureOperationalError(
                error,
                operation: register ? "mascot_mcp_register" : "mascot_mcp_unregister",
                properties: ["app_id": target.rawValue]
            )
        }
    }
}

/// State and actions of the menu bar's "Connect agents" menu: the only place
/// left that connects an agent other than Claude Code (installed at launch)
/// or disconnects one.
///
/// Performance: a refresh reads a few small config files and, for OpenCode
/// and Hermes, looks up their program, off the main thread; it runs when the
/// menu opens and after each action, never on a timer.
@Observable
@MainActor
final class AgentConnectionsStore {
    private let installers: AgentConnectionInstallers
    private var refreshTask: Task<Void, Never>?

    private(set) var states: [AgentConnectionTarget: AgentConnectionState] = [:]
    /// The agent whose installer is running, so its row is disabled.
    private(set) var working: AgentConnectionTarget?
    /// The last installer error, shown under the agents until the next
    /// action succeeds.
    private(set) var lastError: String?

    init(installers: AgentConnectionInstallers = .live) {
        self.installers = installers
    }

    func state(_ target: AgentConnectionTarget) -> AgentConnectionState? {
        states[target]
    }

    func refresh() {
        refreshTask?.cancel()
        refreshTask = Task { [installers] in
            let fresh = await Self.readAll(installers)
            guard !Task.isCancelled else { return }
            self.states = fresh
        }
    }

    /// Reads every agent now and waits for the result, for a caller that
    /// shows the states right away (the dial's Connect level).
    func refreshNow() async {
        refreshTask?.cancel()
        states = await Self.readAll(installers)
    }

    /// Connects the agent when it is not connected, else disconnects it.
    /// An agent that is not installed is not touched. `onChanged` runs
    /// after the installer succeeds, with the agent. The menu bar and the
    /// dial both come through here, so they always agree.
    @discardableResult
    func toggle(
        _ target: AgentConnectionTarget,
        onChanged: ((AgentConnectionTarget) -> Void)? = nil
    ) async -> AgentConnectionOutcome {
        guard working == nil else { return .busy }
        let current = states[target]
        if current?.status == .notInstalled { return .notInstalled }
        let connect = !(current?.connected ?? false)
        working = target
        let installers = installers
        let result: Result<Void, Error> = await Task.detached(priority: .userInitiated) {
            Result { try connect ? installers.connect(target) : installers.disconnect(target) }
        }.value
        let outcome: AgentConnectionOutcome
        switch result {
        case .success:
            lastError = nil
            outcome = connect ? .connected : .disconnected
        case .failure(let error):
            lastError = "\(target.displayName): \(error.localizedDescription)"
            outcome = .failed(error.localizedDescription)
            AnalyticsService.shared.captureOperationalError(
                error,
                operation: connect ? "agent_connect" : "agent_disconnect",
                properties: ["app_id": target.rawValue]
            )
        }
        states = await Self.readAll(installers)
        working = nil
        if case .success = result { onChanged?(target) }
        return outcome
    }

    /// Shows an error from an action this store does not run itself, such
    /// as an IDE extension install.
    func recordFailure(_ message: String?) {
        lastError = message
    }

    /// Records the result of a repair run elsewhere, then reads again.
    func repairFinished(error: String?) async {
        lastError = error
        states = await Self.readAll(installers)
    }

    private nonisolated static func readAll(
        _ installers: AgentConnectionInstallers
    ) async -> [AgentConnectionTarget: AgentConnectionState] {
        await Task.detached(priority: .utility) {
            var states: [AgentConnectionTarget: AgentConnectionState] = [:]
            for target in AgentConnectionTarget.allCases {
                states[target] = installers.read(target)
            }
            return states
        }.value
    }
}
