import Foundation
import XCTest
@testable import masko

@MainActor
final class NotificationStoreTests: XCTestCase {
    func testResolveAllowSendsDecision() throws {
        let sandbox = TestSandbox()
        let store = NotificationStore(storageDirectory: sandbox.directory)
        defer { store.stopTimers(); sandbox.cleanup() }

        let transport = MockTransport()
        let event = makeCodexPermissionEvent(toolUseId: "call_1", cmd: "git push")
        store.controlInteractionChannel.add(event: event, transport: transport)

        let id = try XCTUnwrap(store.pending.first?.id)
        store.controlResponseResolver.resolve(id: id, kind: .decision(.allow, isExpired: false))

        XCTAssertEqual(transport.decisions, [.allow])
        XCTAssertEqual(store.pending.count, 0)
    }

    func testRemoteCloseMarksPermissionExpired() async throws {
        let sandbox = TestSandbox()
        let store = NotificationStore(storageDirectory: sandbox.directory)
        defer { store.stopTimers(); sandbox.cleanup() }

        let transport = MockResponseTransport()
        let event = makeCodexPermissionEvent(toolUseId: "call_timeout", cmd: "git push")
        store.controlInteractionChannel.add(event: event, transport: transport)
        let id = try XCTUnwrap(store.pending.first?.id)

        var resolvedOutcome: ResolutionOutcome?
        _ = store.controlInteractionLifecycleEvents.onResolved { _, outcome in
            resolvedOutcome = outcome
        }

        await Task.yield()
        await Task.yield()
        transport.simulateRemoteClose()

        for _ in 0..<150 {
            if store.pending.isEmpty { break }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }

        XCTAssertEqual(resolvedOutcome, .expired)
        XCTAssertEqual(store.history.first(where: { $0.id == id })?.resolution, .expired)
    }

    func testAddSkipsDuplicateToolUseId() throws {
        let sandbox = TestSandbox()
        let store = NotificationStore(storageDirectory: sandbox.directory)
        defer { store.stopTimers(); sandbox.cleanup() }

        let first = makeCodexPermissionEvent(toolUseId: "call_dup", cmd: "git push")
        let second = makeCodexPermissionEvent(toolUseId: "call_dup", cmd: "git pull")

        store.controlInteractionChannel.add(event: first, transport: MockTransport())
        store.controlInteractionChannel.add(event: second, transport: MockTransport())

        XCTAssertEqual(store.pending.count, 1)
        let id = try XCTUnwrap(store.pending.first?.id)
        let details = try XCTUnwrap(store.activeInteractionExecution(for: id))
        XCTAssertEqual(details.request.toolInputValues["cmd"] as? String, "git push")
    }

    func testResolveWithAnswersSendsUpdatedInput() throws {
        let sandbox = TestSandbox()
        let store = NotificationStore(storageDirectory: sandbox.directory)
        defer { store.stopTimers(); sandbox.cleanup() }

        let transport = MockTransport()
        let event = makeCodexPermissionEvent(toolUseId: "call_3", cmd: "scripts/codex-mascot-smoke.sh")
        store.controlInteractionChannel.add(event: event, transport: transport)
        let id = try XCTUnwrap(store.pending.first?.id)

        store.controlResponseResolver.resolve(id: id, kind: .answers(["q1": "yes"]))

        let sent = try XCTUnwrap(transport.updatedInputs.first)
        let answers = sent["answers"] as? [String: String]
        XCTAssertEqual(answers?["q1"], "yes")
        XCTAssertEqual(store.pending.count, 0)
    }

    func testResolveWithFeedbackSendsUpdatedInput() throws {
        let sandbox = TestSandbox()
        let store = NotificationStore(storageDirectory: sandbox.directory)
        defer { store.stopTimers(); sandbox.cleanup() }

        let transport = MockTransport()
        let event = makeCodexPermissionEvent(toolUseId: "call_4", cmd: "update plan")
        store.controlInteractionChannel.add(event: event, transport: transport)
        let id = try XCTUnwrap(store.pending.first?.id)

        store.controlResponseResolver.resolve(id: id, kind: .feedback("Please trim this down."))

        let sent = try XCTUnwrap(transport.updatedInputs.first)
        XCTAssertEqual(sent["userFeedback"] as? String, "Please trim this down.")
        XCTAssertEqual(store.pending.count, 0)
    }

