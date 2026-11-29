# Masko Desktop changelog

This changelog tracks user-facing Masko Desktop changes from August 2026
onward.

Earlier Desktop releases were not tracked in a single repository changelog.
Their history remains in Git and in the in-app What's New entries. We are
starting that record here now.

## 0.40.1 - 2026-10-27

### Improved

- Grabbing your mascot, shaking it and its quick reactions (a boop, a
  cheer, a reminder) start at once again, as before 0.40.0.
- Letting go of your mascot, or moving the pointer away, starts its way back
  at once.

### Fixed

- Hovering over your mascot no longer cuts the move it is playing.
- Pressing Use while Masko is still starting no longer makes it quit: the
  mascot appears once Masko is ready.

## 0.40.0 - 2026-10-27

### Improved

- Your mascot now plays with the Masko player, the same one as masko.ai, so
  a canvas plays the same on your Mac and on the web.
- Talking animations play their voice on your desk.
- A canvas's Clicked moves play when you click your mascot.
- Grabbing your mascot plays its move into the held pose instead of jumping
  to it.
- While an agent works, your mascot stays in its working pose until the work
  is done.
- A new mascot appears once all its animations are on your Mac, behind the
  Getting ready card, so it never waits for a download later.

### Fixed

- Your mascot no longer restarts when its download links are renewed.
- A missing or broken animation no longer leaves your mascot stuck.

## 0.39.4 - 2026-10-27

### New

- Add a step in Work with me lists Yours: the words you used before, with
  their icons. Once there are many, a search field finds one, or adds a new
  word.
- Saved flow cards show each step's icon.
- A mascot's page has Open canvas: the canvas that plays on your Mac, in the
  Studio.
- Mascots from the catalog can make their missing reactions too: Make it
  opens their canvas in the Studio, and what you add there plays on your Mac
  in place of the catalog's version.

### Improved

- Create a new movement opens the canvas that plays on your Mac, ready for
  new loops and moves.

### Fixed

- A step icon that was not ready yet is asked for again later, so a step
  such as "horse riding" gets its icon instead of none.

## 0.39.3 - 2026-10-25

### New

- Work with me steps can be in your own words: pick Your own and type what
  it is, such as "Paint". Each step keeps its own words, and your mascot
  plays its own pose for it when it has one, or Focus.
- A step in your own words gets a paper icon of its own, made once for that
  word and shared with everyone who types it.
- A step whose pose your mascot does not have says so, and for a mascot you
  made, Make it opens its canvas in the Studio to make that pose.

### Improved

- Everyday shows Music and System Health in a card beside your reminders,
  so the right side of the window is no longer empty.

### Fixed

- A move that waits for something to stop, such as "not shaking", plays
  even before that thing has ever happened. Before, it never played.
- A mascot whose moves have priorities with decimals, or a sound without a
  file, loads and plays instead of failing to load.
- Mascots made with older canvases read their move conditions the same way
  as on masko.ai and in the Masko player.

## 0.39.2 - 2026-10-25

### New

- Add to Mac in the Studio puts your mascot on your desk right away, in place
  of the one playing, or starts its new version when it is already there.
- Setup offers your own mascot from the Studio, by name, when you have one
  ready, and Ko instead when yours cannot be set up. Ko stays the starter
  when you do not have one.

### Fixed

- A link from masko.ai that opens Masko waits for Masko to finish starting
  before it touches the desk, so it no longer quits Masko or replaces a
  mascot it has not seen yet. When the mascot cannot start in time, Masko
  says it is on your Mac; when your account changes meanwhile, Masko tries
  again or says what to do.

## 0.39.1 - 2026-10-23

### Improved

- Lighter usage data: Masko no longer sends an event for every mascot request,
  and records the clicks in the window instead. The daily recap's "Direct
  interactions" number rises on the release day because window clicks now
  count.
- Usage data never carries the text of a Grok Build request, only the kind of
  tool it asks for.

## 0.39.0 - 2026-10-23

### New

- A new Masko window, built around your day: Home, Agents, Everyday, Work with
  me, Mascot and Connect, with Settings one click away.
- Work with me runs timed flows of focus, writing, reading or breaks. Build a
  flow step by step, drag steps to reorder them, type the minutes, and keep up
  to 8 saved flows.
