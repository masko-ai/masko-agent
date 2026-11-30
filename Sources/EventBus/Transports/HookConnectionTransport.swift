import Foundation
import Network

/// Wraps an HTTP hook connection held open by the hook-sender binary.
///
/// The transport is shared by hook-based integrations. Capabilities define
/// what the integration can safely do with the held connection:
/// - Claude Code can receive allow/deny and richer decision envelopes.
/// - Codex uses native-prompt handoff by default: Masko releases the hook with
///   an empty 200 so Codex can render its own terminal prompt.
final class HookConnectionTransport: ResponseTransport, NativePromptReleasing {
    /// Masko answers the held hook itself (Claude Code).
    static let answerableCapabilities: Set<ResponseCapability> =
        [.permissionResponse, .textInput, .updatedInput, .updatedPermissions]
    /// Masko only releases the hook so the agent shows its own prompt
    /// (Codex, Cursor, Kimi Code, Grok Build).
    static let nativePromptCapabilities: Set<ResponseCapability> =
        [.openTerminal]

    private let connection: NWConnection
    let capabilities: Set<ResponseCapability>
    /// One reply per held hook. A native prompt is released when its card
    /// shows, again on a focus and again on its answer or dismiss; only the
    /// first goes on the wire (invariant I01).
    private let reply = ReplyOnce()

    var isAlive: Bool {
        switch connection.state {
        case .ready, .preparing, .setup:
            return true
        default:
            return false
        }
    }

    init(connection: NWConnection, capabilities: Set<ResponseCapability> = HookConnectionTransport.answerableCapabilities) {
        self.connection = connection
        self.capabilities = capabilities
    }

    func sendDecision(_ decision: PermissionDecision) {
        guard capabilities.contains(.permissionResponse) else {
            releaseToNativePrompt()
            return
        }
        guard reply.resolve() else { return }
        let (status, body, exitHint) = decision.httpResponse
        HeldHTTPConnection(connection: connection).send(
            status: status,
            extraHeaders: ["X-Exit-Code: \(exitHint)"],
            body: Data(body.utf8)
        )
    }

    func sendAllowWithUpdatedInput(_ updatedInput: [String: Any]) {
        let decision: [String: Any] = [
            "behavior": "allow",
            "updatedInput": updatedInput,
        ]
        sendHookResponse(decision: decision)
    }

    func sendAllowWithUpdatedPermissions(_ permissions: [[String: Any]]) {
        let decision: [String: Any] = [
            "behavior": "allow",
            "updatedPermissions": permissions,
        ]
        sendHookResponse(decision: decision)
    }

    /// Reply 200 with an empty body so the hook command writes nothing to stdout.
    /// This is used by integrations whose native client owns the final approval UI.
    func releaseToNativePrompt() {
        guard reply.resolve() else { return }
        HeldHTTPConnection(connection: connection).sendEmpty200()
    }

    func cancel() {
        connection.cancel()
    }

    func onRemoteClose(_ handler: @escaping () -> Void) {
        HeldHTTPConnection(connection: connection).monitorClose {
            DispatchQueue.main.async { handler() }
        }
    }

    // MARK: - Private

    private func sendHookResponse(decision: [String: Any]) {
        let hookOutput: [String: Any] = [
            "hookEventName": "PermissionRequest",
            "decision": decision,
        ]
        let responseObj: [String: Any] = ["hookSpecificOutput": hookOutput]

        // Encoding failure leaves the connection open, as before: the hook
        // then times out instead of reading a half answer.
        guard let body = try? JSONSerialization.data(withJSONObject: responseObj),
              reply.resolve() else { return }
        HeldHTTPConnection(connection: connection).send(body: body)
    }
}
