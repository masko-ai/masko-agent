# Claude Code v2.1.114 fixture corpus

**Captured from** Claude Code **2.1.114** on macOS 14, April 2026.
**How** the debug build's explicitly enabled `TrafficCapture` (DEBUG-only, see
`Sources/Services/TrafficCapture.swift`) logs every `/hook` body to
`~/Library/Application Support/masko-desktop/traffic-YYYYMMDD.jsonl`
while the app is running. Individual events here are extracted from
that log and sanitized (absolute paths rewritten to
`/Users/test/projects/masko`).

All fixtures live inside this repo. Nothing in the test suite reads
from outside the working tree.

## Why version directories

Claude Code sometimes changes hook payload shapes between releases.
Keep one directory per Claude Code version we want to stay green
against:

```
Tests/Fixtures/claude-code/
├── v2.1.114/   # current Claude Code (Apr 2026 baseline)
├── v2.2.x/     # future version — add when a new shape appears
└── ...
```

When a new Claude Code version ships, capture fresh fixtures, drop
them in a new directory, and add `testReplay_v<N>_...` methods per
fixture. Old tests stay green so we know we still support old
installs.

## What's in here

| Fixture | Real? | Notes |
|---|---|---|
| `permission-ask.json` | ✓ | Real `AskUserQuestion` captured from a live Claude session (plan mode) |
| `pre-tool-use.json` | ✓ | Real PreToolUse for a Bash grep command |
| `stop.json` | ✓ | Real Stop event, assistant message trimmed |
| `session-start.json` | ✓ | Real SessionStart via compaction continuation (`source=compact`) |
| `notification-idle.json` | ✓ | Real "Claude is waiting for your input" |
| `task-completed.json` | ✓ | Real TaskCompleted from a TodoWrite subagent |
| `pre-compact.json` | ✓ | Real PreCompact before context compaction |
| `subagent-start.json` | ✓ | Real SubagentStart for a general-purpose agent |
| `permission-bash.json` | partial | Shape is real; we did not catch a live non-auto-approved Bash permission in this corpus |
| `permission-after-pretool.json` | partial | Paired with `pre-tool-use-correlate.json` for the correlation test |
| `pre-tool-use-correlate.json` | partial | Real shape, synthetic toolUseId so the correlation test has a deterministic pair |

"Real" = JSON fields and values captured verbatim from a live
hook-sender invocation. "Partial" = the shape matches Claude Code's
protocol but specific fields are synthetic because we did not catch
that exact event in the capture run.

## Capture a new fixture

The repo has built-in capture: run any debug build of masko-desktop
and every incoming hook body is logged to
`~/Library/Application Support/masko-desktop/traffic-YYYYMMDD.jsonl`.

```bash
# 1. Run a debug build (not release — release builds compile the
#    capture code to a no-op).
swift build --product masko
MASKO_TRAFFIC_CAPTURE=1 .build/debug/masko &

# 2. Trigger the event you want in Claude Code (permission prompt,
#    AskUserQuestion, stop, etc.).

# 3. Extract the raw body from the traffic log.
TODAY=$(date +%Y%m%d)
LOG=~/Library/Application\ Support/masko-desktop/traffic-$TODAY.jsonl
jq 'select(.dir == "in" and .body.hook_event_name == "PermissionRequest") | .body' "$LOG"

# 4. Sanitize paths:
#    /Users/<you>/...  →  /Users/test/...
#    transcript_path  →  /Users/test/.claude/projects/<slug>/<uuid>.jsonl
# 5. Save into Tests/Fixtures/claude-code/<VERSION>/<name>.json.
# 6. Add a testReplay_<VERSION>_<name> method in E2EReplayTests.swift.
```

## One-time bootstrap: non-auto-approved Bash permission

The corpus in this directory does not include a real `PermissionRequest`
body for a Bash tool call, because permission prompts only fire when
Claude Code is running in a mode that requires approval. To capture
one:

1. Switch Claude Code to a mode that prompts (not `auto`).
2. Ask Claude to run a shell command.
3. Before you click Allow or Deny, copy the raw JSON from the
   traffic log.
4. Drop it in as `permission-bash.json` (overwriting the partial
   fixture) and update the expected assertions in
   `testReplay_v2_1_114_PermissionBash*` tests accordingly.
