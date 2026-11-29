import Foundation
import Network

/// Codex connector.
///
/// Two ingestion paths feed this source, with hooks preferred:
///
/// 1. **Hooks** (primary, PR openai/codex#17563+). Codex invokes
///    `hook-sender --source codex-cli` for the supported events
///    (`SessionStart`, `UserPromptSubmit`, `PreToolUse`,
///    `PermissionRequest`, `PostToolUse`, `PreCompact`, `PostCompact`,
///    `Stop`). The shared
///    `LocalServer` receives the payload and ``AppStore`` dispatches to
///    ``handleHookEvent(_:)`` or ``handleHookPermission(event:connection:)``.
/// 2. **JSONL tail** (fallback, older Codex). ``CodexSessionMonitor``
///    tails `~/.codex/sessions/*.jsonl` and emits synthesized events.
///    Runs in parallel with the hook path so installs on older Codex
///    versions keep working. Dedup tracks (sessionId, toolUseId) pairs
///    already served by hooks to prevent double-prompting on a
///    transitional Codex that emits both.
///
/// # Callback wiring
///
/// Set `onEvent` and `onInteraction` before calling `start()`:
///
/// ```swift
/// source.onEvent       = { event        in registry fan-out }
/// source.onInteraction = { interaction  in registry fan-out }
/// try source.start()
/// ```
///
/// # Turns that end on a question
///
/// A Codex turn can end with a question to the user instead of finished
/// work. The Stop is forwarded like any other (the session goes idle), and
/// the question is then presented as an AskUserQuestion card with the
/// terminal fallback transport, so the user is told Codex is waiting.
@MainActor
final class CodexSource: LocalHookConnector {
    let id = "codex-hooks"

    let monitor: CodexSessionMonitor
    private let terminalFocusChannel: TerminalFocusChannel

    /// Called for every passive event this source produces.
    var onEvent: ((AgentEvent) -> Void)?

    /// Called when a permission interaction must be presented to the user.
    /// The closure suspends until the user resolves the prompt.
    var onInteraction: ((ConnectorInteraction) async -> Void)?

    /// Keys of (sessionId, toolUseId) pairs already served by the hook
    /// path. The JSONL monitor will see the same events a few seconds
    /// later — suppress those to avoid double-prompting the user.
    private var hookServedKeys: [String: Date] = [:]
    private var hookServedSessions: [String: Date] = [:]
    /// Turn-end questions already presented, keyed by session and question,
    /// so the hook Stop and the session-log Stop of one turn open one card.
    private var presentedTurnQuestions: [String: Date] = [:]
    private let hookDedupTTL: TimeInterval = 300 // 5 minutes

    init(terminalFocusChannel: TerminalFocusChannel? = nil) {
        monitor = CodexSessionMonitor()
        self.terminalFocusChannel = terminalFocusChannel
            ?? TerminalFocusChannel(sessionReader: EmptyControlSessionReader())
    }

    /// Static so the system app can ask without building a source, its
    /// session monitor and a terminal focus channel.
    nonisolated static func isAvailable() -> Bool {
        if LocalBinaryResolver.resolve(
            "codex",
            explicitPaths: ["/usr/local/bin/codex", "/opt/homebrew/bin/codex"]
        ) != nil {
            return true
        }
        return FileManager.default.fileExists(atPath: CodexSessionMonitor.defaultSessionsRoot.path)
    }

    /// Start the JSONL monitor.
    ///
    /// Wire ``onEvent`` and ``onInteraction`` before calling this so that
    /// all ingestion paths forward events correctly.
    func start() throws {
        monitor.onEventReceived = { [weak self] event in
            guard let self else { return }
            Task { @MainActor in
                self.routeFromJSONL(event)
            }
        }
        monitor.start()
    }

    func stop() {
        monitor.stop()
    }

    func acceptsHook(_ event: AgentEvent) -> Bool {
        switch event.assistantClientKind {
        case .codex, .codexCLI, .codexDesktop:
            return true
        case .claude, .kimiCode, .grokBuild, .openCode, .cursor, .hermes, .unknown:
            return false
        }
    }

    // MARK: - Hook path (primary)

    /// Publish a Codex hook event. Records the dedup key so the JSONL
    /// tail path will skip the matching record when it appears.
    func handleHookEvent(_ event: AgentEvent) {
        recordHookKey(event)

        // Codex reports an async question's delivery receipt as a tool
        // result. It is not the answer, and closing the card on it would
        // hide the question a second after it appears.
        if Self.isAsyncQuestionReceipt(event) { return }

        forward(event)
    }

    /// Start a permission interaction for a Codex hook payload.
    /// Codex uses terminal fallback capabilities: Masko can release the
    /// held hook with an empty 200 so Codex shows its native terminal
    /// prompt, but it does not send background allow/deny envelopes.
    func handleHookPermission(event: AgentEvent, connection: NWConnection) {
        recordHookKey(event)

        onEvent?(event)
        presentHeldHook(event, connection: connection, capabilities: HookConnectionTransport.nativePromptCapabilities)
    }

    // MARK: - JSONL path (fallback)

    func routeFromJSONL(_ event: AgentEvent) {
        if isServedByHook(event) { return }

        if event.eventType == .permissionRequest {
            onEvent?(event)
            presentTerminalFallback(event)
            return
        }

        forward(event)
    }

