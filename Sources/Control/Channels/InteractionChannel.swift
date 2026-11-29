import Foundation

struct ActiveInteractionPreparation {
    let request: InteractionRequest
    let message: NotificationMessage
    let resolvedToolUseId: String?
    let responseHandler: InteractionResponseHandling
}

struct PluginAskCreation {
    let id: UUID
    let pluginId: String
    let title: String
    let optionsCount: Int
    let payload: AskPayload
    let message: NotificationMessage
}

@MainActor
protocol InteractionChannelBackend: AnyObject {
    func prepareActiveInteraction(
        request: InteractionRequest,
        transport: ResponseTransport,
        responseHandler: InteractionResponseHandling
    ) -> ActiveInteractionPreparation?
    func persistActiveInteraction(_ preparation: ActiveInteractionPreparation, transport: ResponseTransport)
    func activeInteractionRemoteClosed(id: UUID)

    func persistPluginAsk(_ creation: PluginAskCreation, transport: ResponseTransport)
    func pluginAskRemoteClosed(id: UUID)
}

@MainActor
final class InteractionChannel {
    private weak var backend: (any InteractionChannelBackend)?

    init(backend: any InteractionChannelBackend) {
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

    @discardableResult
    func addAsk(
        pluginId: String,
        capabilityId: String? = nil,
        title: String,
        body: String? = nil,
        options: [AskOption],
        allowTextInput: Bool = false,
        priority: NotificationPriority = .high,
        transport: ResponseTransport
    ) -> UUID? {
        let id = UUID()
        let payload = AskPayload(
            pluginId: pluginId,
            capabilityId: capabilityId,
            title: title,
            body: body,
            options: options,
            allowTextInput: allowTextInput
        )
        guard let payloadData = try? JSONEncoder().encode(payload) else {
            print("[InteractionChannel] failed to encode plugin ask payload")
            return nil
        }
        let source = ControlSource(pluginId)

        let message = NotificationMessage(
            id: id,
            kind: .request,
            category: .pluginNotification,
            priority: priority,
            source: source.legacyAgentSource,
            sourceId: source.rawId,
            title: title,
            body: body,
            createdAt: Date(),
            isRead: false,
            readAt: nil,
            resolution: .pending,
            resolvedAt: nil,
            snoozedUntil: nil,
            archivedAt: nil,
            isActive: true,
            payloadType: PayloadType.ask,
            payload: payloadData
        )

        let creation = PluginAskCreation(
            id: id,
            pluginId: pluginId,
            title: title,
            optionsCount: options.count,
            payload: payload,
            message: message
        )

        backend?.persistPluginAsk(creation, transport: transport)
        transport.onRemoteClose { [weak backend] in
            Task { @MainActor in
                backend?.pluginAskRemoteClosed(id: id)
            }
        }

        return id
    }
}
