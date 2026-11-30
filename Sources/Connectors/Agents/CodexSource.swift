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
///    versions keep working. Dedup tracks the keys of events each path
///    already published, so an event both paths see is published once,
///    whichever arrives first (CODEX-09). Keys without a tool or turn id
///    are scoped to one turn (invariant I31).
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

    private enum Path { case hook, log }

    /// A dedup key one path published, with the order it was published in.
    private struct Published {
        let at: Date
        let order: Int
        let path: Path
    }

    /// Keys of events already published, by path: the hook path records
    /// every hook it receives, the log path only what it published. The
    /// other path's copy of the same event (usually the session log a few
    /// seconds after the hook, sometimes the other way round) is dropped,
    /// to avoid double-prompting the user.
    private var publishedKeys: [String: Published] = [:]
    private var hookServedSessions: [String: Date] = [:]
    /// Publish order of each session's last turn start (UserPromptSubmit)
    /// and turn end (Stop), from either path. A session key without a turn
    /// id belongs to one turn: a Stop key published before the current turn
    /// began, or a prompt key before the last turn ended, hides nothing.
    private var publishOrder = 0
    private var turnStartOrder: [String: Int] = [:]
    private var turnEndOrder: [String: Int] = [:]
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
        // The session log published this event first (CODEX-09).
        if isPublished(event, by: .log) { return }
        recordKeys(event, path: .hook)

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
        recordKeys(event, path: .hook)

        onEvent?(event)
        presentHeldHook(event, connection: connection, capabilities: HookConnectionTransport.nativePromptCapabilities)
    }

    // MARK: - JSONL path (fallback)

    func routeFromJSONL(_ event: AgentEvent) {
        if isServedByHook(event) { return }
        recordKeys(event, path: .log)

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

    private func recordKeys(_ event: AgentEvent, path: Path) {
        let now = Date()
        publishOrder += 1
        let published = Published(at: now, order: publishOrder, path: path)
        for key in [dedupKey(event), taskDedupKey(event), sessionDedupKey(event)].compactMap({ $0 }) {
            publishedKeys[key] = published
        }
        if let sessionId = event.sessionId, !sessionId.isEmpty {
            if path == .hook {
                hookServedSessions[sessionId] = now
            }
            switch event.eventType {
            case .userPromptSubmit: turnStartOrder[sessionId] = publishOrder
            case .stop: turnEndOrder[sessionId] = publishOrder
            default: break
            }
        }
        sweepExpiredKeys()
    }

    /// True when `path` published this event less than `hookDedupTTL` ago.
    /// A session key (no tool or turn id) only counts within its turn: so a
    /// turn whose Stop hook is lost still ends on the session log's Stop.
    /// The cost: a session-log Stop of the last turn that lags behind the
    /// next prompt's hook is published too (Codex sends a turn id, so this
    /// only concerns older versions).
    private func isPublished(_ event: AgentEvent, by path: Path) -> Bool {
        let now = Date()
        let isFresh: (String) -> Published? = { key in
            guard let published = self.publishedKeys[key], published.path == path,
                  now.timeIntervalSince(published.at) < self.hookDedupTTL else { return nil }
            return published
        }
        if [dedupKey(event), taskDedupKey(event)].compactMap({ $0 }).contains(where: { isFresh($0) != nil }) {
            return true
        }
        guard let key = sessionDedupKey(event), let published = isFresh(key),
              let sessionId = event.sessionId else {
            return false
        }
        switch event.eventType {
        case .userPromptSubmit:
            return published.order > (turnEndOrder[sessionId] ?? 0)
        case .stop, .taskCompleted, .preCompact, .postCompact:
            return published.order > (turnStartOrder[sessionId] ?? 0)
        default:
            return true
        }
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
        if isPublished(event, by: .hook) {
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
        publishedKeys = publishedKeys.filter { $0.value.at >= cutoff }
        hookServedSessions = hookServedSessions.filter { $0.value >= cutoff }
        presentedTurnQuestions = presentedTurnQuestions.filter { $0.value >= cutoff }
    }
}
