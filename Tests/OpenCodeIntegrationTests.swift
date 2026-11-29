import Foundation
import Testing
@testable import masko

@Suite("OpenCode integration")
struct OpenCodeIntegrationTests {
    @Test("OpenCode sources are recognized")
    func sourceRecognition() {
        #expect(AgentSource(rawSource: "opencode") == .openCode)
        #expect(AgentSource(rawSource: "open-code") == .openCode)
        #expect(AgentSource.openCode.appId == "opencode")
        #expect(AgentEvent(hookEventName: "SessionStart", source: "opencode").assistantClientKind == .openCode)
    }

    @Test("busy, retry, and idle session status map to lifecycle events")
    func sessionStatusMapping() throws {
        let busy = try decodeEvent(#"{"event":"session.status","session_id":"session-1","status":"busy","cwd":"/tmp/project"}"#)
        let retry = try decodeEvent(#"{"event":"session.status","session_id":"session-1","status":"retry","cwd":"/tmp/project"}"#)
        let idle = try decodeEvent(#"{"event":"session.status","session_id":"session-1","status":"idle","cwd":"/tmp/project"}"#)

        let busyEvent = try #require(OpenCodeEventMapper.agentEvent(from: busy))
        let retryEvent = try #require(OpenCodeEventMapper.agentEvent(from: retry))
        let idleEvent = try #require(OpenCodeEventMapper.agentEvent(from: idle))
        #expect(busyEvent.eventType == .turnStarted)
        #expect(retryEvent.eventType == .turnStarted)
        #expect(idleEvent.eventType == .stop)
        #expect(AgentEventLifecycleMapper.sessionEvent(from: busyEvent, policy: .openCode)?.kind == .running)
        #expect(AgentEventLifecycleMapper.sessionEvent(from: retryEvent, policy: .openCode)?.kind == .running)
        #expect(AgentEventLifecycleMapper.sessionEvent(from: idleEvent, policy: .openCode)?.kind == .idle)
    }

    @Test("question rejection fixes OpenCode stuck busy state")
    func questionRejectionMapsToIdle() throws {
        let request = try decodeEvent(#"{"event":"question.rejected","session_id":"session-escape","tool_use_id":"question-1"}"#)
        let event = try #require(OpenCodeEventMapper.agentEvent(from: request))
        #expect(event.eventType == .interrupt)
        #expect(AgentEventLifecycleMapper.sessionEvent(from: event, policy: .openCode)?.kind == .idle)
        #expect(OpenCodeEventMapper.resolvesInteraction(request))
    }

    @Test("question payload decodes optional custom mode")
    func questionPayloadDecodes() throws {
        let data = Data(#"{"kind":"question","request_id":"question-1","session_id":"session-1","cwd":"/tmp/project","version":"1.18.18","questions":[{"question":"Which target?","header":"Deploy","options":[{"label":"Staging","description":"Safe"}],"multiple":false}],"shell_pid":42}"#.utf8)
        let request = try JSONDecoder().decode(OpenCodeInteractionRequest.self, from: data)

        #expect(request.kind == .question)
        #expect(request.requestId == "question-1")
        #expect(request.questions?.first?.custom == nil)
        #expect(request.questions?.first?.options.first?.label == "Staging")
        #expect(request.shellPid == 42)
    }

    @Test("overlay answers preserve OpenCode question order and multiple selections")
    func questionAnswers() {
        let questions = [
            OpenCodeQuestion(
                question: "Which target?",
                header: "Deploy",
                options: [OpenCodeQuestionOption(label: "Staging", description: nil)],
                multiple: false,
                custom: true
            ),
            OpenCodeQuestion(
                question: "Which checks?",
                header: "Tests",
                options: [],
                multiple: true,
                custom: true
            ),
        ]
        let answers = OpenCodeQuestionTransport.answers(
            questions: questions,
            rawAnswers: [
                "Which target?": "Staging",
                "Which checks?": "Unit, Smoke",
            ]
        )

        #expect(answers == [["Staging"], ["Unit", "Smoke"]])
    }

    @Test("direct responses are guarded by the tested OpenCode version")
    func compatibilityBoundary() {
        #expect(OpenCodeCompatibility.testedVersion == "1.18.18")
        #expect(!OpenCodeCompatibility.requiresReview(installedVersion: "1.18.18"))
        #expect(!OpenCodeCompatibility.requiresReview(installedVersion: "opencode 1.18.18"))
        #expect(OpenCodeCompatibility.requiresReview(installedVersion: "1.19.0"))
        #expect(!OpenCodeCompatibility.requiresReview(installedVersion: "not-detected"))
    }

    @Test("managed plugin metadata is explicit")
    func pluginMetadata() throws {
        let url = try #require(Bundle.module.url(
            forResource: "masko-agent",
            withExtension: "js",
            subdirectory: "OpenCodePlugin"
        ))
        let plugin = try String(contentsOf: url, encoding: .utf8)

        #expect(OpenCodePluginInstaller.isOwnedPlugin(plugin))
        #expect(OpenCodePluginInstaller.pluginVersion(in: plugin) == "1.0.0")
        #expect(plugin.contains("Tested with OpenCode: 1.18.18"))
        #expect(plugin.contains("/v1/opencode/events"))
        #expect(plugin.contains("/v1/opencode/interactions"))
        #expect(plugin.contains("client?._client"))
        #expect(plugin.contains("client.session.get"))
        #expect(plugin.contains("/${kind}/{requestID}/reply"))
        #expect(plugin.contains("resolvedVersion !== TESTED_OPENCODE_VERSION"))
        // Reads Masko Agent's own token, port and variables, never Masko for Mac's.
        #expect(plugin.contains("MASKO_AGENT_API_TOKEN"))
        #expect(plugin.contains("\".masko-agent\""))
        #expect(!plugin.contains("MASKO_DESKTOP_"))
        #expect(!plugin.contains(".masko-desktop"))
    }

    @Test("plugin sits beside Masko for Mac's and never claims it")
    func separateFromMaskoForMac() {
        #expect(OpenCodePluginInstaller.pluginFileName == "masko-agent.js")
        let maskoForMacPlugin = "// Masko Desktop managed OpenCode plugin.\n// Plugin version: 1.0.0\n"
        #expect(!OpenCodePluginInstaller.isOwnedPlugin(maskoForMacPlugin))
        #expect(!OpenCodePluginInstaller.managedMarker.contains("Masko Desktop"))
    }

    @Test("system app declares the plugin and direct interactions")
    @MainActor
    func subscriptions() {
        let app = AgentSystemApp(spec: .openCode)
        #expect(app.id == "opencode")
        #expect(app.subscriptions.contains(.connector("opencode-plugin")))
        #expect(app.subscriptions.contains(.interaction("opencode-plugin")))
    }

    private func decodeEvent(_ json: String) throws -> OpenCodeEventRequest {
        try JSONDecoder().decode(OpenCodeEventRequest.self, from: Data(json.utf8))
    }
}
