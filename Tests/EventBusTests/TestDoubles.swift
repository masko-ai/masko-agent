import Foundation
@testable import masko

// MARK: - MockResponseTransport

/// A spy ``ResponseTransport`` that records every call made against it.
///
/// Used by test suites to assert that the correct ``PermissionOutcome``
/// dispatch method fired with the expected payload — without needing a
/// real `HookConnectionTransport` or network connection.
@MainActor
final class MockResponseTransport: @preconcurrency ResponseTransport {
    var capabilities: Set<ResponseCapability> = [
        .permissionResponse, .textInput, .updatedInput, .updatedPermissions
    ]

    nonisolated var isAlive: Bool {
        // Keep alive unless explicitly killed via killTransport()
        return _isAlive.withLock { $0 }
    }

    private let _isAlive: Lock<Bool> = Lock(true)

    /// Every ``sendDecision(_:)`` call in order.
    var decisionCalls: [PermissionDecision] = []
    /// Every ``sendAllowWithUpdatedInput(_:)`` call in order.
    var updatedInputCalls: [[String: Any]] = []
    /// Every ``sendAllowWithUpdatedPermissions(_:)`` call in order.
    var updatedPermissionCalls: [[[String: Any]]] = []
    /// Number of times ``cancel()`` was called.
    var cancelCount: Int = 0

    private var remoteCloseHandlers: [() -> Void] = []

    nonisolated init() {}

    nonisolated func sendDecision(_ decision: PermissionDecision) {
        Task { @MainActor in self.decisionCalls.append(decision) }
    }

    nonisolated func sendAllowWithUpdatedInput(_ updatedInput: [String: Any]) {
        Task { @MainActor in self.updatedInputCalls.append(updatedInput) }
    }

    nonisolated func sendAllowWithUpdatedPermissions(_ permissions: [[String: Any]]) {
        Task { @MainActor in self.updatedPermissionCalls.append(permissions) }
    }

    nonisolated func cancel() {
        Task { @MainActor in self.cancelCount += 1 }
    }

    nonisolated func onRemoteClose(_ handler: @escaping () -> Void) {
        Task { @MainActor in self.remoteCloseHandlers.append(handler) }
    }

    /// Simulate the caller (e.g. curl) closing the connection. Fires all
    /// registered `onRemoteClose` handlers.
    func simulateRemoteClose() {
        _isAlive.withLock { $0 = false }
        for handler in remoteCloseHandlers { handler() }
    }
}

// MARK: - TestInteractionResponseHandler

final class TestInteractionResponseHandler: InteractionResponseHandling {
    private let transport: ResponseTransport

    init(transport: ResponseTransport) {
        self.transport = transport
    }

    func handle(_ kind: InteractionResolutionKind, request: InteractionRequest) -> ResolutionOutcome {
        switch kind {
        case let .decision(decision, isExpired):
            if transport.usesNativePromptHandoff {
                transport.releaseNativePromptIfSupported()
                return isExpired ? .expired : .unknown
            }
            transport.sendDecision(decision)
            return isExpired ? .expired : (decision == .allow ? .allowed : .denied)
        case let .answers(answers):
            var input = request.toolInputValues
            input["answers"] = answers
            transport.sendAllowWithUpdatedInput(input)
            return .allowed
        case let .feedback(feedback):
            var input = request.toolInputValues
            input["userFeedback"] = feedback
            transport.sendAllowWithUpdatedInput(input)
            return .allowed
        case let .permissions(suggestions):
            transport.sendAllowWithUpdatedPermissions(suggestions.map(\.toDict))
            return .allowed
        }
    }

    func dismiss(request: InteractionRequest) {
        if transport.usesNativePromptHandoff {
            transport.releaseNativePromptIfSupported()
        } else {
            transport.cancel()
        }
    }

    func resolveDuplicate(request: InteractionRequest) {
        transport.resolveDuplicateInteraction()
    }
}

func testInteraction(
    sourceId: String = "test",
    event: AgentEvent,
    transport: ResponseTransport
) -> InteractionSubmission {
    InteractionSubmission(
        sourceId: sourceId,
        request: InteractionRequest(agentEvent: event),
        transport: transport,
        responseHandler: TestInteractionResponseHandler(transport: transport)
    )
}

extension InteractionChannel {
    @discardableResult
    func add(request: InteractionRequest, transport: ResponseTransport) -> UUID? {
        add(
            request: request,
            transport: transport,
            responseHandler: TestInteractionResponseHandler(transport: transport)
        )
    }

    @discardableResult
    func add(event: AgentEvent, transport: ResponseTransport) -> UUID? {
        add(
            event: event,
            transport: transport,
            responseHandler: TestInteractionResponseHandler(transport: transport)
        )
    }
}

// MARK: - Simple mutex for nonisolated isAlive

private final class Lock<T>: @unchecked Sendable {
    private var value: T
    private let lock = NSLock()

    init(_ value: T) { self.value = value }

    func withLock<R>(_ body: (inout T) -> R) -> R {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }
}
