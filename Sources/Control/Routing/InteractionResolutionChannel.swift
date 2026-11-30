import Foundation

enum InteractionResolutionKind {
    case decision(PermissionDecision, isExpired: Bool)
    case answers([String: String])
    case feedback(String)
    case permissions([PermissionSuggestion])
}

/// How an interaction ended beyond its `ResolutionOutcome`, for analytics:
/// what reached the agent, or why it closed without an answer.
/// `InteractionResolution` does not carry it, so the channel publishes it
/// while the resolution is reported.
enum InteractionEnding {
    /// An answer reached the agent's response handler.
    case answered(InteractionResolutionKind, request: InteractionRequest)
    /// The hook connection closed first, usually an answer in the terminal.
    case agentClosed
    /// The card's or pill's dismiss, or ⌘Esc on a native-prompt agent.
    case dismissed
    /// Removed without the person: a dead transport, an ended session, or a
    /// tool call that finished elsewhere.
    case removed
}

extension InteractionEnding {
    @MainActor private static var reported: (requestId: UUID, ending: InteractionEnding)?

    /// The ending of the resolution being reported right now, when it is the
    /// one of `requestId`.
    @MainActor
    static func current(for requestId: UUID) -> InteractionEnding? {
        guard let reported, reported.requestId == requestId else { return nil }
        return reported.ending
    }

    /// Runs `report`, which emits the resolution of `requestId`, with this
    /// ending as the current one.
    @MainActor
    func reporting(for requestId: UUID, _ report: () -> Void) {
        let previous = Self.reported
        Self.reported = (requestId, self)
        defer { Self.reported = previous }
        report()
    }
}

@MainActor
final class InteractionResolutionChannel {
    private weak var backend: NotificationStore?

    init(backend: NotificationStore) {
        self.backend = backend
    }

    func resolve(id: UUID, kind: InteractionResolutionKind) {
        guard let backend else { return }
        print("[masko-agent] resolve ENTRY id=\(id.uuidString.prefix(8)) requests.count=\(backend.activeInteractionRequestCount)")
        guard let execution = backend.activeInteractionExecution(for: id) else {
            print("[masko-agent] resolve(\(id.uuidString.prefix(8))) bailed - no active interaction execution")
            return
        }

        backend.removeCollapsedInteraction(id: id)

        let outcome = execution.responseHandler.handle(kind, request: execution.request)

        backend.completeInteractionRow(id: id, outcome: outcome, markRead: true)
        backend.removeActiveInteractionRuntimeState(for: id)
        backend.interactionMutationDidComplete()
        InteractionEnding.answered(kind, request: execution.request)
            .reporting(for: execution.resolution.requestId) {
                backend.interactionDidResolve(resolution: execution.resolution, outcome: outcome)
            }
    }

    /// Releases a held native prompt and keeps its card while the agent's
    /// own prompt shows. Only a transport that has something to release
    /// gets that exemption from liveness: a terminal fallback card must
    /// still leave when its transport is cancelled or expires (invariant I03).
    func releaseToNativePromptPreview(id: UUID) {
        guard let backend,
              let execution = backend.activeInteractionExecution(for: id),
              execution.usesNativePromptHandoff,
              execution.transport is NativePromptReleasing else { return }
        backend.markActiveInteractionReleasePreviewActive(for: id)
        execution.releaseNativePromptIfSupported()
        backend.interactionMutationDidComplete()
    }

    func activeInteractionRemoteClosed(id: UUID) {
        guard let backend else { return }
        print("[masko-agent] onRemoteClose fired for \(id.uuidString.prefix(8))")
        guard backend.activeInteractionReleasePreviewIsActive(for: id) != true else { return }
        completeActiveInteraction(id: id, outcome: .expired, ending: .agentClosed, markRead: false, backend: backend)
    }

    func silentRemove(id: UUID) {
        guard let backend else { return }
        print("[masko-agent] silentRemove ENTRY id=\(id.uuidString.prefix(8)) requests.count=\(backend.activeInteractionRequestCount) transports.count=\(backend.activeInteractionTransportCount)")
        guard let execution = backend.activeInteractionExecution(for: id) else {
            print("[masko-agent] silentRemove(\(id.uuidString.prefix(8))) - no request in map (already removed?)")
            return
        }

        print("[masko-agent] silentRemove(\(id.uuidString.prefix(8))) tool=\(execution.request.toolName ?? "?") sid=\(execution.request.sessionId ?? "?")")
        completeActiveInteraction(
            id: id,
            outcome: .unknown,
            ending: .removed,
            markRead: false,
            backend: backend,
            execution: execution
        )
        // The card is gone, so its held request must end too: a question the
        // agent moved past would otherwise wait out its own timeout (Hermes
        // 600 s) on a card nobody can see (invariant I01). After the removal,
        // so a transport that reports its close at once finds no card.
        execution.transport.cancel()
    }

    private func completeActiveInteraction(
        id: UUID,
        outcome: ResolutionOutcome,
        ending: InteractionEnding,
        markRead: Bool,
        backend: NotificationStore,
        execution existingExecution: ActiveInteractionExecution? = nil
    ) {
        guard let execution = existingExecution ?? backend.activeInteractionExecution(for: id) else {
            print("[masko-agent] completeActiveInteraction(\(id.uuidString.prefix(8))) - no active interaction execution")
            return
        }
        backend.removeCollapsedInteraction(id: id)
        backend.completeInteractionRow(id: id, outcome: outcome, markRead: markRead)
        backend.removeActiveInteractionRuntimeState(for: id)
        backend.interactionMutationDidComplete()
        ending.reporting(for: execution.resolution.requestId) {
            backend.interactionDidResolve(resolution: execution.resolution, outcome: outcome)
        }
    }

    func dismissFromOverlay(id: UUID) {
        guard let backend else { return }
        guard let execution = backend.activeInteractionExecution(for: id) else {
            silentRemove(id: id)
            return
        }

        execution.responseHandler.dismiss(request: execution.request)

        backend.removeCollapsedInteraction(id: id)
        backend.completeInteractionRow(id: id, outcome: .unknown, markRead: false)
        backend.removeActiveInteractionRuntimeState(for: id)
        backend.interactionMutationDidComplete()
        InteractionEnding.dismissed.reporting(for: execution.resolution.requestId) {
            backend.interactionDidResolve(resolution: execution.resolution, outcome: .unknown)
        }
    }

    func collapse(id: UUID) {
        backend?.collapseInteraction(id: id)
    }

    func expand(id: UUID) {
        backend?.expandInteraction(id: id)
    }

    func resolveAll(decision: PermissionDecision) {
        guard let backend else { return }
        for id in backend.resolvableActiveInteractionIDs {
            resolve(id: id, kind: .decision(decision, isExpired: false))
        }
    }
}
