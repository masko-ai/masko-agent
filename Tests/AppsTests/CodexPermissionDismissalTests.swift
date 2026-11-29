import XCTest
@testable import masko

/// Reproduction + regression tests for the reported Codex bug: in a burst of
/// permission prompts, most clear but 2-3 stay stuck around the mascot.
///
/// These drive the REAL ``ActiveInteractionRegistry`` matching + tombstone
/// logic - the code that decides whether a card is shown/removed - and resolve
/// each card the same way ``AgentSystemApp/onConnectorEvent(_:from:context:)`` for Codex does:
///   - tool finished (PostToolUse) -> dismiss by `firstMatchingID(toolUseId)`;
///     on a MISS it records a tombstone (the fix for the async-insert race).
///   - a card about to show consumes any tombstone for its id and is dropped if
///     present (so a resolve that raced ahead of the insert still clears it).
@MainActor
final class CodexPermissionDismissalTests: XCTestCase {
    private let session = "codex-session"

    private func request(
        toolUseId: String?,
        agentId: String? = nil,
        toolName: String = "exec_command",
        command: String? = nil
    ) -> InteractionRequest {
        InteractionRequest(
            id: UUID(),
            sessionId: session,
            agentId: agentId,
            toolName: toolName,
            toolInput: command.map { ["command": AnyCodable($0)] },
            toolUseId: toolUseId,
            assistantDisplayName: "Codex"
        )
    }

    private func insertCard(_ reg: ActiveInteractionRegistry, _ req: InteractionRequest) {
        reg.insert(
            id: req.id,
            request: req,
            transport: MockResponseTransport(),
            resolvedToolUseId: req.toolUseId,
            responseHandler: TestInteractionResponseHandler(transport: MockResponseTransport())
        )
    }

    /// Mirror the Codex AgentSystemApp's PostToolUse dismissal: match by toolUseId and
    /// remove; on a miss, leave a tombstone (exactly as InteractionLifecycle
    /// Channel.dismissByToolUseId now does).
    private func resolveToolUse(_ reg: ActiveInteractionRegistry, toolUseId: String) {
        if let match = reg.firstMatchingID(sessionId: session, toolUseId: toolUseId) {
            reg.removeRuntimeState(for: match.id)
        } else {
            reg.recordResolvedToolUseTombstone(sessionId: session, toolUseId: toolUseId)
        }
    }

    /// Mirror admission (NotificationStore.prepareActiveInteraction): a card
    /// whose id is tombstoned is dropped instead of inserted. Returns whether
    /// the card was actually shown.
    @discardableResult
    private func admitCard(_ reg: ActiveInteractionRegistry, _ req: InteractionRequest) -> Bool {
        if let toolUseId = req.toolUseId,
           reg.consumeResolvedToolUseTombstone(sessionId: session, toolUseId: toolUseId) {
            return false
        }
        insertCard(reg, req)
        return true
    }

    // MARK: - Burst behaviour

    /// Baseline: eight exec permissions, each card inserted before its resolve
    /// arrives -> all clear by id.
    func testBurstAllExecCommandsClearViaPostToolUse() {
        let reg = ActiveInteractionRegistry()
        for i in 1...8 { admitCard(reg, request(toolUseId: "c\(i)")) }
        XCTAssertEqual(reg.requestCount, 8)

        for i in 1...8 { resolveToolUse(reg, toolUseId: "c\(i)") }

        XCTAssertEqual(reg.requestCount, 0, "every exec permission with a matching PostToolUse clears")
    }

    /// The race: for two of the eight, the resolve is processed BEFORE the card
    /// inserts. The dismiss-miss leaves a tombstone; the card then consumes it
    /// and is never shown. Previously these orphaned around the mascot.
    func testResolveArrivingBeforeAsyncInsertDoesNotOrphanTheCard() {
        let reg = ActiveInteractionRegistry()

        // Six normal: insert then resolve -> clears.
        for i in 1...6 {
            admitCard(reg, request(toolUseId: "c\(i)"))
            resolveToolUse(reg, toolUseId: "c\(i)")
        }
        // Two fast: resolve first (miss -> tombstone), then the card tries to
        // show and is dropped.
        for i in 7...8 {
            resolveToolUse(reg, toolUseId: "c\(i)")
            let shown = admitCard(reg, request(toolUseId: "c\(i)"))
            XCTAssertFalse(shown, "a card resolved before it inserted must not be shown")
        }

        XCTAssertEqual(reg.requestCount, 0, "no card is left stuck after a racing resolve")
    }

    // MARK: - False-suppression guards

    /// A tombstone is single-use: it suppresses at most one future card. A
    /// second card with the same id (a genuinely new prompt) still shows.
    func testTombstoneIsConsumedOnceOnly() {
        let reg = ActiveInteractionRegistry()
        reg.recordResolvedToolUseTombstone(sessionId: session, toolUseId: "c1")

        XCTAssertFalse(admitCard(reg, request(toolUseId: "c1")), "first card with the tombstoned id is dropped")
        XCTAssertTrue(admitCard(reg, request(toolUseId: "c1")), "a later card with the same id is NOT suppressed")
        XCTAssertEqual(reg.requestCount, 1)
    }

