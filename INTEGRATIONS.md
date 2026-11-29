# AI Tool Integrations

> Status ledger for AI coding tool integrations in Masko Desktop. Update the
> status table and append a changelog entry in every PR that touches an
> integration. For connector, system app, and runtime architecture, see
> `../masko-core/documentation/desktop/apps.md`.

## Status Overview

| Tool | Status | Notifications | Permission Answering | IPC Mechanism | Config Path | Since | Notes |
|------|--------|--------------|---------------------|---------------|-------------|-------|-------|
| Claude Code | ✅ Full | ✅ | ✅ | HTTP hooks via `hook-sender` | `~/.claude/settings.json` | 2026-03-01 | Tested with 2.1.227 |
| Codex | ⚠️ Partial | ✅ | ⚠️ Terminal handoff | HTTP hooks plus JSONL fallback | `~/.codex/hooks.json` | 2026-03-20 | Tested with 0.147.0 |
| Kimi Code | ⚠️ Partial | ✅ | ⚠️ Native terminal | HTTP hooks via `hook-sender` | `~/.kimi-code/config.toml` | 2026-08 | Tested with 0.36.1 |
| Grok Build | ✅ Full | ✅ | ✅ | Hooks plus shared-leader ACP | `~/.grok/hooks/masko-agent.json` | 2026-08 | Tested with 1.0.4 |
| OpenCode | ✅ Full | ✅ | ✅ on tested version | Global JavaScript plugin plus authenticated HTTP bridge | `~/.config/opencode/plugins/masko-agent.js` | 2026-08 | Tested with 1.18.18; `--pure` disables plugins |
| Cursor | ⚠️ Partial | ✅ | ⚠️ Native prompt handoff | HTTP hooks via `hook-sender` | `~/.cursor/hooks.json` | 2026-04 | Tested with 3.16.17 |
| Hermes | ⚠️ Partial | ✅ | ⚠️ Questions direct; approvals native | Observer hooks plus blocking clarify middleware | `~/.hermes/plugins/masko/` | 2026 | Tested with 0.17.0 |
| Amp (Sourcegraph) | 📋 Planned (Partial→Full) | ✅ | ⚠️ | Delegate-based permission system | — | — | Plugin API experimental/WIP |
| Mistral Vibe Code | 📋 Planned (Full candidate) | ✅ | ⚠️ ACP validation needed | Hooks + ACP (`vibe-acp`) | `~/.vibe/` | TBD | Best next candidate; validate questions, permissions, and plans over ACP |
| Gemini CLI | 📋 Planned (Partial) | ✅ | ⚠️ Research needed | Structured command hooks | `~/.gemini/` | TBD | Permission notifications are observational; test whether another surface can support direct replies |
| Qwen Code | 📋 Planned (Full candidate) | ✅ | ⚠️ ACP validation needed | Hooks + ACP (`qwen-code --acp`) | `~/.qwen/` | TBD | Hook model resembles Gemini; ACP may provide direct interactions |
| Goose | 📋 Planned (Full candidate) | ✅ | ⚠️ ACP validation needed | ACP | `~/.config/goose/` | TBD | Provider-neutral agent; validate permission semantics and session lifecycle |
| Windsurf | 📋 Planned (Partial) | ✅ | ❌ | Cascade Hooks (launched Nov 2025), no response channel | — | — | No response channel back to process |
| Continue.dev | 📋 Planned (Partial) | ✅ | ❌ | CLI rich hooks since 2026-03-04 | — | — | IDE extensions (VS Code/JetBrains) not possible; CLI only |
| Cline | 📋 Planned (Partial) | ⚠️ | ❌ | VS Code extension | — | — | Limited external surface |
| Aider | 🔵 Low Priority | ⚠️ | ❌ | `--notifications-command` on turn complete only | — | — | No hook system; ~15% of Claude Code depth |
| Amazon Q Developer | ⛔ Skipped | — | — | — | — | — | Project frozen since 2025-12-08 |

**Legend:** ✅ Supported · ⚠️ Limited/Partial · ❌ Not possible (yet) · 📋 Planned · 🔵 Low priority · ⛔ Skipped

---

## Next Integration Backlog

Implement these later, in priority order:

- [ ] **Mistral Vibe Code**: install the current CLI, record the tested version,
  capture hook fixtures, validate `vibe-acp` session loading, and test questions,
  permissions, plan review, interruption, and resume end to end.
- [ ] **Gemini CLI**: capture the current hook schema, validate lifecycle and
  tool events, then determine whether permissions can be answered directly or
  must use the existing terminal-handoff pattern.
