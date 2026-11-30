import Foundation
import Network

/// Claude Code connector.
///
/// Uses the AppStore-owned ``LocalServer`` listener, but does not bind its
/// `onEventReceived` / `onPermissionRequest` callbacks. The
/// shared `/hook` route now receives payloads from multiple agents
/// (Claude Code + Codex), so dispatch lives in ``AppStore`` which knows
/// about every connector. This source exposes `handleHookPermission`
/// for that dispatcher to call when a Claude-shaped payload arrives.
///
/// # Callback wiring
///
/// Set `onEvent` and `onInteraction` before calling `start()` so that
/// `handleHookPermission` can forward interactions without needing a
/// direct `EventBus` reference:
///
/// ```swift
/// source.onEvent       = { event        in registry fan-out }
/// source.onInteraction = { interaction  in registry fan-out }
/// try source.start()
/// ```
///
/// # Permission lifecycle
///
/// ```
/// curl (Claude Code hook-sender, --max-time 120)
///       │
///       ▼
/// LocalServer POST /hook ──► AppStore.dispatchHookPermission
///       │                            │ assistantClientKind == .claude
///       │                            ▼
///       │             ClaudeCodeSource.handleHookPermission
///       │                            │
///       │                            ▼
///       │             HookConnectionTransport (answerable capabilities)
///       │                            │
///       │                            ▼
///       │             onInteraction?(interaction)
///       │                            │ suspend
///       │                            ▼
///       │             InteractionChannel.add(request:transport:)
///       │                            │
///       │                            ▼ user clicks Allow
///       │             InteractionResolutionChannel.resolve(.allow)
///       │                            │
///       │                            ▼
///       │             transport.sendDecision(.allow)
///       │                            │
///       ◄────────────────────────────┘
/// curl receives HTTP 200, tool proceeds
/// ```
///
/// Transport close (curl timeout): `HookConnectionTransport.onRemoteClose`
/// fires and the interaction resolution channel clears runtime state.
@MainActor
final class ClaudeCodeSource: LocalHookConnector {
    let id = "claude-code-hooks"

    /// Transcript-truth monitors, one per registered Claude account root
    /// (default `~/.claude/projects` plus each extra `CLAUDE_CONFIG_DIR`
    /// from `ClaudeAccountRegistry`). Each tails its root's `*.jsonl` and
    /// synthesizes a `Stop`-shaped event when a turn ends, so a missed `Stop`
    /// hook still releases the mascot. Owned here (not in AppStore) so their
    /// events flow through the same `onEvent` fan-out as real hooks - exactly
    /// how `CodexSource` owns `CodexSessionMonitor`. Built once per start:
    /// the account list can no longer change while the app runs.
    private(set) var claudeMonitors: [ClaudeSessionMonitor] = []

    /// New-transcript-bytes callback (TokenLedger wiring), applied to every
    /// monitor.
    var onTranscriptReadable: ((_ path: String, _ sessionId: String, _ cwd: String?) -> Void)? {
        didSet {
            for monitor in claudeMonitors {
                monitor.onTranscriptReadable = onTranscriptReadable
            }
        }
    }

    /// Recent real-hook lifecycle timestamps keyed by `"<event>|<sessionId>"`
    /// (e.g. `UserPromptSubmit|abc`, `Stop|abc`). The monitor's synthesized
    /// equivalent is suppressed when a real hook fired recently for the same
    /// session, so a healthy session is driven by the instant hook and the
    /// transcript only fills the gap (the Claude analogue of CodexSource's
    /// hook-vs-JSONL dedup).
    private var hookLifecycleKeys: [String: Date] = [:]
    /// The same for the monitor's forwarded prompts and Stops, so a hook
    /// that arrives after the monitor's copy of the same turn is not
    /// forwarded again: each turn start and end is published once,
    /// whichever path comes first (invariant I31).
    private var monitorLifecycleKeys: [String: Date] = [:]
    private let hookDedupTTL: TimeInterval = 30
    /// When each session's current turn began (its UserPromptSubmit hook, or
    /// the monitor's when that hook was missed) and when its last turn ended
    /// (a Stop from either). A hook Stop from before the current turn began
    /// never hides this turn's end, and a hook prompt from before the last
    /// end never hides the next turn's start (invariant I31).
    private var turnStarts: [String: Date] = [:]
    private var turnEnds: [String: Date] = [:]
    /// The clock, replaced in tests.
    var now: () -> Date = Date.init

    /// Called for every passive event this source produces.
    var onEvent: ((AgentEvent) -> Void)?

    /// Called when a permission interaction must be presented to the user.
    /// The closure suspends until the user resolves the prompt.
    var onInteraction: ((ConnectorInteraction) async -> Void)?

    /// Start Claude transcript observation.
    ///
    /// Wire ``onEvent`` and ``onInteraction`` before calling this so that
    /// ``handleHookPermission(event:connection:)`` can forward interactions.
    func start() throws {
        // Transcript monitors: synthesized turn-end Stops flow through the same
        // onEvent fan-out as real hooks, deduped against recent real Stops.
        // One monitor per registered Claude account root, built on the first
        // start and kept across stop/start so a resume keeps its offsets.
        if claudeMonitors.isEmpty {
            claudeMonitors = makeMonitors()
        }
        for monitor in claudeMonitors where !monitor.isRunning {
            monitor.start()
        }
    }

    func stop() {
        for monitor in claudeMonitors {
            monitor.stop()
        }
    }

