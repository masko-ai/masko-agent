import Foundation
import Network
import Testing
@testable import masko

@Suite("Hermes integration")
@MainActor
struct HermesIntegrationTests {
    @Test func preToolCallMapsToPreToolUse() throws {
        let request = HermesEventRequest(
            event: "pre_tool_call",
            sessionId: "hermes-session",
            cwd: "/tmp/hermes-project",
            toolName: "shell",
            toolInput: ["command": AnyCodable("ls")]
        )

        let event = try #require(HermesEventMapper.agentEvent(from: request))
        #expect(event.hookEventName == HookEventType.preToolUse.rawValue)
        #expect(event.sessionId == "hermes-session")
        #expect(event.source == "hermes")
        #expect(event.assistantClientKind == .hermes)
        #expect(event.assistantDisplayName == "Hermes")
        #expect(event.toolName == "shell")
        #expect(event.toolInput?["command"]?.stringValue == "ls")
    }

    @Test func approvalRequestMapsToPermissionRequest() throws {
        let request = HermesEventRequest(
            event: "pre_approval_request",
            sessionId: "hermes-session",
            message: "Allow Hermes to run this command?",
            payload: [
                "command": AnyCodable("npm test"),
                "description": AnyCodable("Run tests")
            ]
        )

        let event = try #require(HermesEventMapper.agentEvent(from: request))
        #expect(event.hookEventName == HookEventType.permissionRequest.rawValue)
        #expect(event.title == "Hermes approval")
        #expect(event.toolName == "HermesApproval")
        #expect(event.toolInput?["command"]?.stringValue == "npm test")
    }

    @Test func mapperDoesNotInventSessionWhenHermesOmittedIt() throws {
        let request = HermesEventRequest(
            event: "pre_llm_call",
            cwd: "/tmp/hermes-project"
        )

        let event = try #require(HermesEventMapper.agentEvent(from: request))
        #expect(event.sessionId == nil)
    }