- [ ] **Qwen Code**: validate hooks plus `qwen-code --acp`, deduplicate any
  overlapping event paths, and test direct overlay responses.
- [ ] **Goose**: validate the ACP registry entry and local CLI, then test
  provider-neutral sessions, tool approvals, questions, interruption, and
  cleanup.

Definition of done for every integration:

- [ ] Add a reversible installer that preserves user configuration.
- [ ] Add the connector, system app, onboarding entry, official logo, health
  probe, Connection Doctor checks, and session reconciliation.
- [ ] Track the exact tested CLI version in code and this ledger, and request a
  compatibility review when the installed version changes.
- [ ] Add protocol fixtures and focused tests for lifecycle, tools,
  permissions, questions, plans, interruption, and malformed payloads.
- [ ] Run a real terminal-driven E2E pass for allow, deny, question, plan,
  Escape or interruption, process exit, session cleanup, and clean logs.

---

## Tool Details

### Claude Code
- **Status**: Full
- **Notifications**: ✅
- **Permission Answering**: ✅ (inline — Masko responds directly to the held HTTP connection)
- **IPC Mechanism**: HTTP hooks — compiled `hook-sender` Swift binary (with bash fallback) POSTs JSON to `http://localhost:{port}/hook`. PermissionRequest events hold the TCP connection open (curl `--max-time 120`) until Masko sends a decision response.
- **Config Path**: `~/.claude/settings.json` (hooks block, managed by `HookInstaller`)
- **Hook Events**: `SessionStart`, `SessionEnd`, `UserPromptSubmit`, `PreToolUse`, `PostToolUse`, `PostToolUseFailure`, `Stop`, `StopFailure`, `Notification`, `PermissionRequest`, `SubagentStart`, `SubagentStop`, `PreCompact`, `PostCompact`, `TaskCompleted`, `ConfigChange`, `TeammateIdle`
- **Blockers**: None
- **Relevant Links**: [Claude Code hooks docs](https://docs.anthropic.com/claude-code/hooks)

---

### Codex
- **Status**: Partial (notifications + terminal handoff for permissions)
- **Notifications**: ✅
- **Permission Answering**: ⚠️ Terminal handoff — Masko surfaces the permission card, releases the held hook so Codex can show its native terminal prompt, and focuses the terminal for the user. It does not send background allow/deny decision envelopes.
- **IPC Mechanism**: Primary path is HTTP hooks through `hook-sender --source codex-cli`, installed in `~/.codex/hooks.json`. `CodexSessionMonitor` still tails JSONL session files under `~/.codex/sessions/` as a fallback for older Codex versions and dedupes records already served by hooks.
- **Config Path**: `~/.codex/hooks.json` for hooks; `~/.codex/sessions/` is read-only fallback input.
- **Hook Events**: `SessionStart`, `SessionEnd`, `UserPromptSubmit`, `PreToolUse`, `PermissionRequest`, `PostToolUse`, `PreCompact`, `PostCompact`, `SubagentStart`, `SubagentStop`, `Stop`
- **Blockers**: Background replies into an already-running Codex TUI session are not supported. Permission decisions are intentionally routed through Codex's native prompt.
- **Relevant Links**: `docs/codex-parity.md`

---

### Cursor
- **Status**: Partial (hook lifecycle and response notifications)
- **Notifications**: ✅
- **Permission Answering**: ❌ Cursor Desktop hooks do not expose a held permission or question response channel.
- **IPC Mechanism**: HTTP hooks through `hook-sender --source cursor`.
- **Config Path**: `~/.cursor/hooks.json`
- **Hook Events**: `sessionStart`, `sessionEnd`, `beforeSubmitPrompt`, `preToolUse`, `postToolUse`, `afterShellExecution`, `afterMCPExecution`, `afterFileEdit`, `afterAgentResponse`, `subagentStart`, `subagentStop`, `postToolUseFailure`, `preCompact`, `stop`
- **Blockers**: Cursor Desktop's internal `ask_question` card does not emit a question hook or appear in the official transcript while it is pending. Cursor CLI ACP exposes answerable `cursor/ask_question`, `cursor/create_plan`, and permission requests, but only for sessions controlled by that ACP client; it cannot intercept an already-running Cursor Desktop interaction.
- **Relevant Links**: [Cursor hooks](https://cursor.com/docs/hooks), [Cursor CLI ACP](https://cursor.com/docs/cli/acp)

---

### Hermes
- **Status**: Partial (events plus direct clarify questions)
- **Notifications**: ✅
- **Permission Answering**: ⚠️ `clarify` questions are answered directly in Masko. Dangerous-command approvals remain on Hermes' native security surface.
- **IPC Mechanism**: Observer hooks post normalized events to `POST /v1/hermes/events`. Hermes' official `tool_execution` middleware holds `clarify` on `POST /v1/hermes/interactions` until Masko returns the answer. If Masko is unavailable or the request is dismissed, the middleware calls through to Hermes' native question UI.
- **Config Path**: `~/.hermes/plugins/masko/`, enabled through `~/.hermes/config.yaml`
- **Hook Events**: Session lifecycle, LLM calls, tool calls, API requests, approval requests, errors, and subagent events supported by Hermes observer v1.
- **Blockers**: Approval hooks are observer-only. Answering approvals outside Hermes would require a supported decision callback or gateway fan-out upstream; Masko does not use Hermes' private approval queue.
- **Relevant Links**: Bundled Hermes observer documentation from the tested local installation.

---

### Amp (Sourcegraph)
- **Status**: Planned (Partial → Full)
- **Notifications**: ✅ (planned)
- **Permission Answering**: ⚠️ (delegate-based permission system is stable; Plugin API is experimental/WIP)
- **IPC Mechanism**: Delegate-based permission system
- **Config Path**: TBD
- **Hook Events**: TBD
- **Blockers**: Plugin API still experimental upstream
- **Relevant Links**: —

---

### Mistral Vibe Code
- **Status**: Planned (Full candidate)
- **Notifications**: ✅ (planned through hooks)
- **Permission Answering**: ⚠️ Validate over ACP before committing to direct overlay responses
- **IPC Mechanism**: Command hooks plus the `vibe-acp` Agent Client Protocol entry point
- **Config Path**: `~/.vibe/`
- **Hook Events**: Capture fixtures from the installed version before implementation
- **Blockers**: Confirm the exact ACP request and response shapes for questions, permissions, and plan review
- **Relevant Links**: [Vibe Code surfaces and ACP](https://docs.mistral.ai/vibe/code/choose-cli-vscode-web-sessions), [Vibe Code hooks](https://docs.mistral.ai/vibe/code/cli/hooks)

---

### Gemini CLI
- **Status**: Planned (Partial)
- **Notifications**: ✅ (planned through structured command hooks)
- **Permission Answering**: ⚠️ Research needed; permission notifications are observational
- **IPC Mechanism**: JSON command hooks over stdin and stdout
- **Config Path**: `~/.gemini/`
- **Hook Events**: Capture fixtures from the installed version before implementation
- **Blockers**: Determine whether a supported surface can replace the native permission prompt; otherwise use terminal handoff
- **Relevant Links**: [Gemini CLI hooks reference](https://geminicli.com/docs/hooks/reference/)

---

### OpenCode
- **Status**: Full on the tested OpenCode version
- **Notifications**: ✅
- **Permission Answering**: ✅ Questions and permissions are answered directly from the Masko overlay on OpenCode 1.18.18. Other versions retain the native OpenCode prompt until reviewed.
- **IPC Mechanism**: A dependency-free global JavaScript plugin posts authenticated events to `POST /v1/opencode/events` and holds questions or permissions on `POST /v1/opencode/interactions`. The tested compatibility adapter replies through the client injected into the plugin process.
- **Config Path**: `~/.config/opencode/plugins/masko-agent.js`
- **Hook Events**: Session creation, deletion, busy/idle and errors; chat messages; tool start/completion; questions; permissions; replies and rejection.
- **Blockers**: The direct reply surface in OpenCode 1.18.18 is internal rather than a stable public SDK contract, so a version change requires review. `opencode --pure` disables all external plugins and uses native prompts.
- **Relevant Links**: [OpenCode plugins](https://opencode.ai/docs/plugins/), [OpenCode permissions](https://opencode.ai/docs/permissions)

---

### Qwen Code
- **Status**: Planned (Full candidate)
- **Notifications**: ✅ (planned through hooks or ACP)
- **Permission Answering**: ⚠️ Validate over ACP
- **IPC Mechanism**: Command hooks plus `qwen-code --acp`
- **Config Path**: `~/.qwen/`
- **Hook Events**: Capture fixtures and choose one authoritative lifecycle path
- **Blockers**: Prove direct response semantics and prevent hook and ACP duplicates
- **Relevant Links**: [Qwen Code hooks](https://qwenlm.github.io/qwen-code-docs/en/users/features/hooks/), [Qwen Code ACP bridge](https://qwenlm.github.io/qwen-code-docs/en/design/channels/channels-design/)

---

### Goose
- **Status**: Planned (Full candidate)
- **Notifications**: ✅ (planned)
- **Permission Answering**: ⚠️ Validate over ACP
- **IPC Mechanism**: Agent Client Protocol
- **Config Path**: `~/.config/goose/`
- **Hook Events**: ACP lifecycle and tool updates, to be captured from the installed version
- **Blockers**: Confirm permission behavior across providers and session cleanup on interruption
- **Relevant Links**: [Using Goose in ACP clients](https://goose-docs.ai/docs/guides/acp-clients/)

---

### Windsurf
- **Status**: Planned (Partial)
- **Notifications**: ✅ (planned — Cascade Hooks launched Nov 2025)
- **Permission Answering**: ❌ — no response channel back to the Windsurf process
- **IPC Mechanism**: Cascade Hooks (launched Nov 2025)
- **Config Path**: TBD
- **Hook Events**: TBD
- **Blockers**: No response channel; permission answering not possible without upstream changes
- **Relevant Links**: —

---

### Continue.dev
- **Status**: Planned (Partial)
- **Notifications**: ✅ (CLI only — rich hooks since 2026-03-04)
- **Permission Answering**: ❌
- **IPC Mechanism**: CLI hooks (rich, since 2026-03-04)
- **Config Path**: TBD
- **Hook Events**: TBD
- **Blockers**: IDE extensions (VS Code / JetBrains) have no equivalent external hook surface — CLI integration only
- **Relevant Links**: —

---

### Cline
- **Status**: Planned (Partial)
- **Notifications**: ⚠️ (limited)
- **Permission Answering**: ❌
- **IPC Mechanism**: VS Code extension — limited external surface
- **Config Path**: TBD
- **Hook Events**: TBD
- **Blockers**: VS Code extension model severely limits external IPC options
- **Relevant Links**: —

---

### Aider
- **Status**: Low Priority
- **Notifications**: ⚠️ (`--notifications-command` fires only on turn complete)
- **Permission Answering**: ❌
- **IPC Mechanism**: `--notifications-command` flag (single callback, no hook system)
- **Config Path**: N/A
- **Hook Events**: Turn complete only
- **Blockers**: No hook system; ~15% of Claude Code integration depth achievable
- **Relevant Links**: —

---

### Amazon Q Developer
- **Status**: Skipped
- **Notifications**: —
- **Permission Answering**: —
- **IPC Mechanism**: —
- **Config Path**: —
- **Hook Events**: —
- **Blockers**: Project frozen since 2025-12-08 — not worth implementing
- **Relevant Links**: —

---

## Changelog

### 2026-08-18
- Added OpenCode lifecycle, tool, question, and permission support through a
  global plugin and authenticated local bridge, tested with OpenCode 1.18.18.

### 2026-08-16
- Audited Claude Code 2.1.227, Codex 0.147.0, Cursor 3.16.17, and Hermes 0.17.0 against current hook contracts.
- Added missing Codex session and subagent lifecycle hooks, plus missing Cursor subagent lifecycle hooks.
- Fixed Hermes token rotation and scalar tool-response decoding.
- Added direct Hermes `clarify` answers through official tool middleware, with
  heartbeat and interruption handling while Masko holds the question. Native
  Hermes questions remain the fallback, approvals remain native, and outdated
  Masko plugins now require repair before the integration reports ready.
- Removed the GitHub Copilot CLI product integration after production showed zero agent events in both the last 30 and 90 days. Stored sessions and notifications with a `copilot` source now load as unknown.

### 2026-04-07
- Extracted `AdapterRegistry.swift` and moved display metadata (`AgentDisplayInfo`) to individual adapters — [masko-ai/masko-desktop#1](https://github.com/masko-ai/masko-desktop/pull/1)
- Eliminated Codex special-casing from shared/UI code; split `CodexEventMapper` into focused types — [masko-ai/masko-desktop#2](https://github.com/masko-ai/masko-desktop/pull/2)

### 2026-04-17
- Codex PermissionRequest hooks landed upstream and Masko now installs Codex hooks in `~/.codex/hooks.json`. Permission prompts use terminal handoff rather than background allow/deny envelopes.

### 2026-03-20
- Added **Codex** support (partial): `CodexSessionMonitor` tails `~/.codex/sessions/` JSONL logs; `TerminalFallbackTransport` surfaces permission cards that redirect to the terminal. At the time this shipped, full hook support was still blocked upstream. (v0.12.0)

### 2026-03-17
- Added **Copilot CLI** adapter via plugin system (`CopilotCLIInstaller`). Events flow through the shared `LocalServer` with a bash translation script injecting `source: copilot` and remapping camelCase fields. (v0.10.0)

### 2026-03-01
- Added **Claude Code** as the first and reference integration. HTTP hook system with compiled `hook-sender` binary, blocking `PermissionRequest` transport, and full inline permission answering. (v1.0.0 / initial release)

---

## Breaking Change Playbook

When a tool releases a new version and the integration stops working, use the symptom table below to diagnose the problem and pick the right fix.

### Symptom → Cause → Action

| Symptom | Likely cause | Type | What to do |
|---------|-------------|------|------------|
| No events received at all | Config path changed | Type 1 | Update `HookInstaller` path, re-run install |
| Events arrive but are ignored | Event name renamed | Type 2 | Update event name constants in the connector |
| Events parsed but fields are nil/unknown | Payload format changed | Type 3 | Apply `Codable` struct + optional fields with defaults |
| Connector completely non-functional | IPC mechanism changed | Type 4 | Full connector rewrite required |

### The 4 Types of Breaking Changes

- **Type 1 — Config path change**: The tool moved or renamed its settings file. `HookInstaller` writes to the wrong location and hooks are never registered. Rare but easy to fix.
- **Type 2 — Event name rename**: The tool renamed a hook event (e.g. `PostToolUse` → `AfterToolUse`). Events arrive at `LocalServer` but no connector recognises them and they are silently dropped. Moderately common in tools still stabilising their hook API.
- **Type 3 — Payload format change**: The event still arrives with the same name, but one or more field names or types changed. `Codable` decoding produces `nil` for unknown fields. **Most common type** — expect this with almost every minor version bump in actively developed tools.
- **Type 4 — IPC mechanism change**: The tool switched from, say, HTTP hooks to stdin/stdout or a native extension API. The entire transport layer is obsolete. Very rare; has not happened to any integrated tool yet.

> **Do not add defensive coding patterns preemptively. Apply them only when a breaking change of Type 2 or 3 is confirmed. Document the fix in the changelog.**

---

## Minimum & Maximum Tested Versions

Tracks the version range Masko Desktop has been verified against. Update this table when you test against a new version or when a breaking change is resolved.

| Tool | Min Supported Version | Max Tested Version | Breaking Change Risk | Last Checked |
|------|-----------------------|--------------------|---------------------|--------------|
| Claude Code | — | 2.1.227 | Low | 2026-08-16 |
| Codex | — | 0.147.0 | Medium (hook + JSONL fallback paths both supported) | 2026-08-16 |
| Cursor | — | 3.16.17 | High (evolving fast) | 2026-08-16 |
| Hermes | — | 0.17.0 | Medium (observer plugin API) | 2026-08-16 |
| Kimi Code | — | 0.36.1 | Medium (hook schema) | 2026-08-16 |
| Grok Build | — | 1.0.4 | High (hooks plus ACP) | 2026-08-16 |
| OpenCode | — | 1.18.18 | High (internal direct-reply transport) | 2026-08-18 |
| Amp (Sourcegraph) | — | — | High (Plugin API experimental) | 2026-04-08 |
| Mistral (Le Chat / CLI) | — | — | Medium (hooks not stable) | 2026-04-08 |
| Gemini CLI | v0.36.0 | — | Medium | 2026-04-08 |
| Windsurf | — | — | High (Cascade Hooks still maturing) | 2026-04-08 |
| Continue.dev | — | — | Medium | 2026-04-08 |
| Cline | — | — | High (VS Code extension surface) | 2026-04-08 |
| Aider | — | — | Low | 2026-04-08 |

**Risk guide:** Low = hook API is stable and well-documented · Medium = hook API exists but may change · High = hook system is new, experimental, or actively evolving

---

## What to Check When a New Version Drops

Run through this checklist for any tool that publishes a new release:

- [ ] Check if the config file path still exists (catches Type 1)
- [ ] Check if hook event names still match — compare the tool's changelog or source against the connector's event name constants (catches Type 2)
- [ ] Check if payload field names still match — compare the tool's payload schema against the connector's `Codable` structs or field access (catches Type 3)
- [ ] Run a quick smoke test: install hooks, trigger an action in the tool, verify Masko receives and displays the event
- [ ] Update **Verified Against** and **Last Checked** in the status table above
- [ ] Add a changelog entry describing what changed and which type of breaking change it was (if any)
