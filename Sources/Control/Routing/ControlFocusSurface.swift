import AppKit
import Foundation

/// Where a jump to an agent was asked for: the `surface` of
/// `desktop_jumped_to_agent`.
enum AgentJumpSurface: String, CaseIterable {
    case statsPill = "stats_pill", shortcut, cardShortcut = "card_shortcut"
    case mascotCard = "mascot_card", collapsedPill = "collapsed_pill"
    case toast
}

/// Control-facing focus surface for global focus hotkeys.
///
/// AppStore wires the hotkey. Control owns target selection and outbound
/// terminal focus effects. Every jump to an agent goes through here, and
/// each sends one `desktop_jumped_to_agent` after its effect.
@MainActor
final class ControlFocusSurface {
    typealias SessionListOpenHandler = () -> Void

    enum Result: Equatable {
        case requestTerminal
        case requestCodexBridge
        case toastSession
        case recentSession
        case activeSession
        /// Several agents run: their list opens next to the mascot.
        case sessionList
        /// No request, toast or session can be brought to the front.
        case nothingToFocus
        case noActiveSession
    }

    /// What a jump brought to the front: the `target` of the jump event.
    enum JumpTarget: String {
        case request, session, toast, recentSession = "recent_session"
        case sessionList = "session_list"
    }

    /// How a jump ended: the `result` of the jump event.
    enum JumpResult: String {
        case terminal, codexBridge = "codex_bridge", listOpened = "list_opened"
        case notFound = "not_found"
    }

    private let interactionSurface: ControlInteractionSurface
    private let sessionReader: any ControlSessionReading
    private let interactionActionRouter: InteractionActionRouter
    private let terminalFocusChannel: TerminalFocusChannel
    private let sessionListOpenHandler: SessionListOpenHandler
    private let track: (AnalyticsEvent, [String: Any]) -> Void

    init(
        interactionSurface: ControlInteractionSurface,
        sessionReader: any ControlSessionReading,
        interactionActionRouter: InteractionActionRouter,
        terminalFocusChannel: TerminalFocusChannel,
        sessionListOpenHandler: @escaping SessionListOpenHandler,
        track: @escaping (AnalyticsEvent, [String: Any]) -> Void = { event, properties in
            AnalyticsService.shared.track(event, properties: properties)
        }
    ) {
        self.interactionSurface = interactionSurface
        self.sessionReader = sessionReader
        self.interactionActionRouter = interactionActionRouter
        self.terminalFocusChannel = terminalFocusChannel
        self.sessionListOpenHandler = sessionListOpenHandler
        self.track = track
    }

    @discardableResult
    func focusCurrentTarget(surface: AgentJumpSurface) -> Result {
        if let requestId = interactionSurface.topFocusableRequestId() {
            let agent = interactionActionRouter.requestAgent(interactionId: requestId)
            if let result = interactionActionRouter.focusRequest(interactionId: requestId).map(focusResult) {
                trackJump(surface, target: .request, result: Self.jumpResult(result), agent: agent)
                return result
            }
        }

        if let toast = interactionSurface.topFocusableToast(),
           terminalFocusChannel.focusSession(id: toast.sessionId) {
            interactionSurface.dismissToast(id: toast.toastId)
            trackJump(surface, target: .toast, result: .terminal, agent: agent(ofSession: toast.sessionId))
            return .toastSession
        }

        // Pick the CURRENT session, not the oldest. Sessions are stored
        // newest-first (inserted at index 0), so prefer, in order: newest
        // running > newest active > newest focusable. Using `.last` here
        // grabbed the OLDEST focusable session, which sent focus to a stale
        // terminal (e.g. an old Cursor session) instead of the one the user
        // is actually working in.
        let focusable = sessionReader.sessions.filter(Self.canFocusSession)
        if let session = focusable.first(where: { $0.status == .active && $0.phase == .running })
            ?? focusable.first(where: { $0.status == .active })
            ?? focusable.first {
            let focused = terminalFocusChannel.focusSession(id: session.id)
            trackJump(surface, target: .recentSession, result: focused ? .terminal : .notFound, agent: session.agentSource)
            return .recentSession
        }

        trackJump(surface, target: .recentSession, result: .notFound, agent: nil)
        return .nothingToFocus
    }

    @discardableResult
    func focusRequest(interactionId: UUID, surface: AgentJumpSurface) -> Result? {
        let agent = interactionActionRouter.requestAgent(interactionId: interactionId)
        let result = interactionActionRouter.focusRequest(interactionId: interactionId).map(focusResult)
        trackJump(surface, target: .request, result: result.map(Self.jumpResult) ?? .notFound, agent: agent)
        return result
    }

    @discardableResult
    func focusSession(id sessionId: String, surface: AgentJumpSurface) -> Bool {
        let focused = terminalFocusChannel.focusSession(id: sessionId)
        trackJump(surface, target: .session, result: focused ? .terminal : .notFound, agent: agent(ofSession: sessionId))
        return focused
    }

    @discardableResult
    func focusActiveSessionSummary(surface: AgentJumpSurface) -> Result {
        let activeSessions = sessionReader.activeSessions
        if activeSessions.count == 1, let session = activeSessions.first {
            let focused = terminalFocusChannel.focusSession(id: session.id)
            trackJump(surface, target: .session, result: focused ? .terminal : .notFound, agent: session.agentSource)
            return .activeSession
        }
        if activeSessions.count > 1 {
            sessionListOpenHandler()
            trackJump(surface, target: .sessionList, result: .listOpened, agent: nil)
            return .sessionList
        }
        trackJump(surface, target: .session, result: .notFound, agent: nil)
        return .noActiveSession
    }

    private func focusResult(_ result: InteractionActionRouter.RequestFocusResult) -> Result {
        switch result {
        case .codexBridge:
            return .requestCodexBridge
        case .terminal:
            return .requestTerminal
        }
    }

    private static func jumpResult(_ result: Result) -> JumpResult {
        result == .requestCodexBridge ? .codexBridge : .terminal
    }

    private func agent(ofSession sessionId: String) -> AgentSource? {
        sessionReader.sessions.first { $0.id == sessionId }?.agentSource
    }

    private func trackJump(_ surface: AgentJumpSurface, target: JumpTarget, result: JumpResult, agent: AgentSource?) {
        track(.jumpedToAgent, Self.jumpProperties(surface: surface, target: target, result: result, agent: agent))
    }

    /// Pure: the jump event's properties. The agent is its app id, left out
    /// when unknown.
    nonisolated static func jumpProperties(
        surface: AgentJumpSurface,
        target: JumpTarget,
        result: JumpResult,
        agent: AgentSource?
    ) -> [String: Any] {
        var properties: [String: Any] = [
            "surface": surface.rawValue,
            "target": target.rawValue,
            "result": result.rawValue,
        ]
        if let agent, agent != .unknown {
            properties["agent"] = agent.analyticsAppId
        }
        return properties
    }

    nonisolated static func canFocusSession(_ session: AgentSession) -> Bool {
        session.terminalPid != nil
            || session.shellPid != nil
            || ClaudeDesktopSession.isHostSessionId(session.hostSessionId)
            || (session.agentSource == .cursor && session.projectDir != nil)
    }
}
