import Foundation
import GRDB

/// Append-only ledger of token usage across all coding agents.
///
/// ## How each agent reports tokens
///
/// **Claude Code** - Does NOT include tokens in hook payloads. Instead, the Stop event
/// provides `transcript_path` pointing to a JSONL file (~/.claude/projects/.../session.jsonl).
/// Each assistant message in the transcript has a `usage` object with per-turn counts
/// (input_tokens, output_tokens, cache_read_input_tokens, cache_creation_input_tokens).
/// On each Stop event we read new lines from the transcript and insert one row per turn.
///
/// **Codex** - Reports tokens via `token_count` notification events parsed from session logs
/// (~/.codex/sessions/.../session.jsonl). These contain **cumulative running totals**
/// (e.g. first: 11k, second: 25k, not 14k). We compute the delta between consecutive
/// events per session and insert only the difference. Cache breakdown is not available.
///
/// **Future agents** - Any adapter that populates inputTokens/outputTokens on AgentEvent
/// will be recorded via the generic fallback path (assumes per-turn, not cumulative).
///
/// ## Storage
/// All data goes to `token_events` table in masko.db (shared with notifications, via GRDB).
/// Rows are append-only and never deleted - the counter only goes up.
/// `source` column tracks which agent ("claude_code", "codex", etc.).
/// `project` column stores the cwd path for per-project breakdowns.
///
/// ## Restart safety
/// Transcript file offsets are persisted in the `file_offsets` table so we don't
/// re-read already-processed lines after an app restart. Without this, restarting
/// mid-session would re-insert every turn from the transcript (no dedup on insert).
@Observable
final class TokenLedger {
    private static let totalsKey = "global"

    private(set) var lifetimeTokens: Int = 0
    private(set) var todayTokens: Int = 0

    @ObservationIgnored private let totalsBackfillQueue = DispatchQueue(
        label: "com.masko.agent.token-ledger-totals",
        qos: .utility
    )
    @ObservationIgnored private var totalsBackfillScheduled = false
    @ObservationIgnored private var totalsBackfillGeneration = 0
    @ObservationIgnored private var todayStart: TimeInterval = Calendar.current.startOfDay(for: Date()).timeIntervalSince1970
    private var dbQueue: DatabaseQueue
    /// Track file offset per session so we only read new transcript lines.
    /// Loaded from DB on init, persisted after each read.
    private var sessionFileOffsets: [String: UInt64] = [:]
    /// Last cumulative token counts per session (for Codex delta calculation).
    /// After a launch or an account switch, a session's first event seeds it
    /// from the rows already stored for that session, which add up to the
    /// last total seen, so a restart mid-session never counts the whole
    /// running total again (invariant I34).
    private var lastCumulativeTokens: [String: (input: Int, output: Int)] = [:]
    /// The last few Claude response ids counted per session: the lines of one
    /// response are next to each other, and a read can end between them.
    /// In memory: a restart between two lines of one response, a window of
    /// milliseconds, can count that response twice.
    private var countedMessageIds: [String: [String]] = [:]

    init(database: AppDatabase = .shared) {
        self.dbQueue = database.dbQueue
        loadFileOffsets()
        refreshTotals()
    }

    func rebind(database: AppDatabase) {
        dbQueue = database.dbQueue
        totalsBackfillGeneration += 1
        totalsBackfillScheduled = false
        sessionFileOffsets.removeAll()
        lastCumulativeTokens.removeAll()
        countedMessageIds.removeAll()
        loadFileOffsets()
        refreshTotals()
    }

    // MARK: - Record

    /// Entry point: routes to the correct recording strategy based on event type.
    func record(event: AgentEvent) {
        // Claude Code: Stop event with transcript_path - parse the JSONL file
        if let transcriptPath = event.transcriptPath {
            recordTranscript(
                path: transcriptPath,
                sessionId: event.sessionId ?? "unknown",
                cwd: event.cwd,
                fallbackModel: event.model
            )
            return
        }

        // Codex: token_count notification with cumulative totals - compute delta
        if event.notificationType == "codex_token_count" {
            recordCodexCumulative(event: event)
            return
        }

        // Fallback for future agents: per-turn token fields directly on the event
        let input = event.inputTokens ?? 0
        let output = event.outputTokens ?? 0
        guard input + output > 0 else { return }
        insert(
            sessionId: event.sessionId ?? "unknown",
            source: event.source ?? "unknown",
            project: event.cwd,
            model: event.model,
            input: input, output: output,
            cacheRead: event.cacheReadInputTokens ?? 0,
            cacheCreation: event.cacheCreationInputTokens ?? 0
        )
    }

