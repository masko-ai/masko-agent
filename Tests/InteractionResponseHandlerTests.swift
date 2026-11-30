import XCTest
@testable import masko

final class InteractionResponseHandlerTests: XCTestCase {
    private func request() -> InteractionRequest {
        InteractionRequest(
            id: UUID(),
            toolInput: ["command": AnyCodable("ls")],
            assistantDisplayName: "Test Agent"
        )
    }

    func testTransportHandlerPreservesDecisionSemantics() {
        let transport = ImmediateResponseTransport(capabilities: [.permissionResponse])
        let handler = TransportInteractionResponseHandler(transport: transport)
        let request = request()

        XCTAssertEqual(handler.handle(.decision(.allow, isExpired: false), request: request), .allowed)
        XCTAssertEqual(handler.handle(.decision(.deny, isExpired: false), request: request), .denied)
        XCTAssertEqual(handler.handle(.decision(.allow, isExpired: true), request: request), .expired)
        XCTAssertEqual(transport.decisions, [.allow, .deny, .allow])
    }

    func testTransportHandlerPreservesUpdatedPayloadSemantics() {
        let transport = ImmediateResponseTransport(capabilities: [.updatedInput, .updatedPermissions])
        let handler = TransportInteractionResponseHandler(transport: transport)
        let request = request()
        let suggestion = PermissionSuggestion(
            type: "setMode",
            destination: nil,
            behavior: nil,
            rules: nil,
            mode: "acceptEdits"
        )

        XCTAssertEqual(handler.handle(.answers(["choice": "A"]), request: request), .allowed)
        XCTAssertEqual(handler.handle(.feedback("Try again"), request: request), .allowed)
        XCTAssertEqual(handler.handle(.permissions([suggestion]), request: request), .allowed)

        XCTAssertEqual(transport.updatedInputs.count, 2)
        XCTAssertEqual(transport.updatedInputs[0]["command"] as? String, "ls")
        XCTAssertEqual(transport.updatedInputs[0]["answers"] as? [String: String], ["choice": "A"])
        XCTAssertEqual(transport.updatedInputs[1]["command"] as? String, "ls")
        XCTAssertEqual(transport.updatedInputs[1]["userFeedback"] as? String, "Try again")
        XCTAssertEqual(transport.updatedPermissions.first?.first?["type"] as? String, "setMode")
        XCTAssertEqual(transport.updatedPermissions.first?.first?["mode"] as? String, "acceptEdits")
    }

    func testTransportHandlerPreservesDismissAndDuplicateSemantics() {
        let transport = ImmediateResponseTransport(capabilities: [.permissionResponse])
        let handler = TransportInteractionResponseHandler(transport: transport)
        let request = request()

        handler.dismiss(request: request)
        handler.resolveDuplicate(request: request)

        XCTAssertEqual(transport.cancelCount, 1)
        XCTAssertEqual(transport.decisions, [.deny])
    }

    func testNativePromptHandlerAlwaysReleasesToOwningClient() {
        let transport = ImmediateResponseTransport(capabilities: [.openTerminal])
        let handler = NativePromptInteractionResponseHandler(transport: transport)
        let request = request()

        XCTAssertEqual(handler.handle(.decision(.allow, isExpired: false), request: request), .unknown)
        XCTAssertEqual(handler.handle(.decision(.deny, isExpired: true), request: request), .expired)
        XCTAssertEqual(handler.handle(.answers([:]), request: request), .unknown)
        XCTAssertEqual(handler.handle(.feedback("feedback"), request: request), .unknown)
        XCTAssertEqual(handler.handle(.permissions([]), request: request), .unknown)
        handler.dismiss(request: request)
        handler.resolveDuplicate(request: request)

        XCTAssertEqual(transport.releaseCount, 7)
        XCTAssertTrue(transport.decisions.isEmpty)
        XCTAssertEqual(transport.cancelCount, 0)
    }
}

private final class ImmediateResponseTransport: ResponseTransport, NativePromptReleasing {
    let capabilities: Set<ResponseCapability>
    var isAlive = true
    private(set) var decisions: [PermissionDecision] = []
    private(set) var updatedInputs: [[String: Any]] = []
    private(set) var updatedPermissions: [[[String: Any]]] = []
    private(set) var cancelCount = 0
    private(set) var releaseCount = 0

    init(capabilities: Set<ResponseCapability>) {
        self.capabilities = capabilities
    }

    func sendDecision(_ decision: PermissionDecision) {
        decisions.append(decision)
    }

    func sendAllowWithUpdatedInput(_ updatedInput: [String: Any]) {
        updatedInputs.append(updatedInput)
    }

    func sendAllowWithUpdatedPermissions(_ permissions: [[String: Any]]) {
        updatedPermissions.append(permissions)
    }

    func cancel() {
        cancelCount += 1
    }

    func onRemoteClose(_ handler: @escaping () -> Void) {}

    func releaseToNativePrompt() {
        releaseCount += 1
    }
}
