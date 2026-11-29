# Masko Agent Hermes Plugin

This directory contains a Hermes plugin that forwards Hermes Agent telemetry
and blocking clarify questions into Masko Agent:

```text
Hermes observer hook -> http://127.0.0.1:<masko-port>/v1/hermes/events
Hermes clarify middleware -> http://127.0.0.1:<masko-port>/v1/hermes/interactions
```

Observer hooks report sessions, turns, tool calls, approvals, and subagents.
On Hermes 0.17.0 and later, the official tool middleware holds `clarify` calls
while Masko displays the question. If Masko is unavailable or the interaction
is dismissed, Hermes' native question UI takes over. Approval events remain
observer-only and dangerous-command decisions stay in Hermes.
The blocking wait reports activity to Hermes and closes the Masko interaction
when the Hermes turn is interrupted.

## Install

Copy `masko-agent/` into Hermes' user plugin directory, then enable it:

```sh
mkdir -p ~/.hermes/plugins
cp -R masko-agent ~/.hermes/plugins/masko-agent
hermes plugins enable masko-agent
```

Masko for Mac installs its own plugin named `masko`. The two are separate,
so both apps can be connected to Hermes on the same Mac.

Hermes user plugins are opt-in through `plugins.enabled`; installing the files
is not enough.

## Environment

For manual installs, set this before starting Hermes:

```sh
export MASKO_AGENT_API_TOKEN="$(cat ~/.masko-agent/http-api-token)"
```

When installed from Masko Agent, the plugin can also read the token from
`~/.masko-agent/http-api-token`, so exporting the environment variable is
optional.

Optional overrides:

```sh
export MASKO_AGENT_PORT=46832
export MASKO_AGENT_URL="http://127.0.0.1:46832"
export MASKO_AGENT_HERMES_INTERACTION_TIMEOUT=600
```

If `MASKO_AGENT_PORT` is not set, the plugin reads
`~/.masko-agent/port`. With neither, Masko Agent is not running and nothing is sent.
