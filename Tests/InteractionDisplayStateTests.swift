import XCTest
@testable import masko

@MainActor
final class InteractionDisplayStateTests: XCTestCase {
    func testOverlayCapabilitiesDisplayFromTransport() {
        let transport = MockResponseTransport()
        transport.capabilities = [.permissionResponse, .updatedInput, .updatedPermissions]
        let entry = makeEntry(transport: transport)

        let state = entry.displayState

        XCTAssertEqual(state.id, entry.id)
        XCTAssertEqual(state.requestStyle, .toolApproval)
        XCTAssertEqual(state.toolName, "Bash")
        XCTAssertFalse(state.toolInputPreview.isEmpty)
        XCTAssertFalse(state.hasTerminalFocusTarget)
        XCTAssertTrue(state.supportsPermissionResponse)
        XCTAssertTrue(state.supportsUpdatedInput)
        XCTAssertTrue(state.supportsUpdatedPermissions)
        XCTAssertTrue(state.supportsOverlayResponses)
        XCTAssertFalse(state.isOpenTerminalFallback)
    }

    func testOpenTerminalOnlyTransportDisplaysFallback() {
        let transport = MockResponseTransport()
        transport.capabilities = [.openTerminal]
        let entry = makeEntry(transport: transport)

        let state = entry.displayState

        XCTAssertFalse(state.supportsOverlayResponses)
        XCTAssertTrue(state.supportsOpenTerminal)
        XCTAssertTrue(state.isOpenTerminalFallback)
    }

    func testDisplaysTerminalFocusTarget() {
        let transport = MockResponseTransport()
        let id = UUID()
        let entry = ActiveInteraction(
            id: id,
            request: InteractionRequest(
                id: id,
                sessionId: "session-1",
                toolName: "Bash",
                assistantDisplayName: "Test"
            ),
            transport: transport,
            resolvedToolUseId: nil,
            responseHandler: TestInteractionResponseHandler(transport: transport)
        )

        XCTAssertTrue(entry.displayState.hasTerminalFocusTarget)
    }

    func testDisplaysQuestionContentForRendering() {
        let id = UUID()
        let transport = MockResponseTransport()
        let entry = ActiveInteraction(
            id: id,
            request: InteractionRequest(
                id: id,
                toolName: "AskUserQuestion",
                toolInput: [
                    "questions": AnyCodable([
                        [
                            "header": "Deploy",
                            "question": "Which target?",
                            "options": [
                                ["label": "staging", "description": "Safe preview"],
                                ["label": "prod", "description": "Live"],
                            ],
                            "multiSelect": false,
                        ],
                    ]),
                ],
                assistantDisplayName: "Test"
            ),
            transport: transport,
            resolvedToolUseId: nil,
            responseHandler: TestInteractionResponseHandler(transport: transport)
        )

        let content = entry.displayContent

        XCTAssertEqual(content.id, id)
        XCTAssertEqual(content.questions.count, 1)
        XCTAssertEqual(content.questions.first?.header, "Deploy")
        XCTAssertEqual(content.questions.first?.question, "Which target?")
        XCTAssertEqual(content.questions.first?.options.first?.label, "staging")
        XCTAssertEqual(content.fullToolInputText, "Which target?")
    }

    private func makeEntry(transport: ResponseTransport) -> ActiveInteraction {
        let id = UUID()
        return ActiveInteraction(
            id: id,
            request: InteractionRequest(
                id: id,
                toolName: "Bash",
                toolInput: ["command": AnyCodable("echo hello")],
                assistantDisplayName: "Test"
            ),
            transport: transport,
            resolvedToolUseId: nil,
            responseHandler: TestInteractionResponseHandler(transport: transport)
        )
    }
}