    private func makeMonitors() -> [ClaudeSessionMonitor] {
        ClaudeAccountRegistry.allAccounts.map { account in
            let root = URL(fileURLWithPath: account.configDir).appendingPathComponent("projects")
                .standardizedFileURL.resolvingSymlinksInPath()
            let monitor = ClaudeSessionMonitor(rootURL: root)
            monitor.onEventReceived = { [weak self] event in
                Task { @MainActor in
                    self?.routeMonitorEvent(event)
                }
            }
            monitor.onTranscriptReadable = onTranscriptReadable
            return monitor
        }
    }

    func acceptsHook(_ event: AgentEvent) -> Bool {
        event.assistantClientKind == .claude
    }

    func handleHookEvent(_ event: AgentEvent) {
        // Record real lifecycle hooks so the monitor's synthesized equivalent
        // for the same session is suppressed (avoids double working/clear).
        // SessionEnd also blocks a synthesized Stop (both mean "turn over").
        if let sessionId = event.sessionId, !sessionId.isEmpty {
            sweepExpiredLifecycleKeys()
            if isAlreadyPublishedByMonitor(event, sessionId: sessionId) { return }
            switch event.eventType {
            case .userPromptSubmit:
                hookLifecycleKeys[dedupKey(.userPromptSubmit, sessionId)] = now()
                turnStarts[sessionId] = now()
            case .stop, .sessionEnd:
                hookLifecycleKeys[dedupKey(.stop, sessionId)] = now()
                turnEnds[sessionId] = now()
            default:
                break
            }
        }
        onEvent?(event)
    }

    /// Route a transcript-monitor event (synthesized UserPromptSubmit on turn
    /// start, Stop on turn end). Suppressed when the matching real hook fired
    /// for the same session recently, so the hook stays the instant fast path
    /// and the monitor only fills the gap when a hook is missed.
    func routeMonitorEvent(_ event: AgentEvent) {
        guard let eventType = event.eventType, let sessionId = event.sessionId else {
            onEvent?(event)
            return
        }
        let now = now()
        if let seenAt = hookLifecycleKeys[dedupKey(eventType, sessionId)],
           now.timeIntervalSince(seenAt) < hookDedupTTL,
           !belongsToALaterTurn(event, eventType, hookSeenAt: seenAt, sessionId: sessionId) {
            return
        }
        switch eventType {
        case .userPromptSubmit:
            turnStarts[sessionId] = now
            monitorLifecycleKeys[dedupKey(.userPromptSubmit, sessionId)] = now
        case .stop:
            turnEnds[sessionId] = now
            // Only the close of the turn running now stands for the hook
            // Stop still to come.
            if Self.isTurnEnd(event) {
                monitorLifecycleKeys[dedupKey(.stop, sessionId)] = now
            }
        default: break
        }
        onEvent?(event)
    }

    /// True when the monitor already forwarded this turn's start (for a hook
    /// prompt) or end (for a hook Stop) less than `hookDedupTTL` ago. Only a
    /// copy from the current turn counts: a monitor Stop from before this
    /// turn began, or a monitor prompt from before the last turn ended, is
    /// another turn's.
    private func isAlreadyPublishedByMonitor(_ event: AgentEvent, sessionId: String) -> Bool {
        guard let eventType = event.eventType, eventType == .stop || eventType == .userPromptSubmit,
              let seenAt = monitorLifecycleKeys[dedupKey(eventType, sessionId)],
              now().timeIntervalSince(seenAt) < hookDedupTTL else {
            return false
        }
        switch eventType {
        case .stop:
            if let start = turnStarts[sessionId], start > seenAt { return false }
        default:
            if let end = turnEnds[sessionId], end > seenAt { return false }
        }
        return true
    }

    /// True when the hook event that would hide `event` came before the turn
    /// `event` is about: a hook Stop before the current turn began, or a hook
    /// prompt before the last turn ended.
    private func belongsToALaterTurn(
        _ event: AgentEvent,
        _ eventType: HookEventType,
        hookSeenAt: Date,
        sessionId: String
    ) -> Bool {
        switch eventType {
        case .stop:
            guard Self.isTurnEnd(event), let start = turnStarts[sessionId] else { return false }
            return start > hookSeenAt
        case .userPromptSubmit:
            guard let end = turnEnds[sessionId] else { return false }
            return end > hookSeenAt
        default:
            return false
        }
    }

    /// The monitor's close of the turn running now, as opposed to the close
    /// of the previous turn it writes when a new prompt supersedes it.
    private static func isTurnEnd(_ event: AgentEvent) -> Bool {
        event.reason != "transcript_superseded_by_new_prompt"
    }



    private func dedupKey(_ eventType: HookEventType, _ sessionId: String) -> String {
        "\(eventType.rawValue)|\(sessionId)"
    }

    private func sweepExpiredLifecycleKeys() {
        let cutoff = now().addingTimeInterval(-hookDedupTTL)
        hookLifecycleKeys = hookLifecycleKeys.filter { $0.value >= cutoff }
        monitorLifecycleKeys = monitorLifecycleKeys.filter { $0.value >= cutoff }
        // An expired start or end is older than every live hook key, so
        // dropping it never changes `belongsToALaterTurn`.
        turnStarts = turnStarts.filter { $0.value >= cutoff }
        turnEnds = turnEnds.filter { $0.value >= cutoff }
    }

    /// Start a blocking permission interaction for a Claude-shaped hook
    /// payload. Called from ``AppStore``'s `/hook` dispatcher.
    func handleHookPermission(event: AgentEvent, connection: NWConnection) {
        onEvent?(event)
        presentHeldHook(event, connection: connection, capabilities: HookConnectionTransport.answerableCapabilities)
    }
}