    // MARK: - Codex (cumulative deltas)

    /// Codex reports cumulative running totals in each token_count event.
    /// e.g. first event: input=11k, second: input=25k (not 14k new).
    /// We track the last seen totals per session and insert only the delta.
    private func recordCodexCumulative(event: AgentEvent) {
        let sessionId = event.sessionId ?? "unknown"
        let currentInput = event.inputTokens ?? 0
        let currentOutput = event.outputTokens ?? 0
        guard currentInput + currentOutput > 0 else { return }

        let last = lastCumulativeTokens[sessionId] ?? storedCodexTotals(sessionId: sessionId)
        let deltaInput = max(0, currentInput - last.input)
        let deltaOutput = max(0, currentOutput - last.output)
        lastCumulativeTokens[sessionId] = (input: currentInput, output: currentOutput)

        guard deltaInput + deltaOutput > 0 else { return }
        insert(
            sessionId: sessionId,
            source: "codex",
            project: event.cwd,
            model: event.model,
            input: deltaInput, output: deltaOutput,
            cacheRead: 0, cacheCreation: 0
        )
    }

    /// What the rows of a Codex session add up to: the baseline the next
    /// cumulative total is compared with.
    private func storedCodexTotals(sessionId: String) -> (input: Int, output: Int) {
        do {
            return try dbQueue.read { db in
                let row = try Row.fetchOne(db, sql: """
                    SELECT COALESCE(SUM(input_tokens), 0) AS input, COALESCE(SUM(output_tokens), 0) AS output
                    FROM token_events WHERE session_id = ? AND source = 'codex'
                """, arguments: [sessionId])
                return (input: row?["input"] ?? 0, output: row?["output"] ?? 0)
            }
        } catch {
            print("[TokenLedger] storedCodexTotals failed: \(error)")
            return (input: 0, output: 0)
        }
    }

    // MARK: - Claude Code (transcript parsing)

    /// Reads new lines from a Claude Code transcript JSONL since last check and
    /// records one row per assistant turn. Safe to call from BOTH the Stop hook
    /// and `ClaudeSessionMonitor` transcript delivery: the persisted per-session byte
    /// offset makes it idempotent, so whichever trigger fires first advances
    /// the offset and the other becomes a no-op. This closes the
    /// "tokens lost when Stop never fires" hole while never double-counting.
    ///
    /// A half-written final line (no trailing newline) is held back rather than
    /// parsed, and the offset is only advanced past complete lines, so a poll
    /// notification landing mid-write does not skip or corrupt a turn.
    ///
    /// `path` can come from a hook payload, so it is only read when it is a
    /// regular file under an agent transcript folder (`allowedRoots`).
    func recordTranscript(
        path: String,
        sessionId: String,
        cwd: String?,
        fallbackModel: String?,
        allowedRoots: [String] = AgentFileAccess.tokenTranscriptRoots
    ) {
        let fileOffset = sessionFileOffsets[sessionId] ?? 0

        guard let fileHandle = AgentFileAccess.openTrusted(path: path, allowedRoots: allowedRoots) else {
            return
        }
        defer { fileHandle.closeFile() }

        fileHandle.seek(toFileOffset: fileOffset)
        let data = fileHandle.availableData
        guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }

        // Only consume up to the last newline; hold any partial trailing line
        // for the next read by advancing the offset to the start of that line.
        guard let lastNewline = text.range(of: "\n", options: .backwards) else {
            // No complete line yet - leave the offset untouched.
            return
        }
        let completeText = String(text[..<lastNewline.upperBound])
        let consumedBytes = UInt64(completeText.utf8.count)

        // Insert all token rows BEFORE advancing the persisted offset. If the
        // process crashes (or a concurrent poll re-enters) between reading and
        // committing, the offset is unchanged, so the next read re-processes
        // the same complete lines rather than skipping them - tokens are never
        // silently lost. (Re-processing can double-count only across an
        // uncommitted crash window; correctness here favors not losing tokens.)
        for line in completeText.components(separatedBy: "\n") where !line.isEmpty {
            guard let turn = ClaudeTranscriptMapper.assistantTurn(from: line), turn.hasTokens else {
                continue
            }
            if let messageId = turn.messageId {
                var recent = countedMessageIds[sessionId] ?? []
                guard !recent.contains(messageId) else { continue }
                recent.append(messageId)
                countedMessageIds[sessionId] = Array(recent.suffix(16))
            }
            insert(
                sessionId: sessionId,
                source: "claude_code",
                project: cwd ?? turn.cwd,
                model: turn.model ?? fallbackModel,
                input: turn.inputTokens, output: turn.outputTokens,
                cacheRead: turn.cacheReadTokens, cacheCreation: turn.cacheCreationTokens
            )
        }

