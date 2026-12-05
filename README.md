<p align="center">
  <img src="Sources/Resources/Images/app-icon.png" width="128" />
</p>

<h1 align="center">Masko Agent</h1>

<p align="center">
  A mascot on your Mac that your AI agent installs, drives and changes for you.
</p>

<p align="center">
  <img src="https://img.shields.io/badge/status-early%20access-f95d02?style=flat-square" alt="Early access" />
  <img src="https://img.shields.io/badge/macOS-14.0%2B-black?style=flat-square&logo=apple" alt="macOS 14+" />
  <img src="https://img.shields.io/badge/license-MIT-blue?style=flat-square" alt="License" />
</p>

---

Masko Agent is a small macOS app with no window: a mascot on your desktop
that reacts to what your AI coding agents do, a menu bar icon, and a quick
actions dial when you right-click the mascot. It is a separate app from
Masko for Mac, and both can be installed on the same Mac.

## Install it by asking your agent

Ask Claude Code, Codex, Cursor or another agent:

> Install Masko Agent: `curl -fsSL https://masko.ai/agent/install | bash`

Or run that command in Terminal yourself, or download the app from
[masko.ai/agent](https://masko.ai/agent). The script downloads the signed
app from masko.ai, checks its size and that Masko's Apple team signed it,
copies it to Applications without asking for a password, and opens it.

Ko (the first mascot) lands on your desktop and shows you around its menu.
There is no account to create.

## Connected agents

Masko Agent connects to each agent through its own hooks or plugin, and the
mascot reacts to sessions, tool calls, permission requests and questions:

| Agent | How it connects |
|---|---|
| Claude Code | Hooks in `~/.claude/settings.json` |
| Codex | Hooks in `~/.codex/hooks.json` |
| Cursor | Hooks in `~/.cursor/hooks.json` |
| Kimi Code | Hooks in `~/.kimi-code/config.toml` |
| Grok Build | `~/.grok/hooks/masko-agent.json` plus leader mode |
| Hermes | The `masko-agent` plugin in `~/.hermes/plugins` |
| OpenCode | The `masko-agent.js` plugin in OpenCode's plugins folder |

Every hook runs `~/.masko-agent/hooks/hook-sender`, which talks to the app on
`127.0.0.1` with a local key. Masko Agent only adds, repairs and removes its
own entries, so Masko for Mac's hooks and anything else in those files stay
as they are.

## The local Masko MCP

Masko Agent serves a local MCP to the agents on your Mac. Through it an agent
can check the app's status and run diagnostics, add a mascot by its release
link, make the mascot say something, and ask you a question and wait for the
answer.

Each connected agent gets an MCP server named `masko-agent` that runs
`~/.masko-agent/bin/masko-agent-mcp`. That bridge reads stdin, forwards each
JSON-RPC message to the app's `POST /mcp` with the local key, and writes the
reply to stdout. Tools: `read_guide`, `get_status`, `get_diagnostics`,
`list_mascots`, `use_mascot`, `remove_mascot`, `add_mascot`, `show_mascot`,
`hide_mascot`, `say`, `ask`, `play`, `move_to`, `find_on_screen`,
`debug_motion`, `pair_remote_agent`, `list_remote_agents`, `unpair_remote_agent`,
`list_agents`, `connect_agent` and `disconnect_agent`.
`add_mascot` takes a public canvas link, a private app link with its
`?key=masko_app_…`, or a bare public canvas id.

New mascots and animations are made with Masko's cloud MCP at
[mcp.masko.ai](https://mcp.masko.ai) (`create_mascot`, `create_canvas`,
`generate_canvas`, `release_canvas`). The agent then adds the result to Masko
Agent by its release link.

## One animation per MCP

Your mascot can play its own animation while an agent runs a tool, so you see at a glance which tool or MCP server is in use: one move for Linear, another for GitHub, another for a deploy.

Masko Agent never picks an animation itself. While a tool runs, it turns on the most precise input your mascot's canvas has for it, and only that one:

1. `action::tool:<server>.<tool>` for one tool of an MCP server, for example `action::tool:linear.create_issue`.
2. `action::tool:<server>` for any tool of that server, for example `action::tool:linear`.
3. `action::tool:<tool>` for a built-in tool, for example `action::tool:bash`.

A tool without an animation keeps the mascot working. A permission or a question still wins over a tool animation.

To add one, connect the [Masko MCP server](https://masko.ai/docs/mcp) to your agent and ask:

```text
Give my mascot its own animation for the Linear MCP: one pose that plays
while any Linear tool runs. Read the tools guide of Masko Agent first.
Tell me the cost, then release it and add it to Masko Agent here.
```

It costs one pose and its moves, and nothing else in your mascot changes. Your agent finds the details in Masko Agent's `tools` guide (`read_guide`), and `get_status` lists the tool animations your mascot already has. Ko is Masko's own mascot, so tool animations go on a mascot you made: see [Make your own mascot for Masko Agent](https://masko.ai/docs/tutorials/masko-agent-mascot). Every input is on [Masko Agent canvas](https://masko.ai/docs/ai-agents/masko-agent-canvas).

## Where it keeps things

| What | Where |
|---|---|
| Port, local key, hooks, hook logs | `~/.masko-agent/` |
| Mascots and app data | `~/Library/Application Support/masko-agent/` |
| Downloaded clips | `~/Library/Caches/masko-agent/` |
| Settings | `com.masko.agent` |

The local server starts on port 46832 and moves to the next free port when
that one is taken. Updates come through Sparkle from
`https://masko.ai/api/agent/appcast`.

## What it sends

Masko Agent needs no account, and the prompts, files and code of the agents
on your Mac stay on your Mac. At its first launch it asks masko.ai for a free
install token (with the app and macOS versions) and keeps it in
`~/.masko-agent/install-token`. Then:

- **masko.ai.** A check-in (the app version) at launch and once a day, or
  every minute while an agent on another computer is paired or a pairing
  code is out, and mascot downloads. masko.ai counts installs, downloads and
  paired agents on its side.
- **Agents on other computers.** When you pair one (for example Hermes on a
  server), what its mascot needs goes through masko.ai: your prompts to it,
  its replies, its folder, its tools with their inputs and results
  (shortened), its questions and approvals, and your answers. masko.ai deletes
  each message about a day after it was sent. `unpair_remote_agent`
  cuts an agent off.
- **Anonymous usage analytics** (PostHog): a random device id, the app and
  macOS versions, language and region, processor type, which mascot is on the
  desk and for how long, mascots added and removed, which agents are connected
  and which kinds of agent events arrive, the names of tools you are asked to
  approve and how long you took, what you do with the mascot and its menu,
  updates, and errors. Home folder paths are removed from all of it. Never
  what an agent writes, reads or runs, your email or your name. Turn it off
  with **Share anonymous usage** in the menu bar, or start the app from
  Terminal with `MASKO_AGENT_ANALYTICS=0`.
- **Debug reports**, only when you send one: the app's checks, Masko's own
  hooks and log lines, the names of other hook programs, and your mascots,
  with your home folder replaced by `~`.

## Build from source

```bash
git clone https://github.com/masko-ai/masko-agent.git
cd masko-agent
swift build
swift test
scripts/run-local-app.sh
```

`swift test` skips the property and invariant suites (`Tests/PropertyTests`,
`Tests/InvariantTests`), which start real servers and processes.
`SLOW_PROPERTIES=1 swift test` runs them too, at full size, as CI does.

`scripts/run-local-app.sh` builds and launches the dev identity, "Masko Agent
Dev" (`com.masko.agent.dev`, URL scheme `masko-agent-dev`). It talks to
`http://localhost:3000` unless `MASKO_AGENT_BASE_URL` says otherwise.

### Project structure

```
Sources/
├── App/          # App entry point and lifecycle
├── Adapters/     # Per-agent plugins and transports (Codex, Hermes, OpenCode)
├── Connectors/   # Agent sources feeding the event bus
├── EventBus/     # Local HTTP routes and the local key
├── HookSender/   # The hook-sender binary agents run
├── MCPBridge/    # masko-agent-mcp, the stdio bridge to the local MCP
├── MCPBridgeCore/ # Its framing and config reading, tested
├── Services/     # Local server, hook installers, mascot delivery, analytics
├── Stores/       # Observable state (mascots, sessions, notifications)
├── Views/        # Overlay, quick actions dial, menu bar
└── Resources/    # Fonts, images, IDE extensions, Hermes and OpenCode plugins
scripts/          # Local run, release and diagnostics scripts
extensions/       # VS Code and JetBrains terminal focus extensions
```

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). New integrations with coding agents are especially welcome.

## License

[MIT License](LICENSE). Copyright (c) 2026 Masko.

---

> **Note:** This project has no cryptocurrency or token associated with it. Any coin using the Masko or Clippy name is not affiliated with us.
