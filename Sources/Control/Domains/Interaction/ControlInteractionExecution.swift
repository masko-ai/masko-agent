import Foundation

struct ActiveInteractionExecution {
    let id: UUID
    let terminalFocusTarget: TerminalFocusTarget
    let transport: ResponseTransport
    let responseHandler: InteractionResponseHandling
    let request: InteractionRequest
    let resolution: InteractionResolution

    var usesNativePromptHandoff: Bool {
        transport.usesNativePromptHandoff
    }

    func releaseNativePromptIfSupported() {
        transport.releaseNativePromptIfSupported()
    }
}

extension ActiveInteraction {
    var execution: ActiveInteractionExecution {
        ActiveInteractionExecution(
            id: id,
            terminalFocusTarget: request.terminalFocusTarget,
            transport: transport,
            responseHandler: responseHandler,
            request: request,
            resolution: request.resolution
        )
    }
}

private extension InteractionRequest {
    var resolution: InteractionResolution {
        InteractionResolution(
            requestId: id,
            toolName: toolName,
            assistantDisplayName: assistantDisplayName,
            receivedAt: receivedAt,
            source: source
        )
    }
}
