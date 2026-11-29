import SwiftUI

/// Unified per-notification shell. Renders two shapes:
/// - **Bubble** (speech bubble with tail) for requests (permissions, questions)
/// - **Card** (Canson ceremony panel) for toasts (task complete, plugin)
///
/// The shape is chosen automatically: if `startedAt`/`expiresAt` are set,
/// it's a toast → card. Otherwise it's a request → bubble.
///
/// Dark is a role, not a theme: the passive toast branch is the only part of
/// this shell that draws on `CansonCeremony` tokens. Request bubbles stay on
/// the light work surface, so the dark/light split lives here at the branch
/// level and never at the hosting panel.
struct NotificationView: View {
    @Environment(GlobalHotkeyManager.self) private var hotkeyManager

    let notification: NotificationMessage
    let style: NotificationStyle
    var requestContent: InteractionDisplayContent? = nil
    let actions: NotificationActions
    let mode: RequestDisplayMode
    let showShortcuts: Bool
    /// When both are set, renders as a Canson toast card with countdown bar.
    /// When nil, renders as a speech bubble (request).
    var startedAt: Date? = nil
    var expiresAt: Date? = nil

    private var isToast: Bool { startedAt != nil && expiresAt != nil }

    @Environment(\.speechBubbleTailSide) private var tailSide
    @Environment(\.speechBubbleTailPercent) private var tailPercent

    var body: some View {
        if isToast {
            toastCard
        } else {
            requestBubble
                .environment(\.colorScheme, .dark)
        }
    }

    // MARK: - Toast card (Canson panel, hairline border, countdown bar)

    private var toastCard: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                NotificationContentDispatcher(
                    style: style,
                    notification: notification,
                    requestContent: requestContent,
                    actions: actions,
                    mode: mode,
                    showShortcuts: showShortcuts
                )
                .frame(maxWidth: .infinity, alignment: .leading)

                // The dismiss shortcut advertises itself like the card
                // buttons do: hold Cmd, see the badge.
                if showShortcuts {
                    ActionBadge(label: hotkeyManager.dismissLabel)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            if let startedAt, let expiresAt {
                CountdownBar(startedAt: startedAt, expiresAt: expiresAt)
            }
        }
        // The HUD owns a canonical 280pt unscaled layout width. Fill that
        // proposal so nested spacers cannot collapse the renderer to its icon
        // widths and wrap the completion eyebrow one character per line.
        .frame(maxWidth: .infinity, alignment: .leading)
        .cansonCard()
        // Renderers draw on Canson here; force dark resolution so any system
        // colors (.primary/.secondary) in plugin renderers stay legible.
        .environment(\.colorScheme, .dark)
    }

    // MARK: - Request bubble (speech bubble with tail)

    private var requestBubble: some View {
        NotificationContentDispatcher(
            style: style,
            notification: notification,
            requestContent: requestContent,
            actions: actions,
            mode: mode,
            showShortcuts: showShortcuts
        )
        .padding(8)
        .padding(tailSide.paddingEdge, OverlayStyle.tailHeight)
        .background(OverlayStyle.cardBg)
        .clipShape(SpeechBubbleShape(tailSide: tailSide, tailPercent: tailPercent))
        .overlay(
            SpeechBubbleShape(tailSide: tailSide, tailPercent: tailPercent)
                .stroke(OverlayStyle.cardBorder, lineWidth: 1)
        )
        .compositingGroup()
    }
}

// MARK: - Countdown bar

/// 2pt Daidai bar on a white@10% track that drains from full to 0 between
/// `startedAt` and `expiresAt`. With click-to-dismiss it replaces the old
/// permanent hotkey "dismiss" hint.
private struct CountdownBar: View {
    let startedAt: Date
    let expiresAt: Date

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
            let total = max(0.001, expiresAt.timeIntervalSince(startedAt))
            let remaining = max(0, expiresAt.timeIntervalSince(context.date))
            let fraction = max(0, min(1, remaining / total))
            ZStack(alignment: .leading) {
                CansonCeremony.border
                GeometryReader { geo in
                    CansonCeremony.accent
                        .frame(width: geo.size.width * fraction)
                }
            }
            .frame(height: 2)
        }
    }
}
