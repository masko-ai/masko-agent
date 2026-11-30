# Agent Instructions

This repository is the Masko Agent Swift/macOS app. It is a separate app
from Masko for Mac (`masko-desktop`) and must keep its own identity: bundle
id `com.masko.agent`, data in `~/.masko-agent` and `masko-agent` folders,
port 46832 and up, `MASKO_AGENT_*` variables. `Sources/Utilities/AppIdentity.swift`
lists them.

- Read `README.md` for the project structure, the connected agents and the
  local MCP, and `docs/` for implementation notes.
- Releases run with `scripts/release.sh` (never Masko for Mac's release
  targets in masko-core).
- Keep web application changes in `masko-core`.
- Use English for agent communication, commits, comments, and documentation.
- Never add `Co-Authored-By` to commits.
- Do not use em dashes in commits, comments, or GitHub issue responses.

Prefer the existing Swift architecture and tests.
