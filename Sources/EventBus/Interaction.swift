import Foundation

/// Raw connector envelope for an interaction: something the user must respond
/// to before the connector can proceed.
///
/// Connector sources create this type. It deliberately has no response
/// handler; a system app must interpret it and create an
/// ``InteractionSubmission`` before anything can enter Control.
struct ConnectorInteraction {
    /// The id of the source that produced the interaction (e.g.
    /// `"claude-code"`, `"codex"`, or a Masko app id).
    let sourceId: String

    /// The interaction facts Control can display and route.
    let request: InteractionRequest

    /// The transport that will receive the outcome, for example
    /// ``HookConnectionTransport`` for Claude Code.
    let transport: ResponseTransport

    init(
        sourceId: String,
        request: InteractionRequest,
        transport: ResponseTransport
    ) {
        self.sourceId = sourceId
        self.request = request
        self.transport = transport
    }

    func withResponseHandler(_ handler: InteractionResponseHandling) -> InteractionSubmission {
        InteractionSubmission(
            sourceId: sourceId,
            request: request,
            transport: transport,
            responseHandler: handler
        )
    }
}

/// App-owned submission of an interaction into Control.
///
/// This is the only interaction type ``EventBus/interact(_:)`` accepts. The
/// required handler is the business boundary: Control can display and route
/// the answer, but the app decides what the answer means for its connector.
struct InteractionSubmission {
    let sourceId: String
    let request: InteractionRequest
    let transport: ResponseTransport
    let responseHandler: InteractionResponseHandling
}
