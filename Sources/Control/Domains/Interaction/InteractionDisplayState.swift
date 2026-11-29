import Foundation

struct InteractionDisplayState: Equatable {
    enum RequestStyle: Equatable {
        case toolApproval
        case planApproval
        case question
        case form
    }

    let id: UUID
    let requestStyle: RequestStyle
    let toolName: String
    let toolInputPreview: String
    let hasTerminalFocusTarget: Bool
    let supportsPermissionResponse: Bool
    let supportsUpdatedInput: Bool
    let supportsUpdatedPermissions: Bool
    let supportsTextInput: Bool
    let supportsNamedChoice: Bool
    let supportsOpenTerminal: Bool
    /// The button of a card answered outside Masko.
    let replyElsewhereLabel: String

    init(
        id: UUID,
        requestStyle: RequestStyle = .toolApproval,
        toolName: String = "",
        toolInputPreview: String = "",
        hasTerminalFocusTarget: Bool = false,
        capabilities: Set<ResponseCapability>,
        replyElsewhereLabel: String = "Reply in terminal"
    ) {
        self.id = id
        self.requestStyle = requestStyle
        self.toolName = toolName
        self.toolInputPreview = toolInputPreview
        self.hasTerminalFocusTarget = hasTerminalFocusTarget
        self.supportsPermissionResponse = capabilities.contains(.permissionResponse)
        self.supportsUpdatedInput = capabilities.contains(.updatedInput)
        self.supportsUpdatedPermissions = capabilities.contains(.updatedPermissions)
        self.supportsTextInput = capabilities.contains(.textInput)
        self.supportsNamedChoice = capabilities.contains(.namedChoice)
        self.supportsOpenTerminal = capabilities.contains(.openTerminal)
        self.replyElsewhereLabel = replyElsewhereLabel
    }

    var supportsOverlayResponses: Bool {
        supportsPermissionResponse || supportsUpdatedInput || supportsUpdatedPermissions
    }

    var isOpenTerminalFallback: Bool {
        !supportsOverlayResponses && supportsOpenTerminal
    }
}

extension ActiveInteraction {
    var displayState: InteractionDisplayState {
        request.displayState(id: id, capabilities: transport.capabilities)
    }
}

private extension InteractionRequest {
    func displayState(id: UUID, capabilities: Set<ResponseCapability>) -> InteractionDisplayState {
        InteractionDisplayState(
            id: id,
            requestStyle: displayRequestStyle,
            toolName: toolName ?? "Unknown",
            toolInputPreview: toolInputPreview,
            hasTerminalFocusTarget: terminalPid != nil
                || shellPid != nil
                || sessionId != nil
                || cwd != nil,
            capabilities: capabilities,
            // Hermes may run on another computer, so not "terminal".
            replyElsewhereLabel: source == "hermes" ? "Answer in Hermes" : "Reply in terminal"
        )
    }

    var displayRequestStyle: InteractionDisplayState.RequestStyle {
        if toolName == "ExitPlanMode" {
            return .planApproval
        }
        if let questions = parsedQuestions, !questions.isEmpty {
            return .question
        }
        if notificationType == "elicitation_dialog" {
            return .form
        }
        return .toolApproval
    }
}
