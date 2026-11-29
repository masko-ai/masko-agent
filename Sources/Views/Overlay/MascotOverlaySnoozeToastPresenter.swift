import AppKit
import SwiftUI

/// Owns the brief "Snoozed" confirmation surface. The panel survives mascot
/// teardown, but visibility still comes only from the shared surface arbiter.
@MainActor
final class MascotOverlaySnoozeToastPresenter {
    nonisolated static let surfaceDefinition = MaskoSurfaceDefinition(
        id: "host.snooze-confirmation",
        archetype: .notice
    )
    typealias DismissScheduler = (TimeInterval, @escaping @MainActor () -> Void) -> Void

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

    func show(minutes: Int, attachedTo mascotPanel: NSPanel) {
        dismiss()
        let mascotFrame = mascotPanel.frame
        let toastView = Text(Self.message(for: minutes))
            .font(MaskoType.label)
            .tracking(-0.2)
            .foregroundStyle(CansonCeremony.textPrimary)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .cansonCard()
            .padding(28)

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

        let fittingSize = controller.view.fittingSize
        toastPanel.setFrame(NSRect(
            x: mascotFrame.midX - fittingSize.width / 2,
            y: mascotFrame.midY - fittingSize.height / 2,
            width: fittingSize.width,
            height: fittingSize.height
        ), display: true)

        panel = toastPanel
        let presentationID = UUID()
        self.presentationID = presentationID
        onSurfaceParticipationChanged?()
        scheduleDismiss(1.5) { [weak self] in
            self?.dismiss(presentationID: presentationID)
        }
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
