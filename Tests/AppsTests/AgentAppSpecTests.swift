import Foundation
import Testing
@testable import masko

/// Pins each agent's spec to the behavior its own app class had before the
/// seven classes became one ``AgentSystemApp``.
@Suite("AgentAppSpec")
@MainActor
struct AgentAppSpecTests {
    private struct Expected {
        let spec: AgentAppSpec
        let id: String
        let connectorId: String
        let attentionPriority: Double
        let reportsActivityDetail: Bool
        let cacheOn: HookEventType?
        let dismissOnCacheWhileActive: Bool
        let dismissAllOn: Set<HookEventType>
        let dismissByToolUseOn: Set<HookEventType>
    }

    private static let fullStops: Set<HookEventType> = [
        .stop, .stopFailure, .stopCancelled, .interrupt, .sessionEnd, .userPromptSubmit
    ]
    private static let fullResults: Set<HookEventType> = [
        .permissionResult, .permissionDenied, .postToolUse, .postToolUseFailure
    ]

    private let table: [Expected] = [
        Expected(spec: .claudeCode, id: "claude-code", connectorId: "claude-code-hooks",
                 attentionPriority: 95, reportsActivityDetail: true, cacheOn: .preToolUse,
                 dismissOnCacheWhileActive: false,
                 dismissAllOn: [.stop, .userPromptSubmit, .sessionEnd],
                 dismissByToolUseOn: [.postToolUse, .postToolUseFailure]),
        Expected(spec: .codex, id: "codex", connectorId: "codex-hooks",
                 attentionPriority: 95, reportsActivityDetail: true, cacheOn: .preToolUse,
                 dismissOnCacheWhileActive: true,
                 dismissAllOn: [.stop, .userPromptSubmit],
                 dismissByToolUseOn: [.postToolUse, .postToolUseFailure]),
        Expected(spec: .cursor, id: "cursor", connectorId: "cursor-hooks",
                 attentionPriority: 90, reportsActivityDetail: true, cacheOn: nil,
                 dismissOnCacheWhileActive: false, dismissAllOn: [], dismissByToolUseOn: []),
        Expected(spec: .hermes, id: "hermes", connectorId: "hermes",
                 attentionPriority: 95, reportsActivityDetail: true, cacheOn: .preToolUse,
                 dismissOnCacheWhileActive: true,
                 dismissAllOn: [.stop, .stopFailure, .userPromptSubmit],
                 dismissByToolUseOn: [.postToolUse, .postToolUseFailure]),
        Expected(spec: .kimiCode, id: "kimi-code", connectorId: "kimi-code-hooks",
                 attentionPriority: 95, reportsActivityDetail: true, cacheOn: .preToolUse,
                 dismissOnCacheWhileActive: false,
                 dismissAllOn: [.stop, .stopFailure, .interrupt, .sessionEnd, .userPromptSubmit],
                 dismissByToolUseOn: [.permissionResult, .postToolUse, .postToolUseFailure]),
        Expected(spec: .openCode, id: "opencode", connectorId: "opencode-plugin",
                 attentionPriority: 95, reportsActivityDetail: true, cacheOn: .permissionRequest,
                 dismissOnCacheWhileActive: false,
                 dismissAllOn: fullStops, dismissByToolUseOn: fullResults),
        Expected(spec: .grokBuild, id: "grok-build", connectorId: "grok-build-hooks",
                 attentionPriority: 95, reportsActivityDetail: true, cacheOn: .preToolUse,
                 dismissOnCacheWhileActive: false,
                 dismissAllOn: fullStops, dismissByToolUseOn: fullResults),
    ]

    @Test("every spec keeps its agent's id, connector, priority and card rules")
    func specsMatchTheirAgents() {
        #expect(Set(AgentAppSpec.all.map(\.id)) == Set(table.map(\.id)))
        for row in table {
            let app = AgentSystemApp(spec: row.spec)
            #expect(app.id == row.id)
            #expect(AgentSource(appId: row.id) != nil, "\(row.id)")
            #expect(app.subscriptions == [.connector(row.connectorId), .interaction(row.connectorId)])
            #expect(row.spec.attentionPriority == row.attentionPriority, "\(row.id)")
            #expect(row.spec.reportsActivityDetail == row.reportsActivityDetail, "\(row.id)")
            #expect(row.spec.permissions?.cacheOn == row.cacheOn, "\(row.id)")
            #expect((row.spec.permissions?.dismissOnCacheWhileActive ?? false) == row.dismissOnCacheWhileActive, "\(row.id)")
            #expect((row.spec.permissions?.dismissAllOn ?? []) == row.dismissAllOn, "\(row.id)")
            #expect((row.spec.permissions?.dismissByToolUseOn ?? []) == row.dismissByToolUseOn, "\(row.id)")
            #expect(row.spec.trimsSessionId == (row.id == "hermes"), "\(row.id)")
        }
    }

    @Test("token recording follows each agent's rule")
    func tokenRules() {
        let stop = AgentEvent(hookEventName: HookEventType.stop.rawValue)
        let stopFailure = AgentEvent(hookEventName: HookEventType.stopFailure.rawValue)

        #expect(AgentAppSpec.claudeCode.recordsTokens(stop))
        #expect(AgentAppSpec.claudeCode.recordsTokens(stopFailure))
        #expect(AgentAppSpec.codex.recordsTokens(stop))
        #expect(!AgentAppSpec.codex.recordsTokens(stopFailure))
        #expect(AgentAppSpec.hermes.recordsTokens(stop))
        for spec in [AgentAppSpec.cursor, .kimiCode, .openCode, .grokBuild] {
            #expect(!spec.recordsTokens(stop), "\(spec.id)")
        }
    }

    @Test("Cursor records sessions but never touches permission cards")
    func cursorSkipsPermissionWork() {
        var cleanups = 0
        var dismissals = 0
        let context = AppRuntimeContext(
            mascot: MascotContext(),
            interactions: .noop,
            haptics: .noop,
            agent: AgentContext(
                sessions: .noop,
                tokens: .noop,
                permissions: AgentPermissionsContext(
                    cache: { _, _, _, _, _ in },
                    dismissByToolUseId: { _, _ in dismissals += 1 },
                    dismissForAgent: { _, _ in dismissals += 1 },
                    hasActivePermissionRequest: { _ in true },
                    dismissToastsForSession: { _ in dismissals += 1 },
                    cleanupStale: { cleanups += 1 }
                ),
                lifecycle: .noop
            )
        )
        let app = AgentSystemApp(spec: .cursor)
        for type in [HookEventType.sessionStart, .stop, .userPromptSubmit, .postToolUse] {
            app.handle(event: AgentEvent(hookEventName: type.rawValue, sessionId: "s", toolUseId: "t"), context: context)
        }

        #expect(cleanups == 0)
        #expect(dismissals == 0)
    }
}
