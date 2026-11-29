import Foundation

// MARK: - Overlay descriptors

/// A mascot-anchored overlay retained by the shared host renderer. Today the
/// only one is the radial app menu (selection state lives in `AppMenuStore`).
struct MascotOverlay: Identifiable {
    /// Stable identity used by the shared surface arbiter and lifecycle owner.
    let participantID: String

    var id: String { participantID }
}

// MARK: - MascotOverlayStore

/// Presentation state for mascot-anchored overlays.
///
/// One shared child panel (installed by `MascotPanelBuilder`) composes
/// every overlay made visible by `MaskoSurfaceArbiter`. This store retains
/// suppressed presentations so they can resume, but it never decides policy.
@Observable
@MainActor
final class MascotOverlayStore {
    /// All currently presented overlays, keyed by arbiter participant identity.
    /// Suppressed presentations remain here so they can resume when a winner
    /// clears.
    private(set) var overlaysByParticipantID: [String: MascotOverlay] = [:]
    private(set) var hostParticipationsByID: [String: MaskoSurfaceParticipation] = [:]
    private var visibleParticipantIDs: [String] = []
    var onHostPresentationChanged: (() -> Void)?

    /// Nonisolated so this can be used as a default-argument value for the
    /// `@MainActor` overlay context structs (default args evaluate in a
    /// nonisolated context). Only sets stored defaults, so it is actor-safe.
    nonisolated init() {}

    // MARK: - Presentation

    /// Present host-owned space content and its arbiter declaration.
    func presentHost(
        _ overlay: MascotOverlay,
        participation: MaskoSurfaceParticipation
    ) {
        precondition(
            overlay.participantID == participation.id,
            "A renderer and its surface participation must share one identity"
        )
        if overlaysByParticipantID[overlay.participantID] != nil,
           hostParticipationsByID[overlay.participantID] == participation {
            return
        }
        overlaysByParticipantID[overlay.participantID] = overlay
        hostParticipationsByID[overlay.participantID] = participation
        onHostPresentationChanged?()
    }

    /// Dismiss an overlay. The surface coordinator re-runs arbitration.
    func dismiss(participantID: String) {
        guard overlaysByParticipantID.removeValue(forKey: participantID) != nil else { return }
        if hostParticipationsByID.removeValue(forKey: participantID) != nil {
            onHostPresentationChanged?()
        }
    }

    /// True while a participant is present, whether selected or suppressed.
    func isPresented(participantID: String) -> Bool {
        overlaysByParticipantID[participantID] != nil
    }

    var hostSurfaceParticipations: [MaskoSurfaceParticipation] {
        Array(hostParticipationsByID.values)
    }

    // MARK: - Arbitration

    func applySurfaceDecisions(_ decisions: [MaskoSurfaceParticipantDecision]) {
        visibleParticipantIDs = decisions
            .filter(\.isVisible)
            .sorted { lhs, rhs in
                MaskoSurfaceArbiter.rendersBehind(lhs.participant, rhs.participant)
            }
            .map(\.participant.id)
    }

    /// Visible overlays in physical back-to-front order.
    var activeOverlays: [MascotOverlay] {
        visibleParticipantIDs.compactMap { overlaysByParticipantID[$0] }
    }

    var activeRendererIDs: [String] {
        activeOverlays.map(\.participantID)
    }

    /// The topmost visible overlay, which owns semantic commands.
    var commandRendererID: String? {
        activeOverlays.last?.participantID
    }
}
