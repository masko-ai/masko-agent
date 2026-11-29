import Foundation

extension PluginAskState {
    var displayState: InteractionDisplayState {
        InteractionDisplayState(
            id: id,
            requestStyle: .question,
            toolName: "AskUserQuestion",
            toolInputPreview: payload.title,
            hasTerminalFocusTarget: false,
            capabilities: transport.capabilities
        )
    }

    var displayContent: InteractionDisplayContent {
        InteractionDisplayContent(
            id: id,
            questions: [parsedQuestion],
            fullToolInputText: payload.body ?? payload.title
        )
    }

    fileprivate var parsedQuestion: ParsedQuestion {
        ParsedQuestion(
            question: payload.title,
            header: payload.capabilityId ?? pluginId,
            options: payload.options.map {
                ParsedOption(label: $0.label, description: $0.description)
            },
            multiSelect: false
        )
    }
}