    func testResolveWithPermissionsSendsUpdatedPermissions() throws {
        let sandbox = TestSandbox()
        let store = NotificationStore(storageDirectory: sandbox.directory)
        defer { store.stopTimers(); sandbox.cleanup() }

        let transport = MockTransport()
        let event = makeCodexPermissionEvent(toolUseId: "call_5", cmd: "git push")
        store.controlInteractionChannel.add(event: event, transport: transport)
        let id = try XCTUnwrap(store.pending.first?.id)

        let suggestions = [
            PermissionSuggestion(type: "setMode", destination: "session", behavior: nil, rules: nil, mode: "acceptEdits"),
        ]
        store.controlResponseResolver.resolve(id: id, kind: .permissions(suggestions))

        let sent = try XCTUnwrap(transport.updatedPermissions.first)
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(sent.first?["type"] as? String, "setMode")
        XCTAssertEqual(store.pending.count, 0)
    }

    func testToolInputPreviewPrefersCodexCmdField() {
        let permission = InteractionRequest(
            agentEvent: makeCodexPermissionEvent(toolUseId: "call_preview", cmd: "git push origin feat/codex-support")
        )

        XCTAssertEqual(permission.toolInputPreview, "git push origin feat/codex-support")
    }

    func testFullToolInputTextPrefersCodexCmdField() {
        let permission = InteractionRequest(
            agentEvent: makeCodexPermissionEvent(toolUseId: "call_full", cmd: "scripts/codex-mascot-smoke.sh")
        )

        XCTAssertEqual(permission.fullToolInputText, "scripts/codex-mascot-smoke.sh")
    }

    func testAskUserQuestionPreviewSupportsGenericQuestionArrayPayload() {
        let permission = InteractionRequest(
            agentEvent: AgentEvent(
                hookEventName: HookEventType.permissionRequest.rawValue,
                sessionId: "session-question-preview",
                cwd: "/tmp/project",
                toolName: "AskUserQuestion",
                toolInput: [
                    "questions": AnyCodable([
                        [
                            "id": "remote",
                            "question": "Which remote should we use?",
                        ],
                    ]),
                ],
                toolUseId: "call_question_preview",
                source: "codex-cli"
            )
        )

        XCTAssertEqual(permission.toolInputPreview, "Which remote should we use?")
    }

    func testAskUserQuestionFullTextSupportsGenericQuestionArrayPayload() {
        let permission = InteractionRequest(
            agentEvent: AgentEvent(
                hookEventName: HookEventType.permissionRequest.rawValue,
                sessionId: "session-question-full",
                cwd: "/tmp/project",
                toolName: "AskUserQuestion",
                toolInput: [
                    "questions": AnyCodable([
                        [
                            "id": "remote",
                            "question": "Which remote should we use?",
                        ],
                        [
                            "id": "approval",
                            "question": "Should this be always allowed?",
                        ],
                    ]),
                ],
                toolUseId: "call_question_full",
                source: "codex-cli"
            )
        )

        XCTAssertEqual(
            permission.fullToolInputText,
            "Which remote should we use?\n\nShould this be always allowed?"
        )
    }

    private func makeCodexPermissionEvent(toolUseId: String, cmd: String) -> AgentEvent {
        AgentEvent(
            hookEventName: HookEventType.permissionRequest.rawValue,
            sessionId: "session-test",
            cwd: "/tmp/project",
            toolName: "exec_command",
            toolInput: [
                "cmd": AnyCodable(cmd),
                "sandbox_permissions": AnyCodable("require_escalated"),
            ],
            toolUseId: toolUseId,
            source: "codex-cli"
        )
    }
}

private final class MockTransport: ResponseTransport {
    var capabilities: Set<ResponseCapability> = [.permissionResponse, .updatedInput, .updatedPermissions]
    var isAlive: Bool = true

    var decisions: [PermissionDecision] = []
    var updatedInputs: [[String: Any]] = []
    var updatedPermissions: [[[String: Any]]] = []
    private var remoteCloseHandler: (() -> Void)?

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
        isAlive = false
        remoteCloseHandler?()
    }

    func onRemoteClose(_ handler: @escaping () -> Void) {
        remoteCloseHandler = handler
    }
}