    @Test func decoderAcceptsStringToolResultsFromHermesObserverHooks() throws {
        let data = Data(#"""
        {
          "event":"post_tool_call",
          "session_id":"hermes-session",
          "tool_name":"terminal",
          "tool_response":"command output"
        }
        """#.utf8)

        let request = try JSONDecoder().decode(HermesEventRequest.self, from: data)
        #expect(request.toolResponse?["output"]?.stringValue == "command output")
    }

    @Test func clarifyInteractionPayloadDecodes() throws {
        let data = Data(#"""
        {
          "kind":"clarify",
          "request_id":"call-42",
          "session_id":"hermes-session",
          "cwd":"/tmp/hermes-project",
          "question":"Which target?",
          "choices":["Staging","Production"]
        }
        """#.utf8)

        let request = try JSONDecoder().decode(HermesInteractionRequest.self, from: data)
        #expect(request.kind == .clarify)
        #expect(request.requestId == "call-42")
        #expect(request.sessionId == "hermes-session")
        #expect(request.question == "Which target?")
        #expect(request.choices == ["Staging", "Production"])
    }

    @Test func questionTransportExtractsOverlayAnswer() {
        let answer = HermesQuestionTransport.answer(
            from: ["answers": ["Which target?": "Staging"]],
            question: "Which target?"
        )

        #expect(answer == "Staging")
        #expect(HermesQuestionTransport.answer(
            from: ["answers": ["Which target?": "  "]],
            question: "Which target?"
        ) == nil)
    }

    @Test func hermesManifestDeclaresInteractiveQuestionSupport() {
        let app = AgentSystemApp(spec: .hermes)

        #expect(app.subscriptions.contains(.interaction("hermes")))
    }

    @Test func mapperHandlesHermesFinalizeResetAndAPIHooks() throws {
        let cases: [(String, HookEventType)] = [
            ("on_session_finalize", .sessionEnd),
            ("on_session_reset", .sessionEnd),
            ("pre_api_request", .notification),
            ("post_api_request", .notification),
            ("api_request_error", .stopFailure),
        ]

        for (rawEvent, expected) in cases {
            let event = try #require(HermesEventMapper.agentEvent(from: HermesEventRequest(
                event: rawEvent,
                sessionId: "hermes-session"
            )))
            #expect(event.hookEventName == expected.rawValue)
        }
    }

    @Test func sourceObservesApprovalAsEventOnly() async throws {
        let source = HermesSource()
        var events: [AgentEvent] = []
        source.onEvent = { events.append($0) }

        source.handle(HermesEventRequest(
            event: "pre_approval_request",
            sessionId: "hermes-session",
            payload: ["command": AnyCodable("git status")]
        ))

        try await Task.sleep(nanoseconds: 20_000_000)
        #expect(events.count == 1)
    }

    @Test func nativeClarifyQuestionOpensAnswerInHermesCardUntilResolved() async throws {
        let source = HermesSource()
        var events: [AgentEvent] = []
        var interactions: [ConnectorInteraction] = []
        source.onEvent = { events.append($0) }
        source.onInteraction = { interactions.append($0) }
        let payload: [String: AnyCodable] = [
            "kind": AnyCodable("clarify"),
            "request_id": AnyCodable("req-1"),
            "prompt": AnyCodable("Which database?\nShip today?"),
        ]

        source.handle(HermesEventRequest(event: "on_human_input_request", sessionId: "s", payload: payload))
        source.handle(HermesEventRequest(event: "on_human_input_request", sessionId: "s", payload: payload))
        try await Task.sleep(nanoseconds: 20_000_000)

        #expect(events.isEmpty)
        let interaction = try #require(interactions.first)
        #expect(interactions.count == 1)
        #expect(interaction.request.parsedQuestions?.map(\.question) == ["Which database?", "Ship today?"])
        #expect(interaction.transport.isAlive)
        // Answer-elsewhere card: no reply from the card, labelled for Hermes.
        #expect(interaction.transport.capabilities == [.openTerminal])
        #expect(interaction.request.source == "hermes")

        source.handle(HermesEventRequest(
            event: "on_human_input_resolved",
            sessionId: "s",
            payload: payload.merging(["outcome": AnyCodable("answered")]) { $1 }
        ))
        #expect(!interaction.transport.isAlive)
    }

    @Test func sessionTitleFromThePluginReachesTheEvent() throws {
        let data = Data(#"{"event":"post_llm_call","session_id":"s","session_title":"Button colour choice question"}"#.utf8)
        let request = try JSONDecoder().decode(HermesEventRequest.self, from: data)
        let event = try #require(HermesEventMapper.agentEvent(from: request))
        #expect(event.sessionTitle == "Button colour choice question")
    }

    @Test func cancelledRelayQuestionReleasesItsCard() async throws {
        let source = HermesSource()
        var interactions: [ConnectorInteraction] = []
        source.onInteraction = { interactions.append($0) }

        source.handleInteraction(
            HermesInteractionRequest(kind: .clarify, requestId: "q-1", sessionId: "s", cwd: nil,
                                     question: "Ship today?", choices: ["Yes", "No"]),
            connection: NWConnection(host: "127.0.0.1", port: 9, using: .tcp)
        )
        try await Task.sleep(nanoseconds: 20_000_000)
        let transport = try #require(interactions.first?.transport)
        #expect(transport.isAlive)

        let cancel = HermesEventRequest(event: "masko_interaction_cancelled",
                                        payload: ["request_id": AnyCodable("q-1")])
        source.handle(cancel)
        source.handle(cancel) // a second cancel for the same id is a no-op
        try await Task.sleep(nanoseconds: 20_000_000)
        #expect(!transport.isAlive)
    }

    @Test func nativeSudoPromptIsNotShownOnTheMascot() async throws {
        let source = HermesSource()
        var interactions: [ConnectorInteraction] = []
        source.onInteraction = { interactions.append($0) }

        source.handle(HermesEventRequest(event: "on_human_input_request", payload: [
            "kind": AnyCodable("sudo"), "request_id": AnyCodable("r"), "prompt": AnyCodable("sudo ls"),
        ]))
        try await Task.sleep(nanoseconds: 20_000_000)
        #expect(interactions.isEmpty)
    }

    @Test func sourceDoesNotDeduplicateRapidLifecycleStops() {
        let source = HermesSource()
        var events: [AgentEvent] = []
        source.onEvent = { events.append($0) }

        let stop = HermesEventRequest(
            event: "post_llm_call",
            sessionId: "hermes-session",
            cwd: "/tmp/hermes-project"
        )

        source.handle(stop)
        source.handle(stop)

        #expect(events.count == 2)
    }

    @Test func tokenOnlyFootprintDoesNotAutoRepairHermesInstall() {
        let status = HermesPluginInstaller.Status(
            hermesAvailable: true,
            pluginFilesInstalled: false,
            pluginCurrent: false,
            pluginEnabled: false,
            tokenCurrent: true
        )

        #expect(status.hasLocalFootprint)
        #expect(!status.hasPluginFootprint)
        #expect(!status.canRepairExistingInstall)
    }

    @Test func outdatedPluginRequiresRepairBeforeRegistration() {
        let status = HermesPluginInstaller.Status(
            hermesAvailable: true,
            pluginFilesInstalled: true,
            pluginCurrent: false,
            pluginEnabled: true,
            tokenCurrent: true
        )

        #expect(!status.registered)
        #expect(status.canRepairExistingInstall)
    }

    @Test func pluginVersionParsesQuotedAndPlainYAMLValues() {
        #expect(HermesPluginInstaller.pluginVersion(in: "version: 1.1.0\n") == "1.1.0")
        #expect(HermesPluginInstaller.pluginVersion(in: "version: '1.2.0'\n") == "1.2.0")
        #expect(HermesPluginInstaller.pluginVersion(in: "name: masko\n") == nil)
    }

    @Test func lifecyclePolicyRecordsHermesAsRunningAndIdle() {
        let prompt = AgentEvent(
            hookEventName: HookEventType.userPromptSubmit.rawValue,
            sessionId: "hermes-session",
            source: "hermes"
        )
        let stop = AgentEvent(
            hookEventName: HookEventType.stop.rawValue,
            sessionId: "hermes-session",
            source: "hermes",
            status: "completed"
        )

        let promptSession = AgentEventLifecycleMapper.sessionEvent(from: prompt, policy: .hermes)
        let stopSession = AgentEventLifecycleMapper.sessionEvent(from: stop, policy: .hermes)

        #expect(promptSession?.kind == .running)
        #expect(promptSession?.source == .hermes)
        #expect(stopSession?.kind == .idle)
        #expect(stopSession?.source == .hermes)
    }

    @Test func pluginConfigParsesOnlyDirectPluginsEnabledList() {
        let config = """
        agent:
          enabled: [masko]
        plugins:
          nested:
            enabled:
              - not-masko
          enabled:
            - masko
            - observability/langfuse
        """

        let pluginConfig = HermesPluginInstaller.pluginConfig(in: config)

        #expect(pluginConfig.enabled == Set(["masko", "observability/langfuse"]))
    }

    @Test func pluginConfigReadsDisabledDenyList() {
        let config = """
        plugins:
          enabled: [masko, other]
          disabled:
            - masko
        """

        let pluginConfig = HermesPluginInstaller.pluginConfig(in: config)

        #expect(pluginConfig.enabled == Set(["masko", "other"]))
        #expect(pluginConfig.disabled == Set(["masko"]))
    }

    @Test func configRemovingPluginRemovesMaskoAgentFromBlockListsOnly() {
        let config = """
        agent:
          enabled: [masko-agent]
        plugins:
          enabled:
            - masko-agent
            - masko
            - observability/langfuse
          disabled:
            - masko-agent
            - old-plugin
        """

        let updated = HermesPluginInstaller.configRemovingPlugin(config)
        let pluginConfig = HermesPluginInstaller.pluginConfig(in: updated)

        #expect(updated.contains("agent:\n  enabled: [masko-agent]"))
        // `masko` is Masko for Mac's plugin and stays enabled.
        #expect(pluginConfig.enabled == Set(["masko", "observability/langfuse"]))
        #expect(pluginConfig.disabled == Set(["old-plugin"]))
    }

    @Test func configRemovingPluginHandlesInlineLists() {
        let config = """
        plugins:
          enabled: [masko-agent, masko, other]
          disabled: [masko-agent]
        """

        let updated = HermesPluginInstaller.configRemovingPlugin(config)
        let pluginConfig = HermesPluginInstaller.pluginConfig(in: updated)

        #expect(pluginConfig.enabled == Set(["masko", "other"]))
        #expect(pluginConfig.disabled == Set<String>())
    }

    @Test func readerAndRemoverAgreeAcrossBlankLinesInAList() {
        let config = """
        plugins:
          enabled:
            - other

            - masko-agent
        """

        #expect(HermesPluginInstaller.pluginConfig(in: config).enabled == Set(["other", "masko-agent"]))
        let updated = HermesPluginInstaller.configRemovingPlugin(config)
        #expect(HermesPluginInstaller.pluginConfig(in: updated).enabled == Set(["other"]))
    }

    @Test func pluginNameIsDistinctFromMaskoForMac() {
        #expect(HermesPluginInstaller.pluginName == "masko-agent")
        #expect(HermesPluginInstaller.installedPluginDir.hasSuffix("/.hermes/plugins/masko-agent"))
    }
}
