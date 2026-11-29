import Foundation

extension InteractionChannel {
    @discardableResult
    func add(
        event: AgentEvent,
        transport: ResponseTransport,
        responseHandler: InteractionResponseHandling
    ) -> UUID? {
        add(
            request: InteractionRequest(agentEvent: event),
            transport: transport,
            responseHandler: responseHandler
        )
    }
}
