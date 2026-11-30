import Foundation

/// Owns the async continuation lifecycle for active interactions.
///
/// EventBus still records sessions, fires observers, and captures traffic logs.
/// This coordinator only handles the control-plane suspension boundary:
/// park the caller, add the active notification, resume on resolution, handle
/// duplicate fast-paths, and unblock parked callers on shutdown.
@MainActor
final class ControlInteractionCoordinator {
    private let interactionAdder: InteractionChannel
    private let nativePromptPreviewReleaser: InteractionResolutionChannel
    private let lifecycleEvents: ControlInteractionLifecycleEvents
    /// Parked callers per request id, oldest first. A list, not one slot: a
    /// second interact with the same request id must not overwrite the first
    /// caller, which would then never resume (invariant I02).
    private var activeContinuations: [UUID: [(token: UUID, continuation: CheckedContinuation<Void, Never>)]] = [:]

    init(
        interactionAdder: InteractionChannel,
        nativePromptPreviewReleaser: InteractionResolutionChannel,
        lifecycleEvents: ControlInteractionLifecycleEvents
    ) {
        self.interactionAdder = interactionAdder
        self.nativePromptPreviewReleaser = nativePromptPreviewReleaser
        self.lifecycleEvents = lifecycleEvents
        installResolvedHook()
    }

    func interact(
        request: InteractionRequest,
        transport: ResponseTransport,
        responseHandler: InteractionResponseHandling
    ) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let token = UUID()
            activeContinuations[request.id, default: []].append((token, continuation))
            let addedId = interactionAdder.add(
                request: request,
                transport: transport,
                responseHandler: responseHandler
            )
            if addedId == nil {
                // Refused (a duplicate): only this caller returns; an earlier
                // caller with the same id keeps waiting for its own card.
                if takeContinuation(requestId: request.id, token: token) != nil {
                    continuation.resume()
                }
            } else if transport.usesNativePromptHandoff, let addedId {
                nativePromptPreviewReleaser.releaseToNativePromptPreview(id: addedId)
            }
        }
    }

    func resumeAll() {
        let parked = activeContinuations.values.flatMap { $0 }
        activeContinuations.removeAll()
        for entry in parked {
            entry.continuation.resume()
        }
    }

    private func installResolvedHook() {
        lifecycleEvents.onResolved { [weak self] resolution, _ in
            self?.resumeIfActive(requestId: resolution.requestId)
        }
    }

    /// One resolution resumes one caller, the oldest of its request id.
    private func resumeIfActive(requestId: UUID) {
        guard let first = activeContinuations[requestId]?.first else { return }
        _ = takeContinuation(requestId: requestId, token: first.token)
        first.continuation.resume()
    }

    private func takeContinuation(requestId: UUID, token: UUID) -> CheckedContinuation<Void, Never>? {
        guard var parked = activeContinuations[requestId],
              let index = parked.firstIndex(where: { $0.token == token }) else { return nil }
        let taken = parked.remove(at: index)
        activeContinuations[requestId] = parked.isEmpty ? nil : parked
        return taken.continuation
    }
}
