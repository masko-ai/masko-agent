import Foundation

struct ActiveInteractionPreparation {
    let request: InteractionRequest
    let message: NotificationMessage
    let resolvedToolUseId: String?
    let responseHandler: InteractionResponseHandling
}

@MainActor
final class InteractionChannel {
    private weak var backend: NotificationStore?

    init(backend: NotificationStore) {
        self.backend = backend
    }

    @discardableResult
    func add(
        request: InteractionRequest,
        transport: ResponseTransport,
        responseHandler: InteractionResponseHandling
    ) -> UUID? {
        guard let backend,
              let preparation = backend.prepareActiveInteraction(
                request: request,
                transport: transport,
                responseHandler: responseHandler
              ) else {
            return nil
        }

        backend.persistActiveInteraction(preparation, transport: transport)

        let id = preparation.message.id
        transport.onRemoteClose { [weak backend] in
            Task { @MainActor in
                backend?.activeInteractionRemoteClosed(id: id)
            }
        }

        return id
    }
}
