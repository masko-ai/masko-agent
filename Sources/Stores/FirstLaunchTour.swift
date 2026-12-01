import AppKit
import AudioToolbox
import CoreAudio
import SwiftUI

/// The first-launch tour: the mascot arrives, opens its own menu, points at
/// each button while it says what it does, opens Connect, then explains how
/// to make your own mascot. It plays once per Mac.
///
/// The canvas holds every clip; each step fires one `action::tour…` input
/// and waits for its edge to finish, so a step never starts mid-clip. A
/// menu button lights up the moment the clip that turns the mascot toward
/// it starts, which keeps the pointing and the menu in step. Any mascot
/// whose canvas has `action::tourArrive` gets the tour.
@MainActor
final class FirstLaunchTour {
    static let doneKey = "firstLaunchTourDone"
    static let arriveInput = "action::tourArrive"
    /// Held for the whole tour at the agent-move priority, above agent work.
    static let holdInput = "action::tourActive"
    static let connectPage = URL(string: "https://masko.ai/docs/mcp")!
    static let githubPage = URL(string: "https://github.com/masko-ai/masko-agent")!

    /// True when the canvas has the tour's clips.
    static func canRun(_ config: MaskoAnimationConfig) -> Bool {
        config.inputs?.contains { $0.name == arriveInput } == true
    }

    /// `MASKO_AGENT_TOUR=always` replays it on every launch, for testing.
    static var shouldRun: Bool {
        if ProcessInfo.processInfo.environment["MASKO_AGENT_TOUR"] == "always" { return true }
        return !UserDefaults.standard.bool(forKey: doneKey)
    }

    struct Step {
        let input: String
        let edge: String
        /// Text shown beside the mascot, by seconds into the clip.
        var captions: [(Double, String)] = []
        /// Work done at a time into the clip, such as lighting a button.
        var cues: [(Double, @MainActor () -> Void)] = []
    }

    private weak var store: AppStore?
    private weak var overlay: OverlayManager?
    private let caption = TourCaptionPanel()
    private var skipped = false
    private var task: Task<Void, Never>?
    private var connectOutcome: AgentConnectionOutcome?
    private var endCard: TourEndCard?

    init(store: AppStore, overlay: OverlayManager) {
        self.store = store
        self.overlay = overlay
        caption.store = store
        caption.onSkip = { [weak self] in self?.skip() }
        caption.onOpen = { url in NSWorkspace.shared.open(url) }
    }

    func start() {
        task = Task { [weak self] in await self?.run() }
    }

    func skip() {
        skipped = true
        finish()
    }

    /// The person chose an agent in the Connect level during the tour.
    func agentConnectionFinished(_ outcome: AgentConnectionOutcome) {
        connectOutcome = outcome
    }

    // MARK: - The script