- Everyday reminders pick their day and time from a calendar.
- The Mascot page lists your mascots from the Studio with the reactions each
  one has and the ones it is missing. Make it, or Make all, opens the Studio
  with each missing reaction written for that mascot, and the mascot updates
  on your Mac by itself when it is made.
- The Mascot page shows when your mascot last updated, so you can see the new
  version arrived.
- Masko updates itself: new versions download and install on their own, at a
  quiet moment when no agent is waiting for you and no flow is running.
- Settings can remove Masko completely, and asks before you sign out.

### Improved

- Agents is the new name for Sessions everywhere, and the Doing column says
  what runs in plain words.
- When one agent asks for your answer while another works, the mascot shows
  that you are needed.
- Connect explains each agent's setup in plain words.

### Removed

- Ask Masko and the in-app Studio. Mascots are made in the Studio on
  masko.ai, and Make it on the Mascot page takes you there.

## 0.38.2 - 2026-10-15

### Removed

- Claude Cowork integration. Claude now runs Cowork tasks in the cloud, where
  they cannot reach Masko on your Mac. Local sessions in the Claude Desktop Code
  tab still work through Claude Code.

### Fixed

- Hooks from the old Masko for Claude plugin, which Claude also runs inside
  Claude Code, no longer show up as duplicate Cowork activity.

## 0.38.1 - 2026-10-14

### Improved

- Music mood is the only switch needed for music reactions. Your mascot reacts
  when Spotify, Apple Music or another supported player is playing, with no
  permission. The optional Follow the beat setting adds tempo.
- Connection Doctor checks and repairs only the integrations you turned on, and
  shows why a repair could not finish.

### Fixed

- Music reactions work again on macOS 15.4 and later, including macOS 26 and 27.
- When Codex ends a turn with a question, Masko shows a card asking you to
  answer in Codex instead of staying silent. Questions from Codex Desktop are
  recognized.
- Codex Desktop turns show one Task completed card instead of several.
- Claude Code session starts reach Masko again.
- Repair no longer writes settings for tools you do not use or reconnects
  integrations you disconnected.
- Updating Masko no longer removes your own hooks that share an entry with
  Masko's, and leftover hooks from very old versions are cleaned up.

## 0.38.0 - 2026-09-12

### Added

- Browse and install marketplace mascots inside Desktop, with browser checkout
  for paid mascots and automatic purchase checks when returning to the app.
- Rename your created mascots from their details without reloading animations.
- Ask Masko can show exact requested words immediately in the active mascot's
  temporary speech bubble.

### Improved

- Start with a ready-made mascot during onboarding and explore Apps while your
  own mascot is being generated.
- Creation tracks pending work and explains generation costs and missing Masks.
- Video previews reuse downloaded media, and mascot installation starts sooner.

### Fixed

- Interrupted creation and installation can recover without submitting the same
  generation again. Failed generation charges are reconciled by the backend.
- Background refreshes preserve actionable errors and recently saved names.
- Mascots refresh their movement bounds when attaching to a screen, and window
  pinning correctly handles replacement windows.

## 0.37.1 - 2026-08-30

### Improved

- Ask Masko now prepares large reference images within the model request limit
  while preserving the original files for mascot and Canvas generation.
- First-time mascot creation now clearly separates Rest-pose review from later
  movement generation, and speech requests receive more accurate guidance.

### Fixed

- First-time Canvas generation now uses the creation workflow while existing
  mascots continue through the update workflow.
- Large-image and internal generation failures now explain what the person can
  do next and whether saved work or Masks were affected.

## 0.37.0 - 2026-08-29

### Added

- Mascot Personality Apps can choose among multiple animations for the same
  requested behavior or action while preserving the original Canvas path.
- Mascot details now show every personality choice grouped by the request it
  can perform, including the unchanged original animation.
- AI agent Apps now own their mascot requests for working, waiting, attention,
  interaction, completion, and compaction instead of relying on a shared
  session projector.

### Improved

- Ask Masko can inspect, create, and update a mascot's Personality App together
  with the Canvas performance it selects.
- Request, personality selection, and playback analytics now share resolution
  identifiers so a delivered animation can be traced back to its App request.
- Refined Studio, onboarding, mascot creation, Apps, and Settings interactions,
  including faster Settings navigation and non-blocking parallel redraws.