    /// Publish a passive event, then present the question a Stop ends on.
    /// The Stop goes first so the session is idle and earlier cards are
    /// cleared before the question card opens.
    /// Cost: sub-ms per event (a suffix check on Stop text and a dictionary
    /// lookup); no timers, threads or I/O.
    private func forward(_ event: AgentEvent) {
        if event.eventType == .userPromptSubmit, let sessionId = event.sessionId {
            presentedTurnQuestions = presentedTurnQuestions.filter { !$0.key.hasPrefix(sessionId + "|") }
        }

        let question = CodexEventMapper.turnEndQuestion(for: event)
        if let question, let sessionId = question.sessionId {
            // The hook Stop and the session-log Stop of one turn carry the
            // same question. Forwarding the second would close the open card.
            let key = sessionId + "|" + (question.message ?? "")
            guard presentedTurnQuestions[key] == nil else { return }
            presentedTurnQuestions[key] = Date()
            sweepExpiredKeys()
        }

        onEvent?(event)

        // Interaction only: the turn is over, so this request must not
        // record the session as running again.
        if let question {
            presentTerminalFallback(question)
        }
    }

    private func presentTerminalFallback(_ event: AgentEvent) {
        presentTerminalFallback(
            for: event,
            focus: terminalFocusChannel,
            prefersNewestCodex: event.assistantClientKind == .codexDesktop
        )
    }

    private static func isAsyncQuestionReceipt(_ event: AgentEvent) -> Bool {
        guard event.eventType == .postToolUse || event.eventType == .postToolUseFailure else {
            return false
        }
        return event.toolName == CodexEventMapper.asyncQuestionToolName
    }

    // MARK: - Dedup

    private func dedupKey(_ event: AgentEvent) -> String? {
        guard let sessionId = event.sessionId, !sessionId.isEmpty else { return nil }
        guard let toolUseId = event.toolUseId, !toolUseId.isEmpty else { return nil }
        return "\(event.hookEventName)|\(sessionId)|\(toolUseId)"
    }

    private func taskDedupKey(_ event: AgentEvent) -> String? {
        guard let sessionId = event.sessionId, !sessionId.isEmpty else { return nil }
        guard let taskId = event.taskId, !taskId.isEmpty else { return nil }
        return "\(event.hookEventName)|\(sessionId)|task:\(taskId)"
    }

    private func sessionDedupKey(_ event: AgentEvent) -> String? {
        // O(1) per event, no timers or I/O. Compact lifecycle events have no
        // tool/task id, so they need event-specific session keys instead of
        // broad session activity dedup.
        // When a stable task id exists, the task key is the authority. Adding
        // a session key as well would let one turn suppress the next turn's
        // completion for the full dedup TTL.
        guard event.taskId?.isEmpty != false, event.toolUseId?.isEmpty != false else {
            return nil
        }
        switch event.eventType {
        case .sessionStart, .userPromptSubmit, .preCompact, .postCompact, .stop, .taskCompleted:
            break
        default:
            return nil
        }
        guard let sessionId = event.sessionId, !sessionId.isEmpty else { return nil }
        return "\(event.hookEventName)|\(sessionId)"
    }

    private func recordHookKey(_ event: AgentEvent) {
        let now = Date()
        if let key = dedupKey(event) {
            hookServedKeys[key] = now
        }
        if let key = taskDedupKey(event) {
            hookServedKeys[key] = now
        }
        if let key = sessionDedupKey(event) {
            hookServedKeys[key] = now
        }
        if let sessionId = event.sessionId, !sessionId.isEmpty {
            hookServedSessions[sessionId] = now
        }
        sweepExpiredKeys()
    }

    private func isServedByHook(_ event: AgentEvent) -> Bool {
        // User-initiated interrupts (Escape key on Codex) only ever surface
        // through the JSONL `turn_aborted` line — Codex does not fire a
        // Stop hook on interrupt. If the session-level dedup below caught
        // this Stop, the mascot would stay "working" forever after every
        // escape. Bypass dedup whenever reason == "interrupted".
        if event.eventType == .stop, event.reason == "interrupted" {
            return false
        }

        let now = Date()
        let keys = [dedupKey(event), taskDedupKey(event), sessionDedupKey(event)].compactMap { $0 }
        if keys.contains(where: { key in
            guard let seenAt = hookServedKeys[key] else { return false }
            return now.timeIntervalSince(seenAt) < hookDedupTTL
        }) {
            return true
        }

        // If hooks are active for a session, lifecycle JSONL records without
        // stable ids are fallback noise. Tool events still need explicit
        // tool/task keys so a missing hook cannot hide a permission.
        guard event.toolUseId == nil, event.taskId == nil,
              let sessionId = event.sessionId,
              let seenAt = hookServedSessions[sessionId],
              now.timeIntervalSince(seenAt) < hookDedupTTL else {
            return false
        }
        switch event.eventType {
        case .sessionStart, .userPromptSubmit:
            return true
        case .preCompact, .postCompact:
            // Compact exit must not be suppressed by unrelated hook activity:
            // a JSONL PostCompact may be the only signal that recovers a
            // session after the PostCompact hook was interrupted or missed.
            return false
        case .stop, .taskCompleted:
            // Stop/task completion must only be suppressed by matching
            // lifecycle keys above. If a hook Stop is missed, JSONL is the
            // fallback that clears the working state.
            return false
        default:
            return false
        }
    }

    private func sweepExpiredKeys() {
        let cutoff = Date().addingTimeInterval(-hookDedupTTL)
        hookServedKeys = hookServedKeys.filter { $0.value >= cutoff }
        hookServedSessions = hookServedSessions.filter { $0.value >= cutoff }
        presentedTurnQuestions = presentedTurnQuestions.filter { $0.value >= cutoff }
    }
}
