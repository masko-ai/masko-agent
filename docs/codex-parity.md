# Codex Parity Status

Codex hook support is documented in local source comments as landing through
openai/codex#17563. masko-desktop treats hooks as the primary ingestion path
and keeps JSONL tailing as a fallback for older or missed Codex events.

## Completed

- Codex `PermissionRequest` hooks are routed through the overlay as
  terminal-fallback interactions. The hook connection is held only until
  the user chooses to open/focus the terminal; Masko then replies with an
  empty HTTP 200 so Codex can render its native terminal approval prompt.
  The user answers in Codex, not through a background Masko decision
  envelope.
- Full hook registration in `~/.codex/hooks.json` for the current Codex hook
  set: `SessionStart`, `UserPromptSubmit`, `PreToolUse`,
  `PermissionRequest`, `PostToolUse`, and `Stop`. Codex invokes
  `hook-sender --source codex-cli`; the `--source` flag is injected into the
  payload and routed via `AgentEvent.assistantClientKind`.
- Hook/JSONL dedup uses tool-use keys, task keys, compact lifecycle session
  keys, and short-lived session hook activity with a 5-minute TTL. This
  prevents double-prompting while still allowing missed compact exits and
  interrupted stops to recover state.
- Question turns that Codex emits as plain commentary are surfaced as
  local `AskUserQuestion` prompts.
- Empty Codex agent messages are ignored so Masko does not create blank
  notifications.
- A turn that ends on a question (a hook `Stop` or log `task_complete` whose
  last message ends with `?`) is forwarded so the session goes idle, shows
  no completion toast, and presents the question as an `AskUserQuestion`
  card that opens Codex. The hook `Stop` and the log `Stop` of one turn open
  one card.
- `task_complete` is the only per-turn completion. `item_completed` is not
  mapped: Codex Desktop writes it for every turn item (reasoning, tool
  calls, messages).
- Custom tool calls read `input` payloads correctly, including escalated
  permission metadata.
- The JSONL mapper handles `request_permissions` as a `PermissionRequest` with
  permission suggestions.
- JSONL mapping covers compact events, review/config changes, web search calls,
  function calls, and question prompts from `request_user_input` and Codex
  Desktop's `request_user_input_async`. Both normalize to the
  `AskUserQuestion` shape (`title` becomes `question`, string options become
  `{label}`). An async question's `{"accepted":true}` output is a delivery
  receipt, not a tool result, so it does not close the card; the user's
  reply arrives as `UserPromptSubmit` (from hooks, or from the reply message
  in the session log) and closes it.
- Codex Desktop session-log replay fixtures live under
  `Tests/Fixtures/codex-desktop/v<version>/`.
- Tool failures are detected from exit metadata and output text even
  when `status` is missing.
- Tool outputs preserve the originating tool name across follow-up
  records.
- Codex approval prompts surface persistent approval suggestions from
  `prefix_rule`.
- Codex approval prompts show choices that match the current terminal UI:
  allow once and allow with persistent execpolicy amendment.
- Token usage notifications fall back to absolute totals when
  rate-limit percentages are absent.
- Transport capabilities are per-agent: Codex exposes only
  `.openTerminal` for permission prompts. It does not expose
  `.permissionResponse`, and Masko does not send Codex allow/deny
  decision envelopes in the background.

## Open follow-ups

- Background replies into an already-running Codex TUI session. Current
  behavior is terminal handoff: release the held hook with an empty 200,
  let Codex show its native prompt, and focus the terminal for the user.
- PermissionRequest semantics for decision envelopes, `updatedInput`,
  `updatedPermissions`, `interrupt`, and suggestions /
  `permission_suggestions`.
- Rich background decision-envelope support for Codex permission prompts, if
  Codex exposes a stable path for Masko to answer without terminal handoff.
- Versioned fixtures under `Tests/Fixtures/codex-cli/v<version>/` for the
  current hook set. Capture via `TrafficCapture` during a real Codex run, then
  add a replay test per event.
