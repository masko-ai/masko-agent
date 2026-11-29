import Foundation

/// Where a permission answer came from, for analytics: the surface, the
/// input, and whether Allow All or Deny All sent it. Routing never reads it.
struct ControlResponseOrigin: Equatable {
    /// The `surface` of `desktop_permission_*` answers.
    enum Surface: String, CaseIterable {
        case mascotCard = "mascot_card"
        case expandedCard = "expanded_card"
        case collapsedPill = "collapsed_pill"
    }

    /// The `input` of an answer.
    enum Input: String, CaseIterable {
        case click, shortcut
    }

    let surface: Surface
    let input: Input
    let bulk: Bool
}

extension ControlResponseOrigin {
    /// The origin of the answer being routed right now. Answers run on the
    /// main actor and resolve before their call returns, so a scope around
    /// the call is enough: the analytics coordinator reads it while the
    /// resolution is reported.
    @MainActor private(set) static var current: ControlResponseOrigin?
    /// True while a keyboard shortcut handler runs (`byShortcut`).
    @MainActor private static var isShortcutRunning = false

    /// Runs `answer`, which routes an answer from `surface`, with that
    /// origin. Without an explicit `input` it is `shortcut` inside
    /// `byShortcut` and `click` otherwise. The answer runs exactly as it
    /// would without it.
    @MainActor
    static func answer(
        from surface: Surface,
        input: Input? = nil,
        bulk: Bool = false,
        _ answer: () -> Void
    ) {
        let previous = current
        current = ControlResponseOrigin(
            surface: surface,
            input: input ?? (isShortcutRunning ? .shortcut : .click),
            bulk: bulk
        )
        defer { current = previous }
        answer()
    }

    /// Runs a keyboard shortcut handler (⌘Return reaches the cards through
    /// `confirmTrigger`): the answers it routes report `input: shortcut`.
    @MainActor
    static func byShortcut(_ handler: () -> Void) {
        let previous = isShortcutRunning
        isShortcutRunning = true
        defer { isShortcutRunning = previous }
        handler()
    }
}
