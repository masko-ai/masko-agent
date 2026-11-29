import Foundation

struct TerminalFocusTarget: Equatable {
    let terminalPid: Int?
    let shellPid: Int?
    let projectDir: String?
    let sessionId: String?
    let source: String?
    let prefersNewestInteractiveCodexProcess: Bool

    init(
        terminalPid: Int? = nil,
        shellPid: Int? = nil,
        projectDir: String? = nil,
        sessionId: String? = nil,
        source: String? = nil,
        prefersNewestInteractiveCodexProcess: Bool = false
    ) {
        self.terminalPid = terminalPid
        self.shellPid = shellPid
        self.projectDir = projectDir
        self.sessionId = sessionId
        self.source = source
        self.prefersNewestInteractiveCodexProcess = prefersNewestInteractiveCodexProcess
    }
}

/// Channel for outbound terminal/session focus effects.
///
/// Control surfaces decide which user/request/session wins. This channel
/// performs the resolved focus effect through terminal and Codex bridge
/// utilities.
@MainActor
final class TerminalFocusChannel {
    typealias TerminalFocusHandler = (
        _ terminalPid: Int?,
        _ shellPid: Int?,
        _ projectDir: String?
    ) -> Void
    typealias SessionFocusHandler = (_ session: AgentSession) -> Void
    typealias CodexBridgeFocusHandler = (_ target: TerminalFocusTarget) -> Bool

    private let sessionReader: any ControlSessionReading
    private let terminalFocusHandler: TerminalFocusHandler
    private let sessionFocusHandler: SessionFocusHandler
    private let codexBridgeFocusHandler: CodexBridgeFocusHandler

    init(
        sessionReader: any ControlSessionReading,
        terminalFocusHandler: @escaping TerminalFocusHandler = { terminalPid, shellPid, projectDir in
            IDETerminalFocus.focus(terminalPid: terminalPid, shellPid: shellPid, projectDir: projectDir)
        },
        sessionFocusHandler: @escaping SessionFocusHandler = IDETerminalFocus.focusSession,
        codexBridgeFocusHandler: @escaping CodexBridgeFocusHandler = { target in
            CodexInteractiveBridge.focus(target: target)
        }
    ) {
        self.sessionReader = sessionReader
        self.terminalFocusHandler = terminalFocusHandler
        self.sessionFocusHandler = sessionFocusHandler
        self.codexBridgeFocusHandler = codexBridgeFocusHandler
    }

    @discardableResult
    func focusSession(id sessionId: String) -> Bool {
        guard let session = sessionReader.sessions.first(where: { $0.id == sessionId }) else {
            return false
        }
        sessionFocusHandler(session)
        return true
    }

    @discardableResult
    func focusCodexBridge(target: TerminalFocusTarget) -> Bool {
        codexBridgeFocusHandler(target)
    }

    func focusTerminalFallback(target: TerminalFocusTarget) {
        if target.terminalPid == nil,
           focusCodexBridge(target: target) {
            return
        }

        focusTerminal(target)
    }

    func focusTerminal(_ target: TerminalFocusTarget) {
        focusTerminal(
            terminalPid: target.terminalPid,
            shellPid: target.shellPid,
            projectDir: target.projectDir,
            sessionId: target.sessionId,
            source: target.source
        )
    }

    func focusTerminal(
        terminalPid: Int?,
        shellPid: Int?,
        projectDir: String?,
        sessionId: String?,
        source: String?
    ) {
        if let sessionId,
           let matchedSession = sessionReader.sessions.first(where: { $0.id == sessionId }) {
            sessionFocusHandler(matchedSession)
            return
        }

        let resolvedSource = ControlSource(source)
        var resolvedPid = terminalPid
        var resolvedShellPid = shellPid
        if resolvedPid == nil, resolvedSource.isCodexAgent,
           let ctx = CodexInteractiveBridge.resolveTerminalContext(projectDir: projectDir) {
            resolvedPid = ctx.terminalPid
            resolvedShellPid = ctx.shellPid
        }

        terminalFocusHandler(resolvedPid, resolvedShellPid, projectDir)
    }
}

@MainActor
final class EmptyControlSessionReader: ControlSessionReading {
    var sessions: [AgentSession] { [] }
    var activeSessions: [AgentSession] { [] }
    var runningSessions: [AgentSession] { [] }
    var totalActiveSubagents: Int { 0 }
    var totalCompactCount: Int { 0 }
}