### Fixed

- Personality timer callbacks no longer replace a selected performance before
  its declared lifetime ends, while abstaining rules still re-evaluate on time.
- Untouched bundled personality seeds remain labeled Original after Desktop
  installs their editable copy.
- Mascot playback attribution no longer leaks from a previous resolved request
  into unrelated animation loops.

## 0.36.4 - 2026-08-27

### Added

- Missing App reactions can be reviewed or generated directly from a single
  top-right ticket, with the exact 61-Mask price shown before generation.
- Finished Canvas updates now appear in the shared top-right ticket surface and
  can automatically demonstrate the newly installed reaction.

### Improved

- Ask Masko can generate a complete missing reaction in the background, install
  it when ready, and keep the full Canvas editor optional.
- Canvas completion waits for the exact installed runtime build before showing
  success or playing the new reaction.

### Fixed

- Completion tickets keep the new reaction name even when its mascot is not on
  screen, while automatic playback remains limited to the visible mascot.
- Physical grab interactions now use `heldContact`; the retired `interact`
  behavior no longer remains in the current mascot runtime vocabulary.
- Removed obsolete capability `mode` metadata. Request lifetime and Canvas
  topology now own playback and return behavior.

## 0.36.3 - 2026-08-27

### Added

- Ask Masko can immediately play an existing ready performance on the active
  mascot without editing its Canvas or generating new media.

### Improved

- Widened the mascot context menu so action names and keyboard shortcuts remain
  clear and readable.

### Fixed

- Mascot previews now follow the Canvas initial state instead of whichever
  animation loop happens to appear first.

## 0.36.2 - 2026-08-26

### Added

- Apps can react when a declared website is active. Masko matches only the
  frontmost browser hostname locally, sends Apps only an active boolean, and
  ignores detected private windows.
- Ask Masko can inspect the exact App signal and website-trigger contract when
  authoring or reviewing an App.

### Improved

- Mascot Canvas saves now use Masko-specific revision metadata while remaining
  compatible with older saves, and identical retries no longer create false
  conflicts.
- Improved App runtime startup, connector ownership, extension status checks,
  and local runtime diagnostics.

### Fixed

- Fixed browser context not reaching an App that starts after observation has
  already begun.
- Fixed localized private-browser labels being missed and strengthened focused
  window privacy checks before publishing a normal website match.
- Fixed several mascot resize, hit-testing, and held-action cleanup edge cases.

## 0.36.0 - 2026-08-22

### Added

- Added Studio, a dedicated place to create mascots, refine their identity,
  inspect their Canvas, and continue work across Ask Masko conversations.
- Added a redesigned Apps home with separate AI agent and connected App
  sections, quick activation controls, removal, curated reactions, and a
  browsable catalogue.
- Added personalized App ideas that open a complete editable request in Ask
  Masko, including moments, reminders, tools, and small games.

### Improved

- Ask Masko now preserves uploaded attachments, stops retrying confirmed
  missing local files, and keeps mascot update work easier to resume.
- Mascot Canvas generation now supports exact node and edge selections plus an
  approval plan and graph hash, preventing changed work from being generated
  or installed accidentally.
- Mascot updates now validate the installed version, active runtime build, and
  media references more carefully before reporting success.
- App detail and catalogue navigation now opens immediately while health checks
  refresh independently.

### Fixed

- Fixed updates for marketplace-derived mascots whose older versions referred
  to delivery media instead of canonical source animations.
- Fixed several Ask Masko interruption, attachment, activation, and graph
  routing edge cases found in recent customer sessions.

## 0.35.2 - 2026-08-20

### Improved

- Mascot creation and updates now explain generation failures clearly, keep
  finished work safe, and offer an explicit retry instead of retrying
  automatically.
- Improved mascot activation and added a separate recovery path when generated
  animations need another Mac playback preparation pass.
- Ask Masko now handles large, tool-heavy conversations more reliably.
- Simplified App mascot actions so named actions and portable behaviors follow
  consistent routing rules.
- Improved activity and mascot-use measurements by excluding locked, sleeping,
  and abnormally delayed intervals.

## 0.35.1 - 2026-08-19

### Fixed

- Fixed issues when creating mascot reactions from Apps.

