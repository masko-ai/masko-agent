import AppKit
import AudioToolbox
import CoreAudio
import SwiftUI

/// The first-launch tour, played from the mascot's own canvas. The app knows
/// nothing about one mascot's tour: it starts it, follows the clips the
/// canvas chains, and does what the poses ask.
///
/// A canvas has a tour when it declares these inputs:
/// - `action::tourArrive` starts it. The window stays hidden until the
///   first clip, so the mascot appears with it.
/// - `action::tourActive` is held for the whole tour. Every link of the
///   chain waits on it, so each clip starts the moment the last one ends,
///   and agent activity, below this priority, waits until the tour is over.
/// - `action::tourConnected` and `action::tourSkipped` answer a wait.
///
/// A pose named `tour:<button>` lights that button of the dial while the
/// mascot moves to it: `agents`, `connect`, `mascots`, `snooze` or
/// `settings`; `tour:menu` only opens the dial. `tour:<button>:wait` also opens that button's level and,
/// once the mascot is there, waits for the person while its loop repeats,
/// for `waitSeconds` at most; the answer starts as the running pass ends.
/// Each talking clip's `captions` show in the mascot's speech bubble. The
/// tour ends when a clip lands back on the canvas's first pose; then the
/// app shows its "your own mascot" card. It plays once per Mac.
@MainActor
final class FirstLaunchTour {
    static let doneKey = "firstLaunchTourDone"
    static let arriveInput = "action::tourArrive"
    static let holdInput = "action::tourActive"
    static let connectedInput = "action::tourConnected"
    static let skippedInput = "action::tourSkipped"
    /// Where "Make your own mascot" leads: the tutorial from sign-in to the mascot on screen.
    static let ownMascotPage = URL(string: "https://masko.ai/docs/tutorials/masko-agent-mascot")!
    static let githubPage = URL(string: "https://github.com/masko-ai/masko-agent")!
    /// How long the mascot waits on a `:wait` pose for the person to choose.
    /// It was 2.5 seconds, one pass of the loop: the mascot asked "Which
    /// one do you use?" and said "No rush" before anyone could read the
    /// choices. Nobody who reached that step on the first week's versions
    /// answered in time. Closing the dial still ends the wait at once.
    static let waitSeconds: TimeInterval = 20

    /// After the person chose in the Connect level: whether the tour still
    /// waits for the result. Connecting Claude Code runs its command line
    /// tool and takes a few seconds; answering before it ends made the
    /// mascot say "No rush" to someone who had just connected. Pure.
    enum ConnectWait {
        /// How long a choice gets to start connecting, and to finish.
        static let graceSeconds: TimeInterval = 0.7
        static let limitSeconds: TimeInterval = 15

        static func continues(hasOutcome: Bool, connecting: Bool, sinceChoice: TimeInterval) -> Bool {
            if hasOutcome { return false }
            if sinceChoice < graceSeconds { return true }
            return connecting && sinceChoice < limitSeconds
        }
    }

    /// True when the canvas has a tour.
    static func canRun(_ config: MaskoAnimationConfig) -> Bool {
        config.inputs?.contains { $0.name == arriveInput } == true
    }

    /// `MASKO_AGENT_TOUR=always` replays it on every launch, for testing.
    static var shouldRun: Bool {
        if ProcessInfo.processInfo.environment["MASKO_AGENT_TOUR"] == "always" { return true }
        return !UserDefaults.standard.bool(forKey: doneKey)
    }

    /// What a pose named `tour:<button>[:wait]` asks for. Pure.
    struct PoseCue: Equatable {
        /// The button to light; nil for `tour:menu`, which only opens the dial.
        let item: AppMenuItem?
        let waits: Bool

        init?(node: String) {
            let parts = node.split(separator: ":").map(String.init)
            guard parts.count >= 2, parts[0] == "tour" else { return nil }
            if parts[1] == "menu" {
                item = nil
            } else if let item = Self.items[parts[1]] {
                self.item = item
            } else {
                return nil
            }
            waits = parts.dropFirst(2).contains("wait")
        }

