import Foundation

/// Bundle of callbacks a renderer can invoke when the user interacts with a notification.
/// Passed into the notification views so they never touch stores directly.
@MainActor
struct NotificationActions {
    /// Allow/deny a permission-style notification.
    let decide: (PermissionDecision) -> Void
    /// Submit structured answers (AskUserQuestion, elicitation forms).
    let answer: ([String: String]) -> Void
    /// Submit free-text feedback attached to a deny decision.
    let feedback: (String) -> Void
    /// Submit allow-with-updated-permissions (plan mode refinement).
    let allowWithPermissions: ([PermissionSuggestion]) -> Void
    /// Dismiss / defer the notification without resolving it.
    let later: () -> Void
    /// Remove the notification from the overlay without approving or denying it.
    let dismiss: () -> Void
    /// Toggle expand/collapse mode for renderers that support it.
    let toggleExpanded: () -> Void
    /// Focus the terminal/source that owns this request.
    let focus: () -> Void
    /// Ask the overlay host to make compact text input key.
    let requestTextInputFocus: () -> Void
    /// Return per-request UI state owned by the Control interaction registry.
    let interactionState: (UUID) -> RequestInteractionState

    static let noop = NotificationActions(
        decide: { _ in },
        answer: { _ in },
        feedback: { _ in },
        allowWithPermissions: { _ in },
        later: {},
        dismiss: {},
        toggleExpanded: {},
        focus: {},
        requestTextInputFocus: {},
        interactionState: { _ in RequestInteractionState() }
    )
}
