import Foundation

/// Visual style of a notification, determining which renderer draws the content.
///
/// Toast styles: `.taskComplete`, `.plain`: passive, auto-dismiss.
/// `.request`: interactive, waits for the user. Tool approval, plan approval,
/// question and form all draw through `RequestContentView`, which reads
/// `InteractionDisplayState.requestStyle` for its small visual differences.
enum NotificationStyle: Equatable {
    // MARK: - Toast styles (passive, auto-dismiss)

    /// Task/session finished. Checkmark + project name + "Task completed".
    case taskComplete(projectName: String, accountBadge: ClaudeAccountRegistry.Badge? = nil)
    /// Simple title + body text. Generic status messages.
    case plain(PlainPayload)

    // MARK: - Request style (interactive, waits for user)

    case request(RequestPayload)
}

// MARK: - Payloads

struct PlainPayload: Equatable {
    let title: String
    let body: String?
}

/// Payload for every request kind. Carries the request Display
/// model used by the request renderer.
struct RequestPayload: Equatable {
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.permissionId == rhs.permissionId }
    let permissionId: UUID
    let state: InteractionDisplayState
}