        static let items: [String: AppMenuItem] = [
            "agents": .sessions,
            "connect": .connectMenu,
            "mascots": .changeMascot,
            "snooze": .snoozeMenu,
            "settings": .settingsMenu
        ]
    }

    /// A clip of the tour: it waits on a tour input, or leaves or reaches
    /// a tour pose (`tour…`). Pure.
    static func isTourClip(_ edge: MaskoAnimationEdge) -> Bool {
        let inputs = (edge.conditions ?? []) + (edge.conditionGroups ?? []).flatMap { $0 }
        return inputs.contains { $0.input.hasPrefix("action::tour") }
            || edge.source.hasPrefix("tour") || edge.target.hasPrefix("tour")
    }

    private weak var store: AppStore?
    private weak var overlay: OverlayManager?
    private let caption = TourCaptionPanel()
    private var skipped = false
    private var task: Task<Void, Never>?
    private var connectOutcome: AgentConnectionOutcome?
    /// When the tour started, the clips it has played and the last one.
    private var startedAt: Date?
    private var steps = 0
    private var lastClip: String?
    private var hadSoundPrompt = false
    private var endCard: TourEndCard?

    init(store: AppStore, overlay: OverlayManager) {
        self.store = store
        self.overlay = overlay
        caption.store = store
    }

    func start() {
        task = Task { [weak self] in await self?.run() }
    }

    func skip() {
        Self.log("skipped")
        AnalyticsService.shared.track(.tourSkipped, properties: progress(["last_clip": lastClip ?? "none"]))
        skipped = true
        finish()
    }

    /// The person chose an agent in the Connect level during the tour.
    func agentConnectionFinished(_ outcome: AgentConnectionOutcome) {
        connectOutcome = outcome
    }

    // MARK: - Playing the canvas's tour

    /// The tour's progress on every event: steps played and seconds since it began.
    private func progress(_ extra: [String: Any]) -> [String: Any] {
        var properties = extra
        properties["steps"] = steps
        if let startedAt { properties["seconds"] = Int(Date().timeIntervalSince(startedAt)) }
        return properties
    }

    static func log(_ message: String) {
        print("[masko-agent] [tour] \(message)")
        fflush(stdout)
    }

    private func run() async {
        // The mascot's canvas must be playing before the tour starts. On a
        // new Mac its clips download first, which can take minutes.
        guard await waitForMascot() else {
            if !skipped {
                Self.log("the mascot never played")
                AnalyticsService.shared.track(.tourNotStarted, properties: ["reason": "mascot_not_playing"])
                store?.firstLaunchTour = nil
            }
            return
        }
        try? await Task.sleep(nanoseconds: 500_000_000)
        guard !skipped, let store else { return }
        await askForSound()
        guard !skipped else { return }
        startedAt = Date()
        AnalyticsService.shared.track(.tourStarted, properties: ["sound_prompt": hadSoundPrompt])

        // The hold comes on once the tour starts (see `begin`): the player
        // follows one of the tour's inputs at a time, so a hold held next to
        // the start could keep the start from ever reaching the canvas.
        defer { store.publishAgentInput(Self.holdInput, value: false) }
        overlay?.setMascotWindowAlpha(0)
        let finished = await followChain()
        overlay?.setMascotWindowAlpha(1)
        closeMenu()
        guard !skipped else { return }
        guard finished else {
            // It can be replayed from the menu bar, and plays again next launch.
            store.firstLaunchTour = nil
            return
        }

        AnalyticsService.shared.track(.tourFinished, properties: progress([:]))
        UserDefaults.standard.set(true, forKey: Self.doneKey)
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        store.mascotSpeechSurface.clear(source: MaskoMCPAppHost.interactionSource)
        await offerLinks()
        store.firstLaunchTour = nil
    }