        let newOffset = fileOffset + consumedBytes
        sessionFileOffsets[sessionId] = newOffset
        saveFileOffset(key: sessionId, offset: newOffset)
    }

    // MARK: - Insert

    private func insert(sessionId: String, source: String, project: String?, model: String?,
                        input: Int, output: Int, cacheRead: Int, cacheCreation: Int) {
        let timestamp = Date().timeIntervalSince1970
        let startOfDay = Calendar.current.startOfDay(for: Date()).timeIntervalSince1970
        do {
            try dbQueue.write { db in
                try db.execute(sql: """
                    INSERT INTO token_events (session_id, source, project, model, input_tokens, output_tokens,
                                              cache_read_tokens, cache_creation_tokens, timestamp)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                """, arguments: [
                    sessionId, source, project, model,
                    input, output, cacheRead, cacheCreation,
                    timestamp
                ])
                try Self.applyTotalsDelta(
                    db,
                    input: input,
                    output: output,
                    timestamp: timestamp,
                    startOfDay: startOfDay
                )
            }
            if todayStart != startOfDay {
                todayStart = startOfDay
                todayTokens = 0
            }
            lifetimeTokens += input + output
            if timestamp >= startOfDay {
                todayTokens += input + output
            }
        } catch {
            print("[TokenLedger] insert failed: \(error)")
        }
    }

    // MARK: - File offset persistence

    private func loadFileOffsets() {
        do {
            sessionFileOffsets = try dbQueue.read { db in
                var map: [String: UInt64] = [:]
                let rows = try Row.fetchAll(db, sql: "SELECT key, offset FROM file_offsets")
                for row in rows {
                    let key: String = row["key"]
                    let offset: Int64 = row["offset"]
                    map[key] = UInt64(offset)
                }
                return map
            }
        } catch {
            print("[TokenLedger] loadFileOffsets failed: \(error)")
        }
    }

    private func saveFileOffset(key: String, offset: UInt64) {
        do {
            try dbQueue.write { db in
                try db.execute(sql: """
                    INSERT INTO file_offsets (key, offset) VALUES (?, ?)
                    ON CONFLICT(key) DO UPDATE SET offset = excluded.offset
                """, arguments: [key, Int64(offset)])
            }
        } catch {
            print("[TokenLedger] saveFileOffset failed: \(error)")
        }
    }

    // MARK: - Queries

    func refreshTotals() {
        let startOfDay = Calendar.current.startOfDay(for: Date()).timeIntervalSince1970
        do {
            if let totals = try loadStoredTotals(startOfDay: startOfDay) {
                apply(totals: totals)
                if !totals.initialized || totals.todayStart != startOfDay {
                    scheduleTotalsBackfill(startOfDay: startOfDay)
                }
            } else {
                apply(totals: TokenTotals.empty(startOfDay: startOfDay))
                scheduleTotalsBackfill(startOfDay: startOfDay)
            }
        } catch {
            print("[TokenLedger] refreshTotals failed: \(error)")
        }
    }

    func tokensForSession(_ sessionId: String) -> Int {
        do {
            return try dbQueue.read { db in
                try Int.fetchOne(
                    db, sql: """
                        SELECT COALESCE(SUM(input_tokens + output_tokens), 0) FROM token_events
                        WHERE session_id = ?
                    """, arguments: [sessionId]
                ) ?? 0
            }
        } catch {
            return 0
        }
    }

    // MARK: - Totals cache

    private struct TokenTotals {
        let lifetimeTokens: Int
        let todayStart: TimeInterval
        let todayTokens: Int
        let initialized: Bool

        static func empty(startOfDay: TimeInterval) -> TokenTotals {
            TokenTotals(
                lifetimeTokens: 0,
                todayStart: startOfDay,
                todayTokens: 0,
                initialized: false
            )
        }
    }

    private func loadStoredTotals(startOfDay: TimeInterval) throws -> TokenTotals? {
        try dbQueue.read { db in
            guard let row = try Row.fetchOne(
                db,
                sql: """
                    SELECT lifetime_tokens, today_start, today_tokens, initialized
                    FROM token_totals
                    WHERE key = ?
                """,
                arguments: [Self.totalsKey]
            ) else {
                return nil
            }

            let storedTodayStart: TimeInterval = row["today_start"]
            return TokenTotals(
                lifetimeTokens: row["lifetime_tokens"],
                todayStart: storedTodayStart,
                todayTokens: storedTodayStart == startOfDay ? row["today_tokens"] : 0,
                initialized: (row["initialized"] as Int) != 0
            )
        }
    }

    private func apply(totals: TokenTotals) {
        todayStart = totals.todayStart
        lifetimeTokens = totals.lifetimeTokens
        todayTokens = totals.todayTokens
    }

    private func scheduleTotalsBackfill(startOfDay: TimeInterval) {
        guard !totalsBackfillScheduled else { return }
        totalsBackfillScheduled = true

        let dbQueue = dbQueue
        let generation = totalsBackfillGeneration
        totalsBackfillQueue.async { [weak self] in
            do {
                let totals = try dbQueue.write { db in
                    let lifetimeTokens = try Int.fetchOne(
                        db, sql: "SELECT COALESCE(SUM(input_tokens + output_tokens), 0) FROM token_events"
                    ) ?? 0
                    let lifetimeInputTokens = try Int.fetchOne(
                        db, sql: "SELECT COALESCE(SUM(input_tokens), 0) FROM token_events"
                    ) ?? 0
                    let lifetimeOutputTokens = try Int.fetchOne(
                        db, sql: "SELECT COALESCE(SUM(output_tokens), 0) FROM token_events"
                    ) ?? 0
                    let todayTokens = try Int.fetchOne(
                        db, sql: """
                            SELECT COALESCE(SUM(input_tokens + output_tokens), 0) FROM token_events
                            WHERE timestamp >= ?
                        """, arguments: [startOfDay]
                    ) ?? 0

                    try db.execute(sql: """
                        INSERT INTO token_totals (
                            key, lifetime_tokens, lifetime_input_tokens, lifetime_output_tokens,
                            today_start, today_tokens, initialized
                        ) VALUES (?, ?, ?, ?, ?, ?, 1)
                        ON CONFLICT(key) DO UPDATE SET
                            lifetime_tokens = excluded.lifetime_tokens,
                            lifetime_input_tokens = excluded.lifetime_input_tokens,
                            lifetime_output_tokens = excluded.lifetime_output_tokens,
                            today_start = excluded.today_start,
                            today_tokens = excluded.today_tokens,
                            initialized = 1
                    """, arguments: [
                        Self.totalsKey,
                        lifetimeTokens,
                        lifetimeInputTokens,
                        lifetimeOutputTokens,
                        startOfDay,
                        todayTokens
                    ])

                    return TokenTotals(
                        lifetimeTokens: lifetimeTokens,
                        todayStart: startOfDay,
                        todayTokens: todayTokens,
                        initialized: true
                    )
                }

                DispatchQueue.main.async { [weak self] in
                    guard let self, self.totalsBackfillGeneration == generation else { return }
                    self.totalsBackfillScheduled = false
                    self.apply(totals: totals)
                }
            } catch {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.totalsBackfillGeneration == generation else { return }
                    self.totalsBackfillScheduled = false
                }
                print("[TokenLedger] totals backfill failed: \(error)")
            }
        }
    }

    private static func applyTotalsDelta(
        _ db: Database,
        input: Int,
        output: Int,
        timestamp: TimeInterval,
        startOfDay: TimeInterval
    ) throws {
        let delta = input + output
        let todayDelta = timestamp >= startOfDay ? delta : 0
        try db.execute(sql: """
            INSERT INTO token_totals (
                key, lifetime_tokens, lifetime_input_tokens, lifetime_output_tokens,
                today_start, today_tokens, initialized
            ) VALUES (?, ?, ?, ?, ?, ?, 0)
            ON CONFLICT(key) DO UPDATE SET
                lifetime_tokens = token_totals.lifetime_tokens + excluded.lifetime_tokens,
                lifetime_input_tokens = token_totals.lifetime_input_tokens + excluded.lifetime_input_tokens,
                lifetime_output_tokens = token_totals.lifetime_output_tokens + excluded.lifetime_output_tokens,
                today_start = excluded.today_start,
                today_tokens = CASE
                    WHEN token_totals.today_start = excluded.today_start
                    THEN token_totals.today_tokens + excluded.today_tokens
                    ELSE excluded.today_tokens
                END
        """, arguments: [
            totalsKey,
            delta,
            input,
            output,
            startOfDay,
            todayDelta
        ])
    }
}
