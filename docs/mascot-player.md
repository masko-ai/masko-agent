# The desk mascot on MaskoPlayer

Masko for Mac plays the desk mascot with `MaskoPlayer`, the Swift package of
the shared Masko player (`https://github.com/masko-ai/masko-player`). The
player decides which clip plays and shows it; the Mac keeps everything around
it: which agent or app wins (the arbiter), the window, physics, bubbles,
downloads and logs.

## A release the player refuses

The player is the only engine. When it refuses a release before its first
frame (`invalid_graph`, `unknown_operator`, `unknown_condition_key` and the
version codes), the launcher closes the starting card and logs the refusal
(`player_refused_fallback` in the developer timeline, kept under its old name
so earlier queries still count it, and `player_refused_<code>` in the
animation failure rollup). A mascot already on the panel keeps showing,
because a player that never showed a frame never replaces it on the stage.

## How a mascot reaches the player

1. **Deliveries.** `MascotStore` keeps the release delivery Masko sends with
   every install, update and link refresh in
   `masko-agent/mascot-deliveries/<fingerprint>.json`
   (`MascotDeliveryLibrary`), keyed by the graph of the saved config, so the
   overlay finds it from a config. Mascots installed before this get theirs
   from the next update check; until then, and for dev installs, the saved
   config is wrapped into a delivery (`MascotDeliveryDocument.wrapping`).
2. **The Mac's copy.** `MascotDeliveryDocument` renames the old input names
   (`MascotConfigUpgrader`, plus `interactive::clicked` to `action::click`),
   turns `node::nodeTime == N` into `>= N` (the old engine met an exact time
   at its timer tick; the player never lands on the exact millisecond),
   lists every file and points every link at the local cache.
3. **The whole mascot first.** `MascotDeliveryPreparer` downloads every clip,
   still picture and sound (`VideoCache.downloadMascotMedia`) before the
   mascot first appears, with the "Getting {name} ready" card while files are
   missing. A relaunch or a wake finds them cached and starts at once. A new
   release of the mascot on the desk downloads while the current one plays,
   then swaps without a card.
4. **Clip timings.** The old engine stretched a clip without a `speed` to its
   listed `duration`. The Mac's copy writes each cached file's real length
   as `duration`, and that stretch as `speed` (`MascotClipTiming`), so clips
   last on screen as before and the player's safety net never cuts them.
   Lengths are read once per file and kept in `clip-lengths.json`.

## The line between the arbiter and the player

`MascotPlayerInputLine` turns each resolved frame into calls:

- a lasting value is `set`; a one-off (`.pulse`) is one `fire` when its name
  turns on; a fired name is never `set(name, false)`;
- values that turn on go before values that turn off;
- `behavior::rest`, `behavior::hasActive`, `behavior::exclusive` and
  `behavior::priority` are never sent;
- fires wait for the first frame, so a reaction plays its move;
- a value that turns on in a `.reflex` frame (grab, held shake, tilt, boop,
  celebrate, error) goes with
  `instant: true`, and so do the person's slap and tilt facts: the pose
  starts at once, without its transition, as with the old engine. Every
  other call, `.responsive` and `.settled` frames included, goes without it
  (the player starts the person letting go or the pointer leaving at once
  by itself). Whether a start is instant is the app's call:
  the delivery copy never carries such a field. `instant` needs player
  0.1.7 or later.

The arbiter keeps a one-off request past its time while the player still
has to play its reaction (`MascotInputArbiter.isReactionPending`), and ends
it on `.reactionDone` (`reactionFinished`), at most 30 seconds later.

Hover, grabs, shakes and falls still go through the arbiter and reach the
player as `set`. The player's view takes no mouse events
(`MaskoPlayerView(player:pointer: false)`); a click on the mascot fires
`action::click`.

## Events

`MascotPlayerRuntime` turns the player's events into what the Mac did with
the old engine's callbacks: the window's slide (`.movement`, and a walking
loop's movement from the Mac's copy on `.clip`), the clickable body and the
feet (mask of the clip on screen), the playback facts on the bus, the
`desktop_mascot_reacted` counts (a pose clip once, though `.clip` repeats on
every loop), `desktop_mascot_animation_failed` and
`desktop_mascot_playback_failed` with the clip the error names, the debug
panel and the developer timeline (`mascot-player` source). Stdout prints
`player: transition: A → B` and `player: arrived at X`.
