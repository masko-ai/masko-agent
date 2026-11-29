import AppKit
import Foundation

/// Coordinates one arbitration pass across the host-rendered surfaces next to
/// the mascot (agent cards, the session switcher, the dial, speech, the
/// snooze toast). Renderers contribute participants and consume decisions;
/// neither renderer owns visibility policy or invokes the arbiter directly.
@MainActor
final class MaskoSurfaceCoordinator {
    private let decisionStore: MaskoSurfaceDecisionStore
    private var hostParticipantProvider: () -> [MaskoSurfaceParticipant] = { [] }
    private var hostDecisionConsumer: ([MaskoSurfaceParticipantDecision]) -> Void = { _ in }
    private var verdictLogCache: [String: MaskoSurfaceVerdictLogSnapshot] = [:]
    private var hostOrderByID: [String: (sequence: Int, firstSeenAt: Date)] = [:]
    private var nextHostSequence = 0
    private var isReconciling = false
    private var reconciliationScheduled = false
    private var pendingReconciliationReasons: Set<String> = []

    init(decisionStore: MaskoSurfaceDecisionStore = MaskoSurfaceDecisionStore()) {
        self.decisionStore = decisionStore
    }

    func connectHost(
        participants: @escaping () -> [MaskoSurfaceParticipant],
        applyDecisions: @escaping ([MaskoSurfaceParticipantDecision]) -> Void
    ) {
        hostParticipantProvider = participants
        hostDecisionConsumer = applyDecisions
    }

    /// Reconcile immediately so the caller observes the decisions produced by
    /// the same mutation.
    func reconcile(reason: String = "state_changed") {
        guard !isReconciling else { return }
        isReconciling = true
        defer { isReconciling = false }

        let participants = orderedHostParticipants(hostParticipantProvider())
        let decisions = MaskoSurfaceArbiter.resolve(participants)
        Self.logVerdictChanges(decisions: decisions, previous: &verdictLogCache)
        decisionStore.apply(decisions)
        hostDecisionConsumer(decisions)
    }

    private func orderedHostParticipants(
        _ participants: [MaskoSurfaceParticipant]
    ) -> [MaskoSurfaceParticipant] {
        let activeIDs = Set(participants.map(\.id))
        hostOrderByID = hostOrderByID.filter { activeIDs.contains($0.key) }
        return participants.map { participant in
            let order: (sequence: Int, firstSeenAt: Date)
            if let existing = hostOrderByID[participant.id] {
                order = existing
            } else {
                nextHostSequence += 1
                order = (nextHostSequence, Date())
                hostOrderByID[participant.id] = order
            }
            return participant.ordered(
                sequence: order.sequence,
                firstSeenAt: order.firstSeenAt
            )
        }
    }

    /// Coalesce host state changes into one main-actor reconciliation. This is
    /// event-driven and must not be called from mascot movement ticks; attached
    /// panels follow the mascot through AppKit child-window positioning.
    func scheduleReconciliation(reason: String = "state_changed") {
        pendingReconciliationReasons.insert(reason)
        guard !reconciliationScheduled else { return }
        reconciliationScheduled = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.reconciliationScheduled = false
            let reason = self.pendingReconciliationReasons.sorted().joined(separator: "+")
            self.pendingReconciliationReasons.removeAll()
            self.reconcile(reason: reason)
        }
    }

    /// Emit one canonical verdict event per participant, but only when that
    /// participant's outcome changed since the last pass, so the log reads as
    /// transitions, not a per-pass firehose of identical lines. `previous` is
    /// the caller-owned change cache, keyed by participant id; a participant
    /// that vanished this pass is logged once as removed and dropped.
    static func logVerdictChanges(
        decisions: [MaskoSurfaceParticipantDecision],
        previous: inout [String: MaskoSurfaceVerdictLogSnapshot]
    ) {
        var seen: Set<String> = []
        for decision in decisions {
            let row = decision.participant
            let lifecycle = row.lifecycleIdentity
            let zone = row.archetype.layer.rawValue
            seen.insert(row.id)
            // A blocker change is an important arbitration transition even if
            // the surface stays suppressed in the same zone.
            let signature = "\(lifecycle?.presentationId ?? "")|\(decision.isVisible)|\(decision.visibilityReason ?? "")|\(zone)|\(decision.blockerId ?? "")"
            guard previous[row.id]?.signature != signature else { continue }
            previous[row.id] = MaskoSurfaceVerdictLogSnapshot(
                signature: signature,
                appId: lifecycle?.appId,
                surfaceId: lifecycle?.surfaceId ?? row.id,
                instanceId: lifecycle?.instanceId,
                presentationId: lifecycle?.presentationId
            )
            MaskoDeveloperTimeline.shared.emit(
                .arbitrationVerdictChanged,
                source: "surface-arbiter",
                level: .detail,
                outcome: nil,
                reason: decision.visibilityReason,
                appId: lifecycle?.appId,
                surfaceId: lifecycle?.surfaceId ?? row.id,
                surfaceInstanceId: lifecycle?.instanceId,
                surfacePresentationId: lifecycle?.presentationId,
                details: [
                    "identity": .string(row.id),
                    "renderer_surface": .string(row.id),
                    "zone": .string(zone),
                    "archetype": .string(row.archetype.rawValue),
                    "mode": .string(row.mode.rawValue),
                    "priority": .double(row.priority),
                    "layer": .string(zone),
                    "visible": .bool(decision.isVisible),
                    "blocker": decision.blockerId.map(MaskoTimelineValue.string) ?? .null
                ]
            )
        }
        for goneId in previous.keys where !seen.contains(goneId) {
            guard let gone = previous.removeValue(forKey: goneId) else { continue }
            MaskoDeveloperTimeline.shared.emit(
                .arbitrationVerdictChanged,
                source: "surface-arbiter",
                level: .detail,
                outcome: nil,
                reason: "removed",
                appId: gone.appId,
                surfaceId: gone.surfaceId,
                surfaceInstanceId: gone.instanceId,
                surfacePresentationId: gone.presentationId,
                details: [
                    "identity": .string(goneId),
                    "visible": .bool(false)
                ]
            )
        }
    }
}

struct MaskoSurfaceVerdictLogSnapshot {
    let signature: String
    let appId: String?
    let surfaceId: String
    let instanceId: String?
    let presentationId: String?
}
