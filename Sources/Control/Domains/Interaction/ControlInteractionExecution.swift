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

    func cancelIfTerminalOnlyTransport() {
        if !(transport is NativePromptReleasing) {
            transport.cancel()
        }
    }
}

struct AskInteractionExecution {
    let id: UUID
    let transport: ResponseTransport
    let optionLabels: [String]

    func sendChoice(label: String?, text: String?) {
        transport.sendChoice(label: label, text: text)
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

extension PluginAskState {
    var execution: AskInteractionExecution {
        AskInteractionExecution(
            id: id,
            transport: transport,
            optionLabels: payload.options.map(\.label)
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
