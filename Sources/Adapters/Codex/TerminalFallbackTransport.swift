import Foundation

/// Fallback transport for agents that cannot accept background replies from the mascot.
/// Exposes only `openTerminal` capability so UI can direct the user to answer in the terminal.
final class TerminalFallbackTransport: ResponseTransport {
    typealias OpenTerminalHandler = @MainActor () -> Void
    typealias Clock = () -> Date

    private let openTerminalHandler: OpenTerminalHandler
    private let expiresAt: Date
    private let now: Clock
    private var handlers: [() -> Void] = []
    private var cancelled = false

    var capabilities: Set<ResponseCapability> { [.openTerminal] }
    var isAlive: Bool { !cancelled && now() < expiresAt }

    init(
        event _: AgentEvent,
        maxLifetime: TimeInterval = 5 * 60,
        now: @escaping Clock = Date.init,
        openTerminalHandler: @escaping OpenTerminalHandler = {}
    ) {
        self.now = now
        self.expiresAt = now().addingTimeInterval(maxLifetime)
        self.openTerminalHandler = openTerminalHandler
    }

    func sendDecision(_ decision: PermissionDecision) {
        openTerminal()
    }

    func sendAllowWithUpdatedInput(_ updatedInput: [String: Any]) {
        openTerminal()
    }

    func sendAllowWithUpdatedPermissions(_ permissions: [[String: Any]]) {
        openTerminal()
    }

    func cancel() {
        guard !cancelled else { return }
        cancelled = true
        let callbacks = handlers
        handlers.removeAll()
        callbacks.forEach { $0() }
    }

    func onRemoteClose(_ handler: @escaping () -> Void) {
        if cancelled {
            handler()
            return
        }
        handlers.append(handler)
    }

    private func openTerminal() {
        Task { @MainActor in
            openTerminalHandler()
        }
    }
}
