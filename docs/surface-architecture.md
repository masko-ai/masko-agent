# Surface architecture

Status: current as of 2026-11-25.

Masko treats a surface as a semantic UI instance next to the mascot, not as a
macOS window. Every surface is drawn by the desktop itself: agent permission,
question and plan cards, the session switcher, the quick actions dial, speech
bubbles, the snooze toast and the stats pill. Apps do not draw surfaces of
their own; they reach the person through Control (requests, toasts, status
rows, mascot behavior).

## Arbitration

Each surface owner declares a `MaskoSurfaceDefinition` (identity, archetype,
keyboard policy, cardinality, shortcut scope) and, while it wants to show, a
`MaskoSurfaceParticipation` with an attention mode and priority. The overlay
attaches the current frame and hands the participants to
`MaskoSurfaceCoordinator`, the only reconciliation owner.

```text
surface owners (Control channels, dial, switcher, overlay)
  -> MaskoSurfaceParticipation + frame
  -> MaskoSurfaceCoordinator
  -> MaskoSurfaceArbiter
  -> MaskoSurfaceDecisionStore and the overlay's decision consumers
```

Attention mode, priority, cardinality, recency and spatial conflict produce
one visibility decision per participant. `coexist` participants neither
suppress nor are suppressed by attention competition. The archetype's layer
is a separate back-to-front ordering axis and never changes the visibility
winner. Suppression is not dismissal: a suppressed surface keeps its state
and resumes when the winner clears.

Reconciliation is event driven (`scheduleReconciliation` coalesces state
changes into one main-actor pass) and never runs from mascot movement ticks;
attached panels follow the mascot through AppKit child windows.

## Keyboard

`MaskoSurfaceCommandRouter` routes semantic keyboard commands (next,
previous, confirm, exit, select, focus, expand, collapse) to the visible
surface that registered a handler, picked from the arbiter's decisions.
Inside a focused Masko panel, text input and IME composition always keep the
key first (`MaskoSurfaceShortcutResolver.shouldDeferToTextInput`).

## Observability

The coordinator emits one `arbitration.verdict.changed` timeline event per
participant whose outcome changed, and one `removed` event when a participant
leaves. Command routing emits `command.*` events. All of them go through
`MaskoDeveloperTimeline.shared.emit(...)`.
