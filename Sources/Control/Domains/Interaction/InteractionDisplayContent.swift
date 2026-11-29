import Foundation

struct InteractionDisplayContent {
    let id: UUID
    let questions: [ParsedQuestion]
    let planFileContent: String?
    let fullToolInputText: String
    let permissionSuggestions: [PermissionSuggestion]
    /// Which Claude account this request belongs to (derived from the
    /// transcript path). Nil unless 2+ accounts are configured.
    let accountBadge: ClaudeAccountRegistry.Badge?

    init(
        id: UUID,
        questions: [ParsedQuestion] = [],
        planFileContent: String? = nil,
        fullToolInputText: String = "",
        permissionSuggestions: [PermissionSuggestion] = [],
        accountBadge: ClaudeAccountRegistry.Badge? = nil
    ) {
        self.id = id
        self.questions = questions
        self.planFileContent = planFileContent
        self.fullToolInputText = fullToolInputText
        self.permissionSuggestions = permissionSuggestions
        self.accountBadge = accountBadge
    }
}

extension ActiveInteraction {
    var displayContent: InteractionDisplayContent {
        request.displayContent(id: id)
    }
}

private extension InteractionRequest {
    func displayContent(id: UUID) -> InteractionDisplayContent {
        InteractionDisplayContent(
            id: id,
            questions: parsedQuestions ?? [],
            planFileContent: planFileContent,
            fullToolInputText: fullToolInputText,
            permissionSuggestions: permissionSuggestionsDisplay,
            accountBadge: ClaudeAccountRegistry.badge(forTranscriptPath: transcriptPath)
        )
    }
}
