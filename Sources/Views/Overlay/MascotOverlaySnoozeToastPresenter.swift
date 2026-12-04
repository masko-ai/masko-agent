import AppKit
import SwiftUI

/// Owns the brief notice shown where the mascot was when it leaves the desk:
/// "Snoozed for 1 hour" or "Hidden", with the way to bring it back. The panel
/// survives mascot teardown, but visibility still comes only from the shared
/// surface arbiter.
@MainActor
final class MascotOverlaySnoozeToastPresenter {
    nonisolated static let surfaceDefinition = MaskoSurfaceDefinition(
        id: "host.snooze-confirmation",
        archetype: .notice
    )
    typealias DismissScheduler = (TimeInterval, @escaping @MainActor () -> Void) -> Void

    /// Why the mascot left the desk.
    enum Notice: Equatable {
        case snoozed(minutes: Int)
        case hidden
    }

    /// The second line of every notice. The menu bar's Show mascot ends a
    /// snooze and undoes a hide, and it is the one control left on screen.
    static let wayBack = "Bring me back from the Masko icon in the menu bar"
    /// Long enough to read both lines.
    static let visibleSeconds: TimeInterval = 4
    /// The clear space around the card, for its shadow.
    static let cardInset: CGFloat = 28

    private let scheduleDismiss: DismissScheduler
    private var panel: OverlayPanel?
    private var presentationID: UUID?
    var onSurfaceParticipationChanged: (() -> Void)?

    var surfaceParticipation: MaskoSurfaceParticipation? {
        guard panel != nil else { return nil }
        return Self.surfaceDefinition.participation(attention: MaskoSurfaceAttention(
            mode: .background,
            priority: 40
        ))
    }

    var surfaceFrame: NSRect? { panel?.frame }

    init(scheduleDismiss: DismissScheduler? = nil) {
        self.scheduleDismiss = scheduleDismiss ?? Self.defaultDismissScheduler
    }

    func show(_ notice: Notice, attachedTo mascotPanel: NSPanel) {
        dismiss()
        let mascotFrame = mascotPanel.frame
        let toastView = VStack(spacing: 3) {
            Text(Self.title(for: notice))
                .font(MaskoType.label)
                .tracking(-0.2)
                .foregroundStyle(CansonCeremony.textPrimary)
            Text(Self.wayBack)
                .font(MaskoType.caption)
                .foregroundStyle(CansonCeremony.textMuted)
        }
        .multilineTextAlignment(.center)
        .fixedSize()
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .cansonCard()
        .padding(Self.cardInset)

        let toastPanel = OverlayPanel(contentRect: NSRect(
            x: mascotFrame.midX - 80,
            y: mascotFrame.midY - 16,
            width: 160,
            height: 32
        ))
        toastPanel.isMovableByWindowBackground = false
        toastPanel.appearance = NSAppearance.maskoOverlay

        let controller = TransparentHostingController(rootView: toastView)
        toastPanel.contentView = controller.view
        toastPanel.contentViewController = controller

        toastPanel.setFrame(Self.frame(
            size: controller.view.fittingSize,
            over: mascotFrame,
            within: (mascotPanel.screen ?? NSScreen.main)?.visibleFrame
        ), display: true)

        panel = toastPanel
        let presentationID = UUID()
        self.presentationID = presentationID
        onSurfaceParticipationChanged?()
        scheduleDismiss(Self.visibleSeconds) { [weak self] in
            self?.dismiss(presentationID: presentationID)
        }
    }

    /// Centered on the mascot, then moved so the card stays on the screen:
    /// the mascot often sits in a corner and the card is wider than it. Pure.
    static func frame(size: CGSize, over mascotFrame: CGRect, within screen: CGRect?) -> CGRect {
        var origin = CGPoint(x: mascotFrame.midX - size.width / 2, y: mascotFrame.midY - size.height / 2)
        if let screen {
            // The card sits `cardInset` inside the panel; keep the card, not
            // its clear margin, a few points from the edge.
            let slack = cardInset - 8
            let xRange = (screen.minX - slack) ... max(screen.minX - slack, screen.maxX + slack - size.width)
            let yRange = (screen.minY - slack) ... max(screen.minY - slack, screen.maxY + slack - size.height)
            origin.x = min(max(origin.x, xRange.lowerBound), xRange.upperBound)
            origin.y = min(max(origin.y, yRange.lowerBound), yRange.upperBound)
        }
        return CGRect(origin: origin, size: size)
    }

    func applySurfaceDecisions(_ decisions: [MaskoSurfaceParticipantDecision]) {
        guard let panel else { return }
        let isVisible = decisions.first {
            $0.participant.id == Self.surfaceDefinition.id
        }?.isVisible == true
        if isVisible {
            panel.orderFrontRegardless()
        } else {
            panel.orderOut(nil)
        }
    }

    private func dismiss(presentationID: UUID? = nil) {
        if let presentationID, presentationID != self.presentationID { return }
        guard let panel else { return }
        self.panel = nil
        self.presentationID = nil
        panel.close()
        onSurfaceParticipationChanged?()
    }

    static func title(for notice: Notice) -> String {
        switch notice {
        case let .snoozed(minutes): return message(for: minutes)
        case .hidden: return "Hidden"
        }
    }

    static func message(for minutes: Int) -> String {
        if minutes == 0 {
            return "Snoozed"
        }
        if minutes < 60 {
            return "Snoozed for \(minutes) min"
        }
        return "Snoozed for \(minutes / 60) hour\(minutes >= 120 ? "s" : "")"
    }

    private static func defaultDismissScheduler(
        delay: TimeInterval,
        dismiss: @escaping @MainActor () -> Void
    ) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            Task { @MainActor in dismiss() }
        }
    }
}
