import Foundation
import Network

/// Kimi Code hook connector.
///
/// Kimi invokes `hook-sender --source kimi-code` from
/// `~/.kimi-code/config.toml`. Permission hooks are observational: Masko can
/// show the request and focus the originating terminal, but Kimi owns the
/// allow/deny decision in its native prompt.
@MainActor
final class KimiCodeSource: LocalHookConnector {
    let id = "kimi-code-hooks"

    var onEvent: ((AgentEvent) -> Void)?
    var onInteraction: ((ConnectorInteraction) async -> Void)?

    private let terminalFocusChannel: TerminalFocusChannel

    init(terminalFocusChannel: TerminalFocusChannel? = nil) {
        self.terminalFocusChannel = terminalFocusChannel
            ?? TerminalFocusChannel(sessionReader: EmptyControlSessionReader())
    }

    func start() throws {}
    func stop() {}

    func isAvailable() -> Bool {
        Self.isBinaryAvailable()
    }

    /// Static so the Connect menus can ask without building a source.
    nonisolated static func isBinaryAvailable() -> Bool {
        LocalBinaryResolver.resolve(
            "kimi",
            explicitPaths: [
                "\(NSHomeDirectory())/.local/bin/kimi",
                "/opt/homebrew/bin/kimi",
                "/usr/local/bin/kimi",
            ]
        ) != nil
    }

    func acceptsHook(_ event: AgentEvent) -> Bool {
        event.assistantClientKind == .kimiCode
    }

    func handleHookEvent(_ event: AgentEvent) {
        onEvent?(event)

        // Kimi's AskUserQuestion tool does not emit PermissionRequest. Its
        // PreToolUse hook is the only external signal that the native question
        // dialog is waiting, so promote that hook into a terminal-backed
        // interaction. Masko can display the question and focus the exact
        // terminal, while Kimi remains the owner of the answer UI.
        guard event.eventType == .preToolUse,
              event.toolName == "AskUserQuestion" else {
            return
        }

        presentTerminalFallback(for: event, focus: terminalFocusChannel, maxLifetime: 30 * 60)
    }

    func handleHookPermission(event: AgentEvent, connection: NWConnection) {
        onEvent?(event)
        presentHeldHook(event, connection: connection, capabilities: HookConnectionTransport.nativePromptCapabilities)
    }
}