## 0.35.0 - 2026-08-19

### Added

- Ask Masko can now create and activate local Apps, add separate mascot
  capabilities when an App needs new movement, and keep resumable conversation
  history for the complete task.
- Added safer App authoring with explicit proposals, runtime validation,
  immutable versions, automatic activation, and clear handoffs to paid mascot
  pose review only when new media is required.
- Added OpenCode support through a Masko-managed global plugin. Normal CLI and
  TUI sessions now send authenticated lifecycle and tool events to Masko, and
  questions plus permissions can be answered directly in the overlay.
- Added OpenCode to onboarding, Apps, the Connection Doctor, health diagnostics,
  session reconciliation, and version reporting, with the official OpenCode
  logo. Direct replies are guarded to the tested OpenCode 1.18.18 transport;
  unreviewed versions and `--pure` sessions keep OpenCode's native prompts.
- Added direct Hermes `clarify` answers in the Masko overlay through Hermes'
  official tool middleware. If Masko is unavailable or the interaction is
  dismissed, Hermes falls back to its native question UI. Dangerous-command
  approvals remain on Hermes' native security surface. Existing Hermes plugin
  installs now report when a repair is required to receive the updated bridge.
- Added Grok Build support using its hook API for lifecycle events and its
  shared-leader ACP API for direct questions, permission decisions, and plan
  review in the Masko overlay.
- Added Grok Build to onboarding, Apps, health diagnostics, Connection Doctor,
  and session reconciliation. The integration is tested with Grok Build 1.0.4
  and recommends a compatibility review when another version is installed.
- Added the official Kimi Code and Grok Build logos across onboarding, Apps,
  and integration details.
- Added Kimi Code support for onboarding, hook installation, session activity,
  tool events, questions, interruptions, health diagnostics, and terminal
  focus.
- Added the detected Kimi Code version to the Apps detail. The integration is
  tested with Kimi Code 0.36.1 and recommends a review when another version is
  installed.
- Added terminal-backed Kimi questions. Masko alerts the user and opens the
  originating terminal, while Kimi remains responsible for answers and
  permission decisions.
- Added installed, tested, and compatibility-review versions to the Claude
  Code, Codex, Cursor, and Hermes app details. Earlier Desktop integrations did
  not consistently track their tested versions; this audit establishes that
  record at Claude Code 2.1.227, Codex 0.147.0, Cursor 3.16.17, and Hermes
  0.17.0.

### Fixed

- Improved animation preparation so concurrent downloads are coordinated and
  Create can continue long-running media work without duplicate fetches.
- Fixed Ask Masko handoffs that could hide the App result before mascot review,
  reopen completed work after relaunch, or lose the current mascot identity.
- Fixed OpenCode sessions remaining visually active after a pending question is
  dismissed with Escape by normalizing `question.rejected` to an interrupted,
  idle session.
- Fixed Grok Build overlay interactions failing to subscribe because the ACP
  session load request omitted the required empty MCP server list.
- Fixed duplicate Claude-compatible Grok hooks producing decode warnings. Masko
  now keeps the dedicated Grok event and ignores the untagged compatibility copy.
- Fixed Kimi Code questions not appearing because version 0.36.1 emits
  `AskUserQuestion` through `PreToolUse` instead of `PermissionRequest`.
- Fixed Kimi Code sessions remaining in the running phase after Escape. Numeric
  `turn_id` values now decode correctly, and `Interrupt` moves the session to
  idle while the terminal process remains active.
- Fixed missing Codex `SubagentStart`, `SubagentStop`, and `SessionEnd` hooks.
- Fixed missing Cursor `subagentStart` and `subagentStop` lifecycle hooks.
- Fixed Cursor `afterAgentResponse` text being discarded during hook decoding.
  Cursor Desktop's structured question cards remain in the native IDE because
  its hooks do not expose their question payload or a response channel. The
  supported Cursor CLI ACP path is tracked separately for a future full
  interaction integration.
- Fixed Hermes losing events after Masko's local API token changed and rejecting
  valid string tool responses from observer callbacks.

### Removed

- Removed the GitHub Copilot CLI integration after production analytics showed
  zero agent events during both the last 30 and 90 days. Legacy Copilot source
  decoding remains so existing stored sessions and diagnostics stay readable.
