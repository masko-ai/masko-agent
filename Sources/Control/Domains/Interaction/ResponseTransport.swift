import Foundation

/// What actions a transport supports - determines which UI buttons to show.
enum ResponseCapability {
    /// Can send allow/deny decisions (Claude Code blocking hooks)
    case permissionResponse
    /// Can send free-text answers (AskUserQuestion)
    case textInput
    /// Can send modified tool input (answers, feedback)
    case updatedInput
    /// Can send "always allow" permission rules
    case updatedPermissions
    /// Can send a named choice + optional text (plugin asks)
    case namedChoice
    /// Fallback: can only focus the terminal window
    case openTerminal
}

/// How the mascot sends responses back to an agent.
/// Each agent adapter provides its own transport implementation.
protocol ResponseTransport: AnyObject {
    var capabilities: Set<ResponseCapability> { get }
    var isAlive: Bool { get }

    /// Send a simple allow/deny decision (Claude Code).
    func sendDecision(_ decision: PermissionDecision)
    /// Send allow with modified tool input (Claude answers or feedback).
    func sendAllowWithUpdatedInput(_ updatedInput: [String: Any])
    /// Send allow with "always allow" permission rules (Claude).
    func sendAllowWithUpdatedPermissions(_ permissions: [[String: Any]])
    /// Send a named choice from a plugin-ask. `label` is the option the
    /// user picked (nil if they entered free text only); `text` is any
    /// free-text input they provided.
    func sendChoice(label: String?, text: String?)
    /// Cancel/close the transport.
    func cancel()
    /// Monitor for remote close (agent answered from terminal).
    func onRemoteClose(_ handler: @escaping () -> Void)
}

/// Optional behavior for transports that can unblock a held hook without
/// making an allow/deny decision. Used by native-prompt integrations such as
/// Codex, where the terminal client owns the final approval UI.
protocol NativePromptReleasing: AnyObject {
    func releaseToNativePrompt()
}

/// App-owned handler for a resolved interaction response.
///
/// Control owns display, dedupe, active request lifecycle, and routing. The app that
/// submitted the interaction owns what a response means for its integration.
protocol InteractionResponseHandling: AnyObject {
    func handle(_ kind: InteractionResolutionKind, request: InteractionRequest) -> ResolutionOutcome
    func dismiss(request: InteractionRequest)
    func resolveDuplicate(request: InteractionRequest)
}

extension ResponseTransport {
    var usesNativePromptHandoff: Bool {
        capabilities.contains(.openTerminal) && !capabilities.contains(.permissionResponse)
    }

    func releaseNativePromptIfSupported() {
        guard usesNativePromptHandoff,
              let transport = self as? NativePromptReleasing else {
            return
        }
        transport.releaseToNativePrompt()
    }

    func resolveDuplicateInteraction() {
        if usesNativePromptHandoff {
            releaseNativePromptIfSupported()
        } else if capabilities.contains(.permissionResponse) {
            // Security-biased fallback: a duplicate blocking hook has no
            // visible card to resolve, so do not let it proceed silently.
            sendDecision(.deny)
        } else {
            cancel()
        }
    }

    /// Default no-op so existing Claude transports don't need to implement
    /// this method. Plugin-aware transports override it.
    func sendChoice(label: String?, text: String?) {
        // Fall back to decision semantics for Claude-shaped transports.
        if let label, label.lowercased() == "deny" {
            sendDecision(.deny)
        } else {
            sendDecision(.allow)
        }
    }
}

final class TransportInteractionResponseHandler: InteractionResponseHandling {
    private let transport: ResponseTransport

    init(transport: ResponseTransport) {
        self.transport = transport
    }

    func handle(_ kind: InteractionResolutionKind, request: InteractionRequest) -> ResolutionOutcome {
        switch kind {
        case let .decision(decision, isExpired):
            transport.sendDecision(decision)
            return isExpired ? .expired : (decision == .allow ? .allowed : .denied)
        case let .answers(answers):
            var input = request.toolInputValues
            input["answers"] = answers
            transport.sendAllowWithUpdatedInput(input)
            return .allowed
        case let .feedback(feedback):
            var input = request.toolInputValues
            input["userFeedback"] = feedback
            transport.sendAllowWithUpdatedInput(input)
            return .allowed
        case let .permissions(suggestions):
            transport.sendAllowWithUpdatedPermissions(suggestions.map(\.toDict))
            return .allowed
        }
    }

    func dismiss(request: InteractionRequest) {
        transport.cancel()
    }

    func resolveDuplicate(request: InteractionRequest) {
        transport.sendDecision(.deny)
    }
}

final class NativePromptInteractionResponseHandler: InteractionResponseHandling {
    private let transport: ResponseTransport

    init(transport: ResponseTransport) {
        self.transport = transport
    }

    func handle(_ kind: InteractionResolutionKind, request: InteractionRequest) -> ResolutionOutcome {
        switch kind {
        case let .decision(_, isExpired):
            transport.releaseNativePromptIfSupported()
            return isExpired ? .expired : .unknown
        case .answers, .feedback, .permissions:
            transport.releaseNativePromptIfSupported()
            return .unknown
        }
    }

    func dismiss(request: InteractionRequest) {
        transport.releaseNativePromptIfSupported()
    }

    func resolveDuplicate(request: InteractionRequest) {
        transport.releaseNativePromptIfSupported()
    }
}
