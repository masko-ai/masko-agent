# Otto test mascot

A minimal four-state mascot used by ``FullFlowMascotTests`` to verify
that a complete Claude Code session drives the desk mascot through a
sensible sequence of poses without the user clicking
anything.

## States

| Node | Trigger |
|---|---|
| `idle` | Default. No agent activity, no pending permissions. |
| `watching` | An agent session is `running` (`behavior::working == true`). |
| `alert` | A pending permission or elicitation exists (`behavior::attention == true`). Highest priority — preempts `watching`. |
| `celebrating` | Briefly after a `Stop` event when the session flips out of `running` before clearing to `idle`. |

Edge priorities:
- `alert` transitions: priority 30 (always preempts).
- `watching` transitions: priority 20.
- `celebrating`: priority 10.
- Fall-back to `idle`: priority 1-5.

## Why this fixture exists

This is **not a shipping mascot**. It's a test fixture that models the
shape of the conditional edges used in real shipping canvases so the
test can exercise the full pipeline:

```
AgentEvent ↓
    ConnectorRegistry + system app ↓
        EventBus.interact for active prompts ↓
        NotificationStore / SessionStore + context.mascot ↓
            MascotInputArbiter / MascotInputChannel ↓
                AppStoreEnvironmentInputCoordinator ↓
                    MascotPlayerRuntime.setResolvedInputs() ↓
                    the values the player holds
```

The player routes the graph, so `MascotTimeline` names the pose this
canvas settles in for the `behavior::attention` and `behavior::working`
values the player holds, records it at every step and the tests assert on
the resulting timeseries, so any regression in any layer of that chain shows up as
a wrong-state assertion rather than silently producing the wrong
mascot pose.
