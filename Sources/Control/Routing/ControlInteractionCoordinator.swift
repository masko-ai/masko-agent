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
    private var activeContinuations: [UUID: CheckedContinuation<Void, Never>] = [:]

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
            activeContinuations[request.id] = continuation
            let addedId = interactionAdder.add(
                request: request,
                transport: transport,
                responseHandler: responseHandler
            )
            if addedId == nil {
                activeContinuations.removeValue(forKey: request.id)
                continuation.resume()
            } else if transport.usesNativePromptHandoff, let addedId {
                nativePromptPreviewReleaser.releaseToNativePromptPreview(id: addedId)
            }
        }
    }

    func resumeAll() {
        for (_, continuation) in activeContinuations {
            continuation.resume()
        }
        activeContinuations.removeAll()
    }

    private func installResolvedHook() {
        lifecycleEvents.onResolved { [weak self] resolution, _ in
            self?.resumeIfActive(requestId: resolution.requestId)
        }
    }

    private func resumeIfActive(requestId: UUID) {
        guard let continuation = activeContinuations.removeValue(forKey: requestId) else { return }
        continuation.resume()
    }
}