    private func run() async {
        // The new mascot's canvas must be playing before the arrival fires.
        for _ in 0..<200 {
            if let runtime = overlay?.currentPlayerRuntime,
               runtime.prepared.config.inputs?.contains(where: { $0.name == Self.arriveInput }) == true,
               runtime.clipClock != nil { break }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        try? await Task.sleep(nanoseconds: 500_000_000)
        // The tour comes first: agent activity waits until it ends.
        store?.publishAgentInput(Self.holdInput, value: true)
        defer { store?.publishAgentInput(Self.holdInput, value: false) }
        // Ko talks the whole tour: on a muted or silent Mac (or with Ko
        // muted in the menu bar), ask for sound first and wait a little.
        if SystemOutputVolume.isMutedOrSilent() || SoundPreference.shared.isMuted {
            caption.setText(SoundPreference.shared.isMuted
                ? "I'm muted. Turn Mute off in my menu bar menu to hear me 🔊"
                : "Turn your sound on to hear me 🔊")
            for _ in 0..<40 where !skipped {
                try? await Task.sleep(nanoseconds: 250_000_000)
                if !SystemOutputVolume.isMutedOrSilent(), !SoundPreference.shared.isMuted { break }
            }
            store?.mascotSpeechSurface.clear(source: MaskoMCPAppHost.interactionSource)
            guard !skipped else { return }
        }
        // An empty screen, then the landing. From there the canvas plays
        // the whole tour as one chain, clip into clip, and stops only on
        // Connect to wait for the person; the app follows along.
        overlay?.setMascotWindowAlpha(0)
        let shortcut = store?.hotkeyManager.accessibilityGranted == true
            ? "Right-click me anytime, or tap Option twice, and this menu opens right up."
            : "Right-click me anytime, and this menu opens right up."
        let followed = await follow(input: "action::tourArrive", last: "tour-teamup", edges: [
            "tour-arrive": Step(input: "", edge: "", cues: [(0.0, { [weak self] in self?.overlay?.setMascotWindowAlpha(1) })]),
            "tour-hello": Step(input: "", edge: "", captions: [
                (0.0, "Ta-da! Hi, I'm Ko."),
                (3.0, "I live on your screen now, and I keep an eye on your AI agents.")
            ]),
            "tour-menu-intro": Step(input: "", edge: "", captions: [(0.0, "This is my control panel. Let me show you around.")],
                                    cues: [(0.2, { [weak self] in self?.openMenu() })]),
            "tour-to-p1": Step(input: "", edge: "", captions: [(0.0, "Here are all your agents: every session you have running, in one place.")],
                               cues: [(0.0, { [weak self] in self?.light(.sessions) })]),
            "tour-p1-p2": Step(input: "", edge: "", captions: [(0.0, "Connect links Claude Code, Codex, Cursor and Hermes.")],
                               cues: [(0.0, { [weak self] in self?.light(.connectMenu) })]),
            "tour-p2-p3": Step(input: "", edge: "", captions: [(0.0, "Change mascot gives me a brand new face. If you really must.")],
                               cues: [(0.0, { [weak self] in self?.light(.changeMascot) })]),
            "tour-p3-p4": Step(input: "", edge: "", captions: [(0.0, "Snooze puts me to sleep when you need some quiet time to focus.")],
                               cues: [(0.0, { [weak self] in self?.light(.snoozeMenu) })]),
            "tour-p4-p5": Step(input: "", edge: "", captions: [(0.0, "And Settings has the rest: my size, mute, hide me, or replay this tour.")],
                               cues: [(0.0, { [weak self] in self?.light(.settingsMenu) })]),
            "tour-p5-idle": Step(input: "", edge: "", captions: [(0.0, shortcut)]),
            "tour-teamup": Step(input: "", edge: "", captions: [
                (0.0, "Now let's team up."),
                (2.1, "Inside Connect are all the agents I know."),
                (4.9, "Which one do you use?")
            ], cues: [
                (0.0, { [weak self] in self?.light(.connectMenu) }),
                (2.1, { [weak self] in self?.openConnect() })
            ])
        ])
        overlay?.setMascotWindowAlpha(1)
        guard followed else { return }
        let connected = await waitForConnect(timeout: 30)
        guard !skipped else { return }
        closeMenu()
        if connected {
            guard await play(Step(input: "action::tourConnected", edge: "tour-connected", captions: [
                (0.0, "We're a team!"),
                (1.4, "When your agent works, I work."),
                (3.9, "When it needs you, I'll ask you right here.")
            ])) else { return }
        } else {
            guard await play(Step(input: "action::tourSkipped", edge: "tour-skipped", captions: [
                (0.0, "No rush."),
                (1.0, "Connect is in my menu whenever you're ready.")
            ])) else { return }
        }

        guard await play(Step(input: "action::tourEnding", edge: "tour-ending", captions: [
            (0.0, "Psst, one last thing."),
            (2.2, "I was made with Masko, and you can make your own mascot the same way."),
            (6.2, "Go to masko.ai and add the Masko connector to your agent."),
            (10.2, "Then just ask it: make me a mascot."),
            (14.4, "Any character you like, with its own moves."),
            (17.1, "Oh, and I'm open source."),
            (19.0, "Got an idea to make me better?"),
            (20.6, "Come share it on GitHub."),
            (22.2, "And if you ever get bored of me... I'll be fine."),
            (25.6, "Probably.")
        ], cues: [
            (6.2, { [weak self] in self?.caption.showLinks([("Open masko.ai", Self.connectPage)]) }),
            (17.1, { [weak self] in
                self?.caption.showLinks([("Open masko.ai", Self.connectPage), ("GitHub", Self.githubPage)])
            })
        ])) else { return }
        UserDefaults.standard.set(true, forKey: Self.doneKey)
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        store?.mascotSpeechSurface.clear(source: MaskoMCPAppHost.interactionSource)
        await offerLinks()
        store?.firstLaunchTour = nil
    }

    /// The closing card above the mascot, in the overlay cards' style:
    /// masko.ai and GitHub open in the browser; Done or the cross closes it.
    private func offerLinks() async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            let card = TourEndCard()
            endCard = card
            card.show(above: mascotFrame, parent: overlay?.mascotWindow) { [weak self] in
                self?.endCard = nil
                done.resume()
            }
        }
    }

    // MARK: - Playing a clip

    /// Fires the step's input, waits for its edge to start, runs its
    /// captions and cues on the clip's clock, and returns when it ends.
    /// False when the tour was skipped.
    private func play(_ step: Step) async -> Bool {
        guard !skipped, let store else { return false }
        store.publishAgentInput(step.input, value: true)
        var started = false
        for _ in 0..<160 where !skipped {
            if clock?.edgeId == step.edge { started = true; break }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        store.publishAgentInput(step.input, value: false)
        guard !skipped else { return false }
        guard started else {
            NSLog("[tour] \(step.edge) never started")
            return true
        }
        NSLog("[tour] start \(step.edge) at \(Date().timeIntervalSince1970)")
        var captions = step.captions
        var cues = step.cues
        while !skipped, let now = clock, now.edgeId == step.edge {
            let t = now.time
            while let next = captions.first, next.0 <= t {
                caption.setText(next.1)
                captions.removeFirst()
            }
            while let next = cues.first, next.0 <= t {
                next.1()
                cues.removeFirst()
            }
            if now.duration > 0, t >= now.duration { break }
            try? await Task.sleep(nanoseconds: 40_000_000)
        }
        // A cue or line set after the clip's real end still happens.
        captions.last.map { caption.setText($0.1) }
        cues.forEach { $0.1() }
        return !skipped
    }

    /// Holds `input` until the canvas starts one of `edges`, then follows
    /// the clips the canvas chains by itself, running each one's captions
    /// and cues on its own clock, until `last` ends.
    private func follow(input: String, last: String, edges: [String: Step]) async -> Bool {
        guard !skipped, let store else { return false }
        store.publishAgentInput(input, value: true)
        var released = false
        var current: String?
        var captions: [(Double, String)] = []
        var cues: [(Double, @MainActor () -> Void)] = []
        var sawLast = false
        let deadline = Date().addingTimeInterval(120)
        var lastSend = Date()
        while !skipped, Date() < deadline {
            // An input sent while the mascot finished something else can be
            // spent without starting a clip: send it again.
            if !released, Date().timeIntervalSince(lastSend) > 5 {
                store.publishAgentInput(input, value: false)
                store.publishAgentInput(input, value: true)
                lastSend = Date()
            }
            let now = clock
            let edge = now?.edgeId
            if edge != current {
                if sawLast, current == last { break }
                cues.forEach { $0.1() }
                current = edge
                if let edge, let step = edges[edge] ?? (edge == last ? Step(input: "", edge: "") : nil) {
                    if !released { store.publishAgentInput(input, value: false); released = true }
                    NSLog("[tour] start \(edge) at \(Date().timeIntervalSince1970)")
                    captions = step.captions
                    cues = step.cues
                    if edge == last { sawLast = true }
                } else {
                    captions = []
                    cues = []
                }
            }
            if let t = now?.time {
                while let next = captions.first, next.0 <= t { caption.setText(next.1); captions.removeFirst() }
                while let next = cues.first, next.0 <= t { next.1(); cues.removeFirst() }
            }
            if sawLast, let now, now.edgeId == last, now.duration > 0, now.time >= now.duration { break }
            // The mascot may first finish what it was doing (an agent's
            // working loop) before the first clip can start.
            if !released, Date() > deadline.addingTimeInterval(-95) {
                store.publishAgentInput(input, value: false); released = true
                NSLog("[tour] \(input) never started a clip")
                return true
            }
            try? await Task.sleep(nanoseconds: 40_000_000)
        }
        if !released { store.publishAgentInput(input, value: false) }
        return !skipped
    }

    private var clock: MascotPlayerRuntime.ClipClock? {
        overlay?.currentPlayerRuntime?.clipClock
    }

    private var mascotFrame: NSRect? { overlay?.mascotPanelFrame }

    // MARK: - The menu

    private func openMenu() {
        guard let store else { return }
        if !store.appMenuStore.isActive { store.openAppMenu(trigger: .rightClick) }
        store.appMenuStore.isGuided = true
    }

    private func light(_ item: AppMenuItem) {
        guard let store else { return }
        if !store.appMenuStore.isActive { openMenu() }
        if let index = store.appMenuStore.items.firstIndex(of: item) {
            store.appMenuStore.selectIndex(index)
        }
    }

    private func openConnect() {
        guard let store else { return }
        Task { await store.showConnectLevel(page: 0, replacingLevel: false) }
    }

    private func closeMenu() {
        guard let store, store.appMenuStore.isActive else { return }
        store.appMenuStore.isGuided = false
        store.closeAppMenu()
    }

    private func waitForConnect(timeout: TimeInterval) async -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end, !skipped {
            if let outcome = connectOutcome { return outcome == .connected }
            // Closing the menu without choosing is a skip.
            if store?.appMenuStore.isActive != true {
                try? await Task.sleep(nanoseconds: 700_000_000)
                return connectOutcome == .connected
            }
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        return connectOutcome == .connected
    }

    private func finish() {
        task?.cancel()
        store?.publishAgentInput(Self.holdInput, value: false)
        closeMenu()
        caption.hide()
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
    var onSkip: () -> Void = {}
    var onOpen: (URL) -> Void = { _ in }

    func show(near _: NSRect?) {}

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

    func showLinks(_: [(String, URL)]) {}
    func keepLinksOnly() {}
    func hide() {}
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
            openMasko: { NSWorkspace.shared.open(FirstLaunchTour.connectPage) },
            openGitHub: { NSWorkspace.shared.open(FirstLaunchTour.githubPage) },
            close: { [weak self] in self?.close() },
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
                    Text("Open masko.ai")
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
