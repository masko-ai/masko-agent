import Foundation

/// Read model consumed by every desktop renderer. It contains no app, card, or
/// view-specific policy; it only exposes the latest neutral arbiter verdicts.
@Observable
@MainActor
final class MaskoSurfaceDecisionStore {
    private(set) var decisionsById: [String: MaskoSurfaceParticipantDecision] = [:]
    private(set) var revision = 0
    var onDecisionsChanged: (([MaskoSurfaceParticipantDecision]) -> Void)?

    nonisolated init() {}

    func apply(_ decisions: [MaskoSurfaceParticipantDecision]) {
        let next = Dictionary(uniqueKeysWithValues: decisions.map {
            ($0.participant.id, $0)
        })
        guard next != decisionsById else { return }
        decisionsById = next
        revision &+= 1
        onDecisionsChanged?(decisions)
    }

    /// False until the arbiter has decided on this surface.
    func isVisible(_ id: String) -> Bool {
        decisionsById[id]?.isVisible ?? false
    }
}
