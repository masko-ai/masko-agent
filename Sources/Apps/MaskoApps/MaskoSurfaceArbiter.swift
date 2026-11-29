import AppKit
import Foundation

/// Renderer-neutral input to visibility arbitration. It deliberately contains
/// no keyboard, focus, shortcut, exit, or app-specific state. Optional
/// lifecycle identity only correlates a host renderer with its public surface.
struct MaskoSurfaceParticipant: Equatable {
    let id: String
    let frame: NSRect
    let priority: Double
    let archetype: MaskoSurfaceArchetype
    let mode: MaskoAppSurfaceAttentionMode
    let multiplicityKey: String
    let cardinality: MaskoSurfaceCardinality
    let lifecycleIdentity: MaskoSurfaceLifecycleIdentity?
    let sequence: Int
    let createdAt: Date
    let updatedAt: Date

    init(
        id: String,
        frame: NSRect,
        priority: Double,
        archetype: MaskoSurfaceArchetype,
        mode: MaskoAppSurfaceAttentionMode = .background,
        multiplicityKey: String? = nil,
        cardinality: MaskoSurfaceCardinality? = nil,
        lifecycleIdentity: MaskoSurfaceLifecycleIdentity? = nil,
        sequence: Int = 0,
        createdAt: Date = .distantPast,
        updatedAt: Date = .distantPast
    ) {
        precondition(!id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "A surface participant requires an identity")
        precondition(priority.isFinite, "A surface priority must be finite")
        precondition((0...100).contains(priority), "A surface priority must be between 0 and 100")
        self.id = id
        self.frame = frame
        self.priority = priority
        self.archetype = archetype
        self.mode = mode
        self.multiplicityKey = multiplicityKey ?? id
        self.cardinality = cardinality ?? .one
        self.lifecycleIdentity = lifecycleIdentity
        self.sequence = sequence
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    func ordered(sequence: Int, firstSeenAt: Date) -> MaskoSurfaceParticipant {
        MaskoSurfaceParticipant(
            id: id,
            frame: frame,
            priority: priority,
            archetype: archetype,
            mode: mode,
            multiplicityKey: multiplicityKey,
            cardinality: cardinality,
            lifecycleIdentity: lifecycleIdentity,
            sequence: sequence,
            createdAt: firstSeenAt,
            updatedAt: updatedAt
        )
    }
}

struct MaskoSurfaceParticipantDecision: Equatable {
    let participant: MaskoSurfaceParticipant
    let isVisible: Bool
    let visibilityReason: String?
    let blockerId: String?
}

/// The sole owner of spatial visibility conflicts. Background surfaces compose
/// with one another but yield to exclusive and interrupt contenders.
/// Multiplicity is resolved before spatial comparison.
enum MaskoSurfaceArbiter {
    static func resolve(_ participants: [MaskoSurfaceParticipant]) -> [MaskoSurfaceParticipantDecision] {
        precondition(Set(participants.map(\.id)).count == participants.count, "Surface participant identities must be unique")
        let cardinalityBlockers = cardinalityBlockers(in: participants)
        let contenders = participants
            .filter { cardinalityBlockers[$0.id] == nil }
            .sorted(by: ranksAhead)
        var visibleContenders: [MaskoSurfaceParticipant] = []
        var decisionsById: [String: MaskoSurfaceParticipantDecision] = [:]

        for participant in contenders {
            let blocker = visibleContenders.first { winner in
                winner.frame.intersects(participant.frame)
                    && winnerClaimsOverlappingRegion(winner, over: participant)
            }
            if blocker == nil {
                visibleContenders.append(participant)
            }
            decisionsById[participant.id] = MaskoSurfaceParticipantDecision(
                participant: participant,
                isVisible: blocker == nil,
                visibilityReason: blocker == nil ? nil : "mode-preempted",
                blockerId: blocker?.id
            )
        }

        return participants.map { participant in
            if let blockerId = cardinalityBlockers[participant.id] {
                return MaskoSurfaceParticipantDecision(
                    participant: participant,
                    isVisible: false,
                    visibilityReason: "multiplicity-capacity",
                    blockerId: blockerId
                )
            }
            return decisionsById[participant.id] ?? MaskoSurfaceParticipantDecision(
                participant: participant,
                isVisible: true,
                visibilityReason: nil,
                blockerId: nil
            )
        }
    }

    private static func winnerClaimsOverlappingRegion(
        _ winner: MaskoSurfaceParticipant,
        over participant: MaskoSurfaceParticipant
    ) -> Bool {
        guard winner.mode.rank >= participant.mode.rank else { return false }
        return winner.mode != .background || participant.mode != .background
    }

    /// Frame-independent first stage of surface arbitration: a participant
    /// over its declaration's capacity is suppressed before any spatial check.
    private static func cardinalityBlockers(
        in participants: [MaskoSurfaceParticipant]
    ) -> [String: String] {
        var blockers: [String: String] = [:]
        for (_, group) in Dictionary(grouping: participants, by: \.multiplicityKey) {
            guard let policy = group.first?.cardinality,
                  group.allSatisfy({ $0.cardinality == policy }),
                  group.count > policy.limit else { continue }
            let limit = policy.limit
            let ordered: [MaskoSurfaceParticipant]
            switch policy {
            case .oneQueued:
                ordered = group.sorted {
                    if $0.createdAt != $1.createdAt { return $0.createdAt < $1.createdAt }
                    if $0.sequence != $1.sequence { return $0.sequence < $1.sequence }
                    return $0.id < $1.id
                }
            case .one, .stack:
                ordered = group.sorted(by: ranksAhead)
            }
            guard let winner = ordered.first else { continue }
            for suppressed in ordered.dropFirst(limit) {
                blockers[suppressed.id] = winner.id
            }
        }
        return blockers
    }

    static func ranksAhead(
        _ lhs: MaskoSurfaceParticipant,
        _ rhs: MaskoSurfaceParticipant
    ) -> Bool {
        if lhs.mode.rank != rhs.mode.rank { return lhs.mode.rank > rhs.mode.rank }
        if lhs.priority != rhs.priority { return lhs.priority > rhs.priority }
        if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
        if lhs.sequence != rhs.sequence { return lhs.sequence > rhs.sequence }
        return lhs.id < rhs.id
    }

    /// Physical back-to-front ordering. Visibility is already decided before
    /// this is called; preset layer, not attention, owns visual composition.
    static func rendersBehind(
        _ lhs: MaskoSurfaceParticipant,
        _ rhs: MaskoSurfaceParticipant
    ) -> Bool {
        let lhsLayer = lhs.archetype.layer.rank
        let rhsLayer = rhs.archetype.layer.rank
        if lhsLayer != rhsLayer { return lhsLayer < rhsLayer }
        return ranksAhead(rhs, lhs)
    }
}
