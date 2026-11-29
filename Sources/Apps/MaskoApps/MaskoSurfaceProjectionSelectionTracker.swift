import Foundation

/// Records selection inside shared host renderers before the selected host
/// enters surface arbitration. This keeps every reserved-surface presentation
/// queryable even when another speech, status, or toast projection wins.
final class MaskoSurfaceProjectionSelectionTracker {
    private struct Snapshot {
        let identity: MaskoSurfaceLifecycleIdentity
        let state: String
    }

    private var snapshotsByPresentationId: [String: Snapshot] = [:]

    func record(
        candidates: [MaskoSurfaceLifecycleIdentity],
        selectedPresentationIds: Set<String>,
        source: String,
        rendererSurfaceId: String
    ) {
        let uniqueCandidates = Dictionary(
            candidates.map { ($0.presentationId, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        var nextSnapshots: [String: Snapshot] = [:]

        for presentationId in uniqueCandidates.keys.sorted() {
            guard let identity = uniqueCandidates[presentationId] else { continue }
            let isSelected = selectedPresentationIds.contains(presentationId)
            let state = isSelected ? "selected" : "suppressed"
            nextSnapshots[presentationId] = Snapshot(identity: identity, state: state)
            guard snapshotsByPresentationId[presentationId]?.state != state else { continue }
            emit(
                identity: identity,
                source: source,
                rendererSurfaceId: rendererSurfaceId,
                from: snapshotsByPresentationId[presentationId]?.state ?? "projected",
                to: state,
                reason: isSelected ? nil : "projection_not_selected"
            )
        }

        for presentationId in snapshotsByPresentationId.keys.sorted()
        where nextSnapshots[presentationId] == nil {
            guard let previous = snapshotsByPresentationId[presentationId] else { continue }
            emit(
                identity: previous.identity,
                source: source,
                rendererSurfaceId: rendererSurfaceId,
                from: previous.state,
                to: "removed",
                reason: "projection_removed"
            )
        }

        snapshotsByPresentationId = nextSnapshots
    }

    private func emit(
        identity: MaskoSurfaceLifecycleIdentity,
        source: String,
        rendererSurfaceId: String,
        from: String,
        to: String,
        reason: String?
    ) {
        MaskoDeveloperTimeline.shared.emit(
            .surfaceProjectionSelectionChanged,
            source: source,
            outcome: nil,
            reason: reason,
            appId: identity.appId,
            surfaceId: identity.surfaceId,
            surfaceInstanceId: identity.instanceId,
            surfacePresentationId: identity.presentationId,
            from: from,
            to: to,
            details: [
                "renderer_surface": .string(rendererSurfaceId),
                "selected": .bool(to == "selected")
            ]
        )
    }
}
