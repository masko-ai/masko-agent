import SwiftUI

/// Switches on `NotificationStyle` and returns the right renderer view.
/// Adding a new built-in style = one case here + one file in `Renderers/`.
struct NotificationContentDispatcher: View {
    let style: NotificationStyle
    let notification: NotificationMessage
    let requestContent: InteractionDisplayContent?
    let actions: NotificationActions
    let mode: RequestDisplayMode
    let showShortcuts: Bool

    var body: some View {
        switch style {
        case .taskComplete(let projectName, let accountBadge):
            SessionCompleteRenderer(projectName: projectName, accountBadge: accountBadge)

        case .plain(let payload):
            PlainRenderer(payload: payload)

        case .card(let payload):
            CardRenderer(payload: payload)

        case .request(let payload):
            if let requestContent {
                RequestContentView(
                    state: payload.state,
                    content: requestContent,
                    mode: mode,
                    onDecision: actions.decide,
                    onAnswers: actions.answer,
                    onFeedback: actions.feedback,
                    onAllowWithPermissions: actions.allowWithPermissions,
                    onLater: actions.later,
                    onDismiss: actions.dismiss,
                    onToggleMode: actions.toggleExpanded,
                    onFocus: actions.focus,
                    onRequestTextInputFocus: actions.requestTextInputFocus,
                    interactionState: actions.interactionState(requestContent.id),
                    projectName: nil,
                    showShortcuts: showShortcuts
                )
            }
        }
    }
}
