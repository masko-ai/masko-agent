import Foundation
import Testing
@testable import masko

@Suite("Grok Build integration")
struct GrokBuildIntegrationTests {
    @Test("direct ACP question request is normalized")
    func directQuestionRequestIsNormalized() {
        let object: [String: Any] = [
            "jsonrpc": "2.0",
            "id": 41,
            "method": "x.ai/ask_user_question",
            "params": [
                "sessionId": "session-grok",
                "toolCallId": "question-1",
                "questions": [],
            ],
        ]

        let interaction = GrokACPProtocol.interaction(from: object)
        #expect(interaction?.requestID == .integer(41))
        #expect(interaction?.method == "x.ai/ask_user_question")
        #expect(interaction?.params["toolCallId"] as? String == "question-1")
    }

    @Test("session load includes required empty MCP server list")
    func sessionLoadIncludesRequiredMCPServers() {
        let params = GrokACPBridge.loadSessionParams(
            sessionID: "session-grok",
            cwd: "/tmp/project"
        )

        #expect(params["sessionId"] as? String == "session-grok")
        #expect(params["cwd"] as? String == "/tmp/project")
        #expect((params["mcpServers"] as? [Any])?.isEmpty == true)
    }

    @Test("source-less Grok compatibility hooks are recognized as duplicates")
    func sourceLessCompatibilityHooksAreDuplicates() {
        let compatibilityPayload = Data(#"{"hookEventName":"session_start","sessionId":"grok-session"}"#.utf8)
        let dedicatedPayload = Data(#"{"hook_event_name":"SessionStart","session_id":"grok-session","source":"grok-build"}"#.utf8)
        let invalidPayload = Data("not-json".utf8)

        #expect(LocalServer.isDuplicateGrokCompatibilityHook(compatibilityPayload))
        #expect(!LocalServer.isDuplicateGrokCompatibilityHook(dedicatedPayload))
        #expect(!LocalServer.isDuplicateGrokCompatibilityHook(invalidPayload))
    }

    @Test("gateway-wrapped ACP question request is normalized")
    func wrappedQuestionRequestIsNormalized() {
        let object: [String: Any] = [
            "jsonrpc": "2.0",
            "id": "request-9",
            "method": "_x.ai/ask_user_question",
            "params": [
                "method": "x.ai/ask_user_question",
                "params": [
                    "sessionId": "session-grok",
                    "toolCallId": "question-2",
                    "questions": [],
                ],
            ],
        ]

        let interaction = GrokACPProtocol.interaction(from: object)
        #expect(interaction?.requestID == .string("request-9"))
        #expect(interaction?.method == "x.ai/ask_user_question")
        #expect(interaction?.params["toolCallId"] as? String == "question-2")
    }

    @Test("underscore-prefixed ACP question request is normalized")
    func underscorePrefixedQuestionRequestIsNormalized() {
        let object: [String: Any] = [
            "jsonrpc": "2.0",
            "id": 52,
            "method": "_x.ai/ask_user_question",
            "params": [
                "sessionId": "session-grok",
                "toolCallId": "question-live",
                "questions": [],
            ],
        ]

        let interaction = GrokACPProtocol.interaction(from: object)
        #expect(interaction?.method == "x.ai/ask_user_question")
        #expect(interaction?.params["toolCallId"] as? String == "question-live")
    }

    @Test("resolved interaction notification supports the gateway wrapper")
    func wrappedResolutionIsNormalized() {
        let object: [String: Any] = [
            "method": "_x.ai/session_notification",
            "params": [
                "method": "x.ai/session_notification",
                "params": [
                    "sessionId": "session-grok",
                    "update": [
                        "sessionUpdate": "interaction_resolved",
                        "tool_call_id": "question-3",
                    ],
                ],
            ],
        ]

        #expect(GrokACPProtocol.resolvedToolCallID(from: object) == "question-3")
    }

    @Test("overlay answers map to Grok accepted response")
    func overlayAnswersMapToAcceptedResponse() {
        let questions: [[String: Any]] = [
            [
                "question": "Which target?",
                "options": [
                    ["label": "Staging", "description": "Safe first"],
                    ["label": "Production", "description": "Ship now"],
                ],
                "multiSelect": false,
            ],
            [
                "question": "Anything else?",
                "options": [],
                "multiSelect": false,
            ],
        ]
        let result = GrokACPQuestionTransport.acceptedResult(
            questions: questions,
            rawAnswers: [
                "Which target?": "Staging",
                "Anything else?": "Run smoke tests",
            ]
        )

        #expect(result["outcome"] as? String == "accepted")
        let answers = result["answers"] as? [String: [String]]
        #expect(answers?["Which target?"] == ["Staging"])
        #expect(answers?["Anything else?"] == ["Other"])
        let annotations = result["annotations"] as? [String: [String: String]]
        #expect(annotations?["Anything else?"]?["notes"] == "Run smoke tests")
    }

    @Test("multi-select picks with a comma in a label stay whole")
    func multiSelectLabelsWithCommas() {
        let options = ["Yes", "Yes, proceed", "No"]
        #expect(GrokACPQuestionTransport.pickedLabels(in: "Yes, proceed", options: options) == ["Yes, proceed"])
        #expect(GrokACPQuestionTransport.pickedLabels(in: "No, Yes, proceed", options: options) == ["No", "Yes, proceed"])
        #expect(GrokACPQuestionTransport.pickedLabels(in: "No, Yes", options: options) == ["No", "Yes"])
        #expect(GrokACPQuestionTransport.pickedLabels(in: "my own words", options: options) == nil)
    }

    @Test("ACP permission request is normalized")
    func permissionRequestIsNormalized() {
        let object: [String: Any] = [
            "jsonrpc": "2.0",
            "id": 61,
            "method": "session/request_permission",
            "params": [
                "sessionId": "session-grok",
                "toolCall": [
                    "toolCallId": "tool-1",
                    "title": "Run command",
                    "kind": "execute",
                    "rawInput": ["command": "npm test"],
                ],
                "options": [
                    ["optionId": "allow-once", "name": "Allow", "kind": "allow_once"],
                    ["optionId": "reject-once", "name": "Reject", "kind": "reject_once"],
                ],
            ],
        ]

        let interaction = GrokACPProtocol.interaction(from: object)
        #expect(interaction?.requestID == .integer(61))
        #expect(interaction?.method == "session/request_permission")
        let toolCall = interaction?.params["toolCall"] as? [String: Any]
        #expect(toolCall?["toolCallId"] as? String == "tool-1")
    }

    @Test("overlay permission decisions select Grok ACP options")
    func permissionDecisionsSelectOptions() {
        let options: [[String: Any]] = [
            ["optionId": "allow-once", "kind": "allow_once"],
            ["optionId": "allow-command", "kind": "allow_always"],
            ["optionId": "reject-once", "kind": "reject_once"],
        ]

        let allowed = GrokACPPermissionTransport.result(options: options, decision: .allow)
        let allowedOutcome = allowed["outcome"] as? [String: Any]
        #expect(allowedOutcome?["outcome"] as? String == "selected")
        #expect(allowedOutcome?["optionId"] as? String == "allow-once")

        let persistent = GrokACPPermissionTransport.result(
            options: options,
            decision: .allow,
            preferPersistent: true
        )
        let persistentOutcome = persistent["outcome"] as? [String: Any]
        #expect(persistentOutcome?["optionId"] as? String == "allow-command")

        let denied = GrokACPPermissionTransport.result(options: options, decision: .deny)
        let deniedOutcome = denied["outcome"] as? [String: Any]
        #expect(deniedOutcome?["optionId"] as? String == "reject-once")
    }

    @Test("Grok plan responses preserve approval and feedback semantics")
    func planResponsesPreserveSemantics() {
        let approved = GrokACPPlanTransport.result(decision: .allow)
        #expect(approved["outcome"] as? String == "approved")

        let revised = GrokACPPlanTransport.result(
            decision: .deny,
            feedback: "Add a rollback step"
        )
        #expect(revised["outcome"] as? String == "cancelled")
        #expect(revised["feedback"] as? String == "Add a rollback step")
    }

    @Test("Grok plan content is displayed from ACP tool input")
    func planContentComesFromToolInput() {
        let request = InteractionRequest(
            id: UUID(),
            sessionId: "session-grok",
            toolName: "ExitPlanMode",
            toolInput: ["planContent": AnyCodable("1. Inspect\n2. Implement")],
            toolUseId: "plan-1",
            source: "grok-build",
            assistantDisplayName: "Grok Build"
        )

        #expect(request.planFileContent == "1. Inspect\n2. Implement")
    }

    @Test("leader mode is inserted without changing existing TOML")
    func leaderModeInsertionPreservesConfig() throws {
        let original = """
        model = "grok-code-fast-1"

        [cli]
        theme = "dark"

        [mcp.example]
        enabled = true
        """ + "\n"
        let updated = try GrokHookInstaller.enablingLeaderMode(in: original)

        #expect(updated.contains("model = \"grok-code-fast-1\""))
        #expect(updated.contains("[mcp.example]"))
        #expect(GrokHookInstaller.leaderSetting(in: updated) == true)
        #expect(try GrokHookInstaller.enablingLeaderMode(in: updated) == updated)
    }

    @Test("hooks file and command are Masko Agent's own")
    func hooksFileIsDistinctFromMaskoForMac() {
        #expect(GrokHookInstaller.hooksPath.hasSuffix("/hooks/masko-agent.json"))
        #expect(GrokHookInstaller.commandString.contains("/.masko-agent/hooks/hook-sender"))
        #expect(GrokHookInstaller.commandString.hasSuffix("--source grok-build"))
    }

    @Test("leader mode Masko for Mac already turned on is kept as is")
    func leaderModeFromMaskoForMacIsKept() throws {
        let original = "[cli]\n# Masko Desktop enables direct overlay answers.\nuse_leader = true\n"
        #expect(try GrokHookInstaller.enablingLeaderMode(in: original) == original)
    }

    @Test("explicitly disabled leader mode is respected")
    func explicitLeaderDisableIsRespected() {
        let original = "[cli]\nuse_leader = false\n"
        #expect(throws: GrokHookInstaller.InstallError.self) {
            _ = try GrokHookInstaller.enablingLeaderMode(in: original)
        }
    }

    @Test("tested version is tracked")
    func testedVersionIsTracked() {
        #expect(GrokBuildCompatibility.testedVersion == "1.0.4")
        #expect(!GrokBuildCompatibility.requiresReview(installedVersion: "1.0.4"))
        #expect(GrokBuildCompatibility.requiresReview(installedVersion: "1.0.5"))
        #expect(!GrokBuildCompatibility.requiresReview(installedVersion: "not-detected"))
    }

    @Test("source accepts only Grok Build events")
    @MainActor
    func sourceAcceptsOnlyGrokEvents() {
        let source = GrokBuildSource()
        #expect(source.acceptsHook(AgentEvent(
            hookEventName: "SessionStart",
            source: "grok-build"
        )))
        #expect(!source.acceptsHook(AgentEvent(
            hookEventName: "SessionStart",
            source: "kimi-code"
        )))
    }
}
