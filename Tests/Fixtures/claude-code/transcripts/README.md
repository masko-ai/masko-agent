# Claude Code transcript fixtures

Captured, sanitized slices of real Claude Code transcript JSONL
(`~/.claude/projects/<encoded-cwd>/<sessionId>.jsonl`), used by
`ClaudeSessionMonitorReplayTests` to verify the transcript-truth pipeline
against the actual on-disk shape.

Sanitization: every free-text field (`content`, message text, file paths,
git branch, uuids) is stripped or replaced with `fixture-*` placeholders.
Only the structural fields the monitor and token ledger read are kept:
`type`, `message.role`, `message.model`, `message.stop_reason`,
`message.usage.{input,output,cache_read_input,cache_creation_input}_tokens`,
and `system`/`turn_duration` records.

Baseline: Claude Code **v2.1.x** (June 2026). When a new Claude Code version
changes the transcript shape, capture a new sanitized fixture here and add a
matching replay test so the drift is caught before users hit it.

## Files

- `session-with-turns.jsonl` - two `tool_use` records, an `end_turn` record,
  then a `turn_duration` record (a single prompt-less turn). Exercises: token
  accumulation, and that the turn-end Stop fires on `turn_duration` while
  `end_turn` does NOT close the turn.
