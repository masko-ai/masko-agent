# Masko Desktop docs

This folder is for implementation docs that belong with the Swift/macOS
repository. Parent-repo architecture and contract docs live in
`../../masko-core/documentation/desktop/`.

Use this split:

- `../../masko-core/documentation/desktop/` owns cross-repo architecture contracts,
  principles, connectors, current control flow, desktop apps, canvas runtime,
  the resolved input contract, the raw input library, debugging, and analytics.
- `docs/` owns Swift-repo implementation notes that should live with the app:
  integration status and current code anchors.

## Current docs

| Doc | Type | Status |
|---|---|---|
| `surface-architecture.md` | Current architecture | Arbitration, keyboard routing, and observability of the surfaces next to the mascot. |
| `codex-parity.md` | Integration status | Current Codex implementation notes and open follow-ups. |
| `mascot-player.md` | Current architecture | How the desk mascot runs on MaskoPlayer, and the hidden setting for the old engine. |
| `proposals/developer-timeline.md` | Implemented foundation / active proposal | One canonical local writer, direct surface and mascot migration, and remaining app, connector, Control, agent, and trace work. |
| `proposals/surface-contract-decisions.md` | Shipped decisions / active proposal | Current 1.0 surface semantics and the remaining return-value, modal-exit, compatibility, and cross-repo fixture decisions. |
| `proposals/surface-host-composition.md` | Implemented architecture / runtime-hardening proposal | Current semantic physical hosts, completed ownership refactor, positioning diagnostics, platform experiments, and safe fallbacks. |
| `proposals/mascot-led-onboarding.md` | Proposal | Future desktop onboarding and setup architecture. |

## Current code anchors

| Area | Code source of truth |
|---|---|
| App startup and runtime composition | `Sources/Stores/AppStoreRuntimeBootstrap.swift` |
| Connector contract | `Sources/Connectors/Core/Connector.swift` |
| Connector fan-out and hook lookup | `Sources/Connectors/Core/ConnectorRegistry.swift` |
| Session watcher and byte tailing | `Sources/Services/SessionFileChangeWatcher.swift`, `Sources/Services/SessionFileTailer.swift` |
| Local hook dispatch | `Sources/Apps/Local/LocalHookRouter.swift` |
| App lifecycle and contexts | `Sources/Apps/Runtime/AppRuntimeManager.swift` |
| Runtime limits | `Sources/Apps/Runtime/MaskoRuntimeLimits.swift` |
| Control surfaces/channels | `Sources/Stores/NotificationControlComposition.swift` |
| Mascot request arbitration | `Sources/Control/Arbiter/MascotInputArbiter.swift` |
| Response routing | `Sources/Control/Routing/ControlResponseRouter.swift` |
| Event bus | `Sources/EventBus/EventBus.swift` |
| Canonical developer timeline | `Sources/Services/MaskoDeveloperTimeline.swift`, `scripts/masko-timeline` |
| Surface arbitration | `Sources/Apps/MaskoApps/MaskoSurfaceCoordinator.swift`, `Sources/Apps/MaskoApps/MaskoSurfaceArbiter.swift` |
| Overlay runtime | `Sources/Views/Overlay/OverlayManager.swift` and adjacent coordinators |
| Desk mascot player | `Sources/Views/Overlay/Player/`, `Sources/Services/MascotPlayer/` |
| Codex ingestion | `Sources/Connectors/Agents/CodexSource.swift`, `Sources/Services/HookInstaller.swift`, `Sources/Services/CodexSessionMonitor.swift` |
| Grok Build ingestion | `Sources/Connectors/Agents/GrokBuildSource.swift`, `Sources/Connectors/Agents/GrokACPBridge.swift`, `Sources/Services/GrokHookInstaller.swift` |
| OpenCode ingestion | `Sources/Connectors/Agents/OpenCodeSource.swift`, `Sources/Adapters/OpenCode/OpenCodePluginInstaller.swift`, `Sources/Resources/OpenCodePlugin/masko-agent.js` |

## Cleanup rules

- Prefer updating `../../masko-core/documentation/desktop/apps.md` over adding another
  app-platform proposal.
- Keep new desktop implementation proposals under `docs/proposals/` or
  `../../masko-core/documentation/proposals/`. Existing files under
  `documentation/proposals/` are historical proposal material and must stay
  marked as proposals, not current runtime contracts.
- Delete obsolete planning notes instead of keeping long inactive material.
- For integration docs, verify `HookInstaller`, connector source files, and
  focused tests before changing status.