    /// A tombstone older than the TTL must not suppress a legitimate later card
    /// (e.g. a call id re-used in a much later turn).
    func testExpiredTombstoneDoesNotSuppress() {
        let reg = ActiveInteractionRegistry()
        let t0 = Date(timeIntervalSince1970: 1_000)
        reg.recordResolvedToolUseTombstone(sessionId: session, toolUseId: "c1", at: t0)

        let suppressed = reg.consumeResolvedToolUseTombstone(
            sessionId: session, toolUseId: "c1", now: t0.addingTimeInterval(10)
        )
        XCTAssertFalse(suppressed, "a tombstone past its TTL must not drop a card")
    }

    /// A tombstone is scoped to its session; it must never drop a card in
    /// another session.
    func testTombstoneIsScopedToSession() {
        let reg = ActiveInteractionRegistry()
        reg.recordResolvedToolUseTombstone(sessionId: "session-A", toolUseId: "c1")

        XCTAssertFalse(
            reg.consumeResolvedToolUseTombstone(sessionId: "session-B", toolUseId: "c1"),
            "a tombstone in one session must not suppress a card in another"
        )
    }

    // MARK: - PreToolUse id-recovery survives a same-tool burst (the real cause)

    /// Codex emits a `PreToolUse` carrying a `call_id` AND an id-less
    /// `PermissionRequest` for the same command. The PermissionRequest recovers
    /// its id from the cached PreToolUse. In a burst, every Codex shell command
    /// is `agent=nil, toolName="Bash"`, so without the command in the cache key
    /// they all collide and only one id survives - the others orphan. This
    /// proves each id-less request recovers ITS OWN command's id.
    func testConcurrentSameToolCommandsRecoverTheirOwnCachedIds() {
        let reg = ActiveInteractionRegistry()
        reg.cachePreToolUse(sessionId: session, agentId: nil, toolName: "Bash", toolUseId: "call_A", command: "git commit -m a")
        reg.cachePreToolUse(sessionId: session, agentId: nil, toolName: "Bash", toolUseId: "call_B", command: "curl -X DELETE x")

        // Recover out of order to prove there is no clobbering.
        let recoveredB = reg.takeCachedToolUseId(for: request(toolUseId: nil, toolName: "Bash", command: "curl -X DELETE x"))
        let recoveredA = reg.takeCachedToolUseId(for: request(toolUseId: nil, toolName: "Bash", command: "git commit -m a"))

        XCTAssertEqual(recoveredB, "call_B", "each id-less PermissionRequest recovers its own command's id")
        XCTAssertEqual(recoveredA, "call_A", "the sibling command's id is not clobbered by the shared (session,Bash) key")
    }

    // MARK: - No-id question now carries a stable id (Fix 2)

    /// A Codex question synthesized from an agent message (phase "commentary",
    /// question-shaped text) must now carry a stable toolUseId, and two
    /// separately-emitted questions must get DISTINCT ids - so they can be
    /// matched/dismissed individually and the arbiter does not conflate them.
    func testSynthesizedQuestionCarriesStableDistinctToolUseId() {
        let q1 = parseSynthesizedQuestion(timestamp: "2026-06-02T05:26:48.129Z")
        let q2 = parseSynthesizedQuestion(timestamp: "2026-06-02T05:27:17.081Z")

        XCTAssertNotNil(q1?.toolUseId, "a synthesized question must carry a toolUseId")
        XCTAssertNotNil(q2?.toolUseId)
        XCTAssertNotEqual(q1?.toolUseId, q2?.toolUseId, "two questions emitted at different times get distinct ids")

        // Stable across re-parse: same record -> same id.
        let q1again = parseSynthesizedQuestion(timestamp: "2026-06-02T05:26:48.129Z")
        XCTAssertEqual(q1?.toolUseId, q1again?.toolUseId, "the id is deterministic for a given record")
    }

    /// Parse one agent_message rollout record that triggers the synthesized
    /// question and return its PermissionRequest event.
    private func parseSynthesizedQuestion(timestamp: String) -> AgentEvent? {
        let line = """
        {"type":"event_msg","timestamp":"\(timestamp)","payload":{"type":"agent_message","phase":"commentary","message":"Which option do you want, A or B?"}}
        """
        let url = URL(fileURLWithPath: "/tmp/rollout-\(session).jsonl")
        let context = CodexSessionContext(sessionId: session, cwd: nil, source: nil, originator: nil)
        let result = CodexEventMapper.parse(line: line, fileURL: url, context: context)
        return result.events.first { $0.eventType == .permissionRequest }
    }
}