    /// Waits until the mascot's canvas plays, up to 10 minutes. False when
    /// skipped or it never played.
    private func waitForMascot() async -> Bool {
        for _ in 0..<6000 where !skipped {
            if let runtime = overlay?.currentPlayerRuntime,
               Self.canRun(runtime.prepared.config),
               runtime.clipClock != nil { return true }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return false
    }

    /// Fires the start, then follows every clip the canvas plays until one
    /// lands back on the first pose. False when skipped or it never started.
    private func followChain() async -> Bool {
        guard let store, let config = overlay?.currentPlayerRuntime?.prepared.config else {
            Self.log("no mascot playing")
            AnalyticsService.shared.track(.tourNotStarted, properties: progress(["reason": "no_mascot"]))
            return false
        }
        let edges = Dictionary(config.edges.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        store.publishAgentInput(Self.arriveInput, value: true)
        var started = false
        var lastSend = Date()
        let startDeadline = Date().addingTimeInterval(25)
        var current: MaskoAnimationEdge?
        var lines: [MaskoAnimationEdge.Caption] = []

        Self.log("following the chain from \(overlay?.currentPlayerRuntime?.currentPose ?? "no pose")")
        while !skipped {
            let clock = overlay?.currentPlayerRuntime?.clipClock
            // The start is spent once the mascot leaves its first pose, even
            // before its clip is recognised: holding it would stall the chain.
            if !started, let pose = overlay?.currentPlayerRuntime?.currentPose, pose != config.initialNode,
               clock.map({ edges[$0.edgeId].map(Self.isTourClip) ?? false }) ?? false {
                started = true
                begin(store)
                Self.log("started on \(pose)")
            }
            let playing = clock.flatMap { edges[$0.edgeId] }
            if playing?.id != current?.id {
                // The clip that just ended.
                // Only the tour's own clips count, once it has started: the
                // mascot may first finish what it was doing.
                if started, let ended = current, Self.isTourClip(ended) {
                    if ended.target == config.initialNode {
                        Self.log("finished")
                        return true
                    }
                    // Arriving on a waiting pose (not its own loop ending).
                    if let cue = PoseCue(node: ended.target), cue.waits, ended.source != ended.target {
                        await waitForChoice()
                        guard !skipped else { return false }
                    }
                }
                current = playing
                if let edge = playing, Self.isTourClip(edge) {
                    if !started {
                        started = true
                        begin(store)
                    }
                    Self.log("start \(edge.id) at \(Date().timeIntervalSince1970)")
                    steps += 1
                    lastClip = edge.id
                    AnalyticsService.shared.track(.tourStep, properties: progress(["clip": edge.id]))
                    lines = edge.captions ?? []
                    // A move toward a tour pose; a pose's own loop asks nothing.
                    if let cue = PoseCue(node: edge.target), edge.source != edge.target {
                        if let item = cue.item {
                            light(item)
                            if cue.waits { openLevel(of: item) }
                        } else {
                            openMenu()
                        }
                    }
                } else {
                    lines = []
                }
            }
            if let t = clock?.time {
                while let next = lines.first, next.start <= t {
                    show(next.text)
                    lines.removeFirst()
                }
            }
            if !started {
                if Date() > startDeadline {
                    store.publishAgentInput(Self.arriveInput, value: false)
                    Self.log("the tour never started")
                    AnalyticsService.shared.track(.tourNotStarted, properties: progress(["reason": "no_tour_clip"]))
                    return false
                }
                // A start sent while the mascot finished something else
                // can be spent without a clip: send it again.
                if Date().timeIntervalSince(lastSend) > 5 {
                    store.publishAgentInput(Self.arriveInput, value: false)
                    store.publishAgentInput(Self.arriveInput, value: true)
                    lastSend = Date()
                }
            }
            try? await Task.sleep(nanoseconds: 40_000_000)
        }
        return false
    }

    /// The start is spent: the hold takes its place for the rest of the
    /// tour, and the mascot shows.
    private func begin(_ store: AppStore) {
        store.publishAgentInput(Self.arriveInput, value: false)
        store.publishAgentInput(Self.holdInput, value: true)
        overlay?.setMascotWindowAlpha(1)
    }

    /// The mascot waits on a pose for the person to choose in the level it
    /// opened; the answer picks the next clip.
    private func waitForChoice() async {
        guard let store else { return }
        let end = Date().addingTimeInterval(Self.waitSeconds)
        while Date() < end, !skipped, connectOutcome == nil, store.appMenuStore.isActive {
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        // A choice closes the level; give its outcome a moment to arrive,
        // and wait for it while the agent is still being connected.
        if connectOutcome == nil, !store.appMenuStore.isActive {
            let chosenAt = Date()
            while !skipped, ConnectWait.continues(
                hasOutcome: connectOutcome != nil,
                connecting: store.agentConnections.working != nil,
                sinceChoice: Date().timeIntervalSince(chosenAt)
            ) {
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
        }
        closeMenu()
        let answer = connectOutcome == .connected ? "connected"
            : connectOutcome == nil ? "no_answer" : "not_connected"
        AnalyticsService.shared.track(.tourConnectAnswered, properties: progress(["answer": answer]))
        let input = connectOutcome == .connected ? Self.connectedInput : Self.skippedInput
        // The player follows one of the tour's inputs at a time: the answer
        // takes the hold's place until its clip starts.
        store.publishAgentInput(Self.holdInput, value: false)
        store.publishAgentInput(input, value: true)
        // Hold it until the answer starts: a clip that leaves the waiting
        // pose, not the waiting loop, which starts and ends on it. The loop
        // has to finish its pass first.
        for _ in 0..<250 {
            try? await Task.sleep(nanoseconds: 40_000_000)
            if let id = overlay?.currentPlayerRuntime?.clipClock?.edgeId,
               let edge = overlay?.currentPlayerRuntime?.prepared.config.edges.first(where: { $0.id == id }),
               PoseCue(node: edge.source)?.waits == true, edge.target != edge.source { break }
        }
        store.publishAgentInput(input, value: false)
        store.publishAgentInput(Self.holdInput, value: true)
    }

    /// Ko talks the whole tour: on a muted or silent Mac (or with the
    /// mascot muted in the menu bar), ask for sound first and wait a little.
    private func askForSound() async {
        guard SystemOutputVolume.isMutedOrSilent() || SoundPreference.shared.isMuted else { return }
        hadSoundPrompt = true
        let mutedInApp = SoundPreference.shared.isMuted
        defer {
            AnalyticsService.shared.track(.tourSoundPrompt, properties: [
                "muted_in_app": mutedInApp,
                "sound_on_after": !SystemOutputVolume.isMutedOrSilent() && !SoundPreference.shared.isMuted
            ])
        }
        caption.setText(SoundPreference.shared.isMuted
            ? "I'm muted. Turn Mute off in my menu bar menu to hear me 🔊"
            : "Turn your sound on to hear me 🔊")
        for _ in 0..<40 where !skipped {
            try? await Task.sleep(nanoseconds: 250_000_000)
            if !SystemOutputVolume.isMutedOrSilent(), !SoundPreference.shared.isMuted { break }
        }
        store?.mascotSpeechSurface.clear(source: MaskoMCPAppHost.interactionSource)
    }

    /// The closing card above the mascot, in the overlay cards' style:
    /// masko.ai and GitHub open in the browser; Done or the cross closes it.
    private func offerLinks() async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            let card = TourEndCard()
            endCard = card
            card.show(above: overlay?.mascotPanelFrame, parent: overlay?.mascotWindow) { [weak self] in
                self?.endCard = nil
                done.resume()
            }
        }
    }

    /// A line goes under the ring while the dial is open (it hides the
    /// speech bubble), else in the bubble.
    private func show(_ line: String) {
        if let store, store.appMenuStore.isActive {
            withAnimation(.easeOut(duration: 0.15)) { store.appMenuStore.guideCaption = line }
        } else {
            caption.setText(line)
        }
    }

    // MARK: - The dial

    private func openMenu() {
        guard let store else { return }
        if !store.appMenuStore.isActive { store.openAppMenu(trigger: .rightClick) }
        store.appMenuStore.isGuided = true
    }

    private func light(_ item: AppMenuItem) {
        guard let store else { return }
        openMenu()
        if let index = store.appMenuStore.items.firstIndex(of: item) {
            store.appMenuStore.selectIndex(index)
        }
    }

    /// Opens the button's own level, as a click on it does.
    private func openLevel(of item: AppMenuItem) {
        guard let store, let index = store.appMenuStore.items.firstIndex(of: item), item.opensLevel else { return }
        store.appMenuStore.tapConfirm(index: index)
    }

    private func closeMenu() {
        guard let store else { return }
        store.appMenuStore.isGuided = false
        store.appMenuStore.guideCaption = nil
        if store.appMenuStore.isActive { store.closeAppMenu() }
    }

    private func finish() {
        task?.cancel()
        store?.publishAgentInput(Self.holdInput, value: false)
        store?.publishAgentInput(Self.arriveInput, value: false)
        overlay?.setMascotWindowAlpha(1)
        closeMenu()
        caption.hide()
        endCard?.close()
        UserDefaults.standard.set(true, forKey: Self.doneKey)
        store?.firstLaunchTour = nil
    }
}

extension AppStore {
    /// Starts the tour when the mascot's canvas has it and it has not
    /// played on this Mac.
    func startFirstLaunchTourIfNeeded(config: MaskoAnimationConfig, overlayManager: OverlayManager) {
        guard FirstLaunchTour.shouldRun else { return }
        startFirstLaunchTour(config: config, overlayManager: overlayManager)
    }

    /// The mascot on the desk has a tour to replay.
    var canReplayFirstLaunchTour: Bool {
        guard let config = overlayManager?.currentConfig, overlayManager?.isOverlayActive == true else { return false }
        return FirstLaunchTour.canRun(config)
    }

    /// Replay the tour from the menu bar.
    func replayFirstLaunchTour() {
        guard let overlayManager, let config = overlayManager.currentConfig else { return }
        startFirstLaunchTour(config: config, overlayManager: overlayManager)
    }

    private func startFirstLaunchTour(config: MaskoAnimationConfig, overlayManager: OverlayManager) {
        guard firstLaunchTour == nil, FirstLaunchTour.canRun(config) else { return }
        let tour = FirstLaunchTour(store: self, overlay: overlayManager)
        firstLaunchTour = tour
        tour.start()
    }
}

// MARK: - Sound

/// The Mac's output: muted, or its volume (0 to 1). Pure reads of Core
/// Audio's default output device; nil when the device does not say.
enum SystemOutputVolume {
    static func isMutedOrSilent(threshold: Float = 0.08) -> Bool {
        if mute == true { return true }
        if let volume, volume < threshold { return true }
        return false
    }

    private static var device: AudioDeviceID? {
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id)
        return status == noErr && id != 0 ? id : nil
    }

    private static var mute: Bool? {
        guard let device else { return nil }
        var value = UInt32(0)
        var size = UInt32(MemoryLayout<UInt32>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectHasProperty(device, &address),
              AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value != 0
    }

    private static var volume: Float? {
        guard let device else { return nil }
        var value = Float32(0)
        var size = UInt32(MemoryLayout<Float32>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectHasProperty(device, &address),
              AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }
}

// MARK: - Captions

/// What the mascot says during the tour, in its own speech bubble above it,
/// the same bubble agents use. A new line replaces the last.
@MainActor
final class TourCaptionPanel {
    weak var store: AppStore?

    func setText(_ text: String?) {
        guard let text, let store else { return }
        store.mascotSpeechSurface.submit(MascotSpeechRequest(
            source: MaskoMCPAppHost.interactionSource,
            text: text,
            priority: 60,
            mode: .interrupt,
            ttl: 12,
            typing: false,
            linkedBehavior: nil,
            dedupeKey: "tour"
        ))
    }

    func hide() {
        store?.mascotSpeechSurface.clear(source: MaskoMCPAppHost.interactionSource)
    }
}

// MARK: - The closing card

/// A card above the mascot with the two links the tour ends on. Drawn with
/// the overlay cards' Canson chrome, buttons and type, in a panel that
/// takes the first click without stealing focus from the person's app.
@MainActor
final class TourEndCard {
    private var panel: NSPanel?
    private var onClose: () -> Void = {}

    private var timer: Task<Void, Never>?
    private var hovered = false

    func show(above mascot: NSRect?, parent: NSWindow?, onClose: @escaping () -> Void) {
        self.onClose = onClose
        let size = NSSize(width: 300, height: 156)
        let made = ClickThroughPanel(contentRect: NSRect(origin: .zero, size: size),
                                     styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        made.isOpaque = false
        made.backgroundColor = .clear
        made.hasShadow = true
        made.level = .statusBar
        made.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        made.becomesKeyOnlyIfNeeded = true
        let host = FirstClickHostingView(rootView: TourEndCardView(
            openMasko: {
                AnalyticsService.shared.track(.tourCardAction, properties: ["action": "masko"])
                NSWorkspace.shared.open(FirstLaunchTour.ownMascotPage)
            },
            openGitHub: {
                AnalyticsService.shared.track(.tourCardAction, properties: ["action": "github"])
                NSWorkspace.shared.open(FirstLaunchTour.githubPage)
            },
            close: { [weak self] in
                AnalyticsService.shared.track(.tourCardAction, properties: ["action": "close"])
                self?.close()
            },
            hover: { [weak self] inside in self?.hovered = inside }
        ))
        host.frame = NSRect(origin: .zero, size: size)
        made.contentView = host
        if let mascot {
            // Above the activity pill that sits on the mascot's head.
            made.setFrameOrigin(NSPoint(x: mascot.midX - size.width / 2, y: mascot.maxY + 40))
        }
        panel = made
        // A child of the mascot window: it moves and changes Space with it.
        parent?.addChildWindow(made, ordered: .above)
        // Closes by itself after 15 seconds, never under the pointer.
        timer = Task { [weak self] in
            var left = 15.0
            while left > 0 {
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard let self, !Task.isCancelled else { return }
                if !self.hovered { left -= 0.5 }
            }
            AnalyticsService.shared.track(.tourCardAction, properties: ["action": "timed_out"])
            self?.close()
        }
        made.alphaValue = 0
        made.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.2
            made.animator().alphaValue = 1
        }
    }

    func close() {
        timer?.cancel()
        if let panel { panel.parent?.removeChildWindow(panel) }
        panel?.orderOut(nil)
        panel = nil
        let done = onClose
        onClose = {}
        done()
    }
}

/// Takes clicks while the person's app keeps focus.
final class ClickThroughPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

struct TourEndCardView: View {
    let openMasko: () -> Void
    let openGitHub: () -> Void
    let close: () -> Void
    let hover: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(CansonCeremony.panel)
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(OverlayStyle.orange))
                Text("Your own mascot")
                    .font(MaskoType.label)
                    .foregroundStyle(OverlayStyle.textPrimary)
                Spacer()
                Button(action: close) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(OverlayStyle.textHint)
                }
                .buttonStyle(.plain)
            }
            Text("Add the Masko connector to your agent and ask it to make one. Ideas for me? I'm open source.")
                .font(MaskoType.body)
                .foregroundStyle(OverlayStyle.textMuted)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button(action: openMasko) {
                    Text("Show me how")
                        .font(MaskoType.label)
                        .foregroundStyle(CansonCeremony.panel)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(OverlayStyle.orange)
                        .clipShape(RoundedRectangle(cornerRadius: Constants.cornerRadiusSmall, style: .continuous))
                }
                .buttonStyle(.plain)
                Button("GitHub", action: openGitHub)
                    .buttonStyle(OverlayGhostButtonStyle())
                Spacer()
                Button("Done", action: close)
                    .buttonStyle(.plain)
                    .font(MaskoType.metadata)
                    .foregroundStyle(OverlayStyle.textHint)
            }
        }
        .padding(14)
        .frame(width: 300, alignment: .leading)
        .cansonCard()
        .onHover(perform: hover)
    }
}
