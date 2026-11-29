import Foundation

/// Routes concrete user actions on an active interaction to the correct executor.
///
/// Answers go straight to the resolution channel. Local terminal handoff goes
/// to the terminal focus channel after the active interaction and transport
/// capability are validated.
@MainActor
final class InteractionActionRouter {
    enum RequestFocusResult: Equatable {
        case terminal
        case codexBridge
    }

    private let resolver: InteractionResolutionChannel
    private let interactionReader: any ControlInteractionExecutionReading
    private let sessionReader: any ControlSessionReading
    private let terminalFocusChannel: TerminalFocusChannel

    init(
        resolver: InteractionResolutionChannel,
        interactionReader: any ControlInteractionExecutionReading,
        sessionReader: any ControlSessionReading,
        terminalFocusChannel: TerminalFocusChannel
    ) {
        self.resolver = resolver
        self.interactionReader = interactionReader
        self.sessionReader = sessionReader
        self.terminalFocusChannel = terminalFocusChannel
    }

    func dismissTopRequestFromOverlayOrDeny() {
        if let requestId = interactionReader.firstVisibleActiveRequestId {
            if let request = interactionReader.activeInteractionExecution(for: requestId),
               request.usesNativePromptHandoff {
                dismissFromOverlay(interactionId: requestId)
            } else {
                decide(interactionId: requestId, .deny)
            }
        } else if let askId = interactionReader.firstAskId {
            cancelAsk(interactionId: askId)
        }
    }

    func canOpenTerminal(for id: UUID) -> Bool {
        interactionReader
            .activeInteractionExecution(for: id)?
            .usesNativePromptHandoff == true
    }

    @discardableResult
    func openTerminal(for id: UUID) -> Bool {
        guard let execution = interactionReader.activeInteractionExecution(for: id),
              execution.usesNativePromptHandoff else {
            return false
        }

        execution.releaseNativePromptIfSupported()
        let target = execution.terminalFocusTarget
        terminalFocusChannel.focusTerminal(
            terminalPid: target.terminalPid,
            shellPid: target.shellPid,
            projectDir: target.projectDir,
            sessionId: target.sessionId,
            source: target.source
        )
        execution.cancelIfTerminalOnlyTransport()
        return true
    }

    /// The agent that asked, for analytics. Read before a focus, which can
    /// release the request.
    func requestAgent(interactionId: UUID) -> AgentSource? {
        interactionReader.activeInteractionExecution(for: interactionId)
            .map { AgentSource(rawSource: $0.terminalFocusTarget.source) }
    }

    @discardableResult
    func focusRequest(interactionId: UUID) -> RequestFocusResult? {
        guard let request = interactionReader.activeInteractionExecution(for: interactionId) else {
            return nil
        }
        return focusRequest(request)
    }

    @discardableResult
    private func focusRequest(_ request: ActiveInteractionExecution) -> RequestFocusResult {
        request.releaseNativePromptIfSupported()
        let target = request.terminalFocusTarget

        if target.terminalPid == nil,
           terminalFocusChannel.focusCodexBridge(target: target) {
            return .codexBridge
        }

        let sessionDir = sessionReader.sessions
            .first(where: { $0.id == target.sessionId })?
            .projectDir
        terminalFocusChannel.focusTerminal(TerminalFocusTarget(
            terminalPid: target.terminalPid,
            shellPid: target.shellPid,
            projectDir: sessionDir ?? target.projectDir,
            sessionId: nil,
            source: target.source,
            prefersNewestInteractiveCodexProcess: target.prefersNewestInteractiveCodexProcess
        ))
        return .terminal
    }

    func decide(interactionId: UUID, _ decision: PermissionDecision, isExpired: Bool = false) {
        resolver.resolve(id: interactionId, kind: .decision(decision, isExpired: isExpired))
    }

    func submitAnswers(interactionId: UUID, _ answers: [String: String]) {
        resolver.resolve(id: interactionId, kind: .answers(answers))
    }

    func submitFeedback(interactionId: UUID, _ feedback: String) {
        resolver.resolve(id: interactionId, kind: .feedback(feedback))
    }

    func allowWithPermissions(interactionId: UUID, _ suggestions: [PermissionSuggestion]) {
        resolver.resolve(id: interactionId, kind: .permissions(suggestions))
    }

    func submitAskChoice(interactionId: UUID, choice: String?, text: String? = nil) {
        resolver.resolveAsk(id: interactionId, choice: choice, text: text)
    }

    func submitAskAnswer(interactionId: UUID, rawAnswer: String) {
        if let ask = interactionReader.askExecution(for: interactionId),
           let option = ask.optionLabels.first(where: { $0 == rawAnswer }) {
            submitAskChoice(interactionId: interactionId, choice: option, text: nil)
        } else {
            submitAskChoice(interactionId: interactionId, choice: nil, text: rawAnswer)
        }
    }

    func cancelAsk(interactionId: UUID) {
        resolver.cancelAsk(id: interactionId)
    }

    func dismissFromOverlay(interactionId: UUID) {
        resolver.dismissFromOverlay(id: interactionId)
    }

    func collapse(interactionId: UUID) {
        resolver.collapse(id: interactionId)
    }

    func expand(interactionId: UUID) {
        resolver.expand(id: interactionId)
    }

    func resolveAll(decision: PermissionDecision) {
        resolver.resolveAll(decision: decision)
    }
}
