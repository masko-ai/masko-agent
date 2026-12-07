import Foundation

/// "What's new": the mascot tells the person about the latest update, in a
/// talking clip of its own canvas. The app knows nothing about one update:
/// it starts the talk and shows the clip's captions, as it does for the
/// tour. The canvas owns the words, the voice and the animation, so a new
/// release of the canvas brings a new talk with no app update.
///
/// A canvas has a talk when it declares the input `action::whatsNew`: a
/// clip that starts on it, with `captions`, and whatever clips it chains
/// through poses named `whatsNew…`, until one lands on another pose.
/// `action::whatsNewActive` is held for the rest of the talk, as the tour
/// holds `action::tourActive`: every later link waits on it, so each clip
/// starts the moment the last one ends and agent activity waits.
///
/// The person starts it from the quick actions. Until they have heard the
/// talk the canvas carries now, "What's new" sits on the dial's first ring;
/// afterwards it stays in Settings.
/// Performance: nothing until it is started; then one 40 ms poll of the
/// player's clip clock while the mascot talks.
@MainActor
final class WhatsNewTalk {
    static let input = "action::whatsNew"
    static let holdInput = "action::whatsNewActive"
    private static let heardKey = "whatsNewHeardTalk"

    /// True when the canvas has a talk.
    static func canPlay(_ config: MaskoAnimationConfig) -> Bool {
        config.inputs?.contains { $0.name == input } == true
    }

    /// A clip of the talk: started by the input, or moving through a
    /// `whatsNew…` pose. Pure.
    static func isTalkClip(_ edge: MaskoAnimationEdge) -> Bool {
        let inputs = (edge.conditions ?? []) + (edge.conditionGroups ?? []).flatMap { $0 }
        return inputs.contains { $0.input == input || $0.input == holdInput }
            || edge.source.hasPrefix("whatsNew") || edge.target.hasPrefix("whatsNew")
    }

    /// What tells one talk from the next: the clips it plays. A canvas that
    /// swaps its talk for a new one gets a new identity. Nil without a talk.
    /// Pure.
    static func identity(in config: MaskoAnimationConfig) -> String? {
        guard canPlay(config) else { return nil }
        let clips = config.edges.filter(isTalkClip)
            .map { $0.videos.hevc ?? $0.videos.webm ?? $0.id }
            .compactMap { URL(string: $0).map(VideoCache.cacheKey(for:)) ?? $0 }
            .sorted()
        return clips.isEmpty ? nil : clips.joined(separator: "+")
    }

    /// True while the canvas carries a talk the person has not heard.
    static func isUnheard(in config: MaskoAnimationConfig, defaults: UserDefaults = .app) -> Bool {
        guard let identity = identity(in: config) else { return false }
        return defaults.string(forKey: heardKey) != identity
    }

    static func markHeard(in config: MaskoAnimationConfig, defaults: UserDefaults = .app) {
        guard let identity = identity(in: config) else { return }
        defaults.set(identity, forKey: heardKey)
    }

    private weak var store: AppStore?
    private weak var overlay: OverlayManager?
    private let caption = TourCaptionPanel()
    private var task: Task<Void, Never>?

    init(store: AppStore, overlay: OverlayManager) {
        self.store = store
        self.overlay = overlay
        caption.store = store
    }

    func start() {
        task = Task { [weak self] in await self?.run() }
    }

    private func run() async {
        defer { store?.whatsNewTalk = nil }
        guard let store, let config = overlay?.currentPlayerRuntime?.prepared.config, Self.canPlay(config) else {
            return
        }
        let edges = Dictionary(config.edges.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        store.publishAgentInput(Self.input, value: true)
        defer {
            store.publishAgentInput(Self.input, value: false)
            store.publishAgentInput(Self.holdInput, value: false)
            caption.hide()
        }
        var started = false
        var current: String?
        var lines: [MaskoAnimationEdge.Caption] = []
        var lastSend = Date()
        let startDeadline = Date().addingTimeInterval(20)

        while !Task.isCancelled {
            let clock = overlay?.currentPlayerRuntime?.clipClock
            let playing = clock.flatMap { edges[$0.edgeId] }
            if playing?.id != current {
                // The talk is over when a clip that is not part of it starts.
                if started, playing.map(Self.isTalkClip) != true {
                    Self.markHeard(in: config)
                    AnalyticsService.shared.track(.whatsNewPlayed, properties: ["outcome": "finished"])
                    return
                }
                current = playing?.id
                if let edge = playing, Self.isTalkClip(edge) {
                    if !started {
                        started = true
                        // The start is spent: the hold takes its place for
                        // the rest of the talk (the player follows one of
                        // the talk's inputs at a time).
                        store.publishAgentInput(Self.input, value: false)
                        store.publishAgentInput(Self.holdInput, value: true)
                    }
                    lines = edge.captions ?? []
                }
            }
            if started, let time = clock?.time {
                while let next = lines.first, next.start <= time {
                    caption.setText(next.text)
                    lines.removeFirst()
                }
            }
            if !started {
                if Date() > startDeadline {
                    AnalyticsService.shared.track(.whatsNewPlayed, properties: ["outcome": "never_started"])
                    return
                }
                // A start sent while the mascot finished something else can
                // be spent without a clip: send it again.
                if Date().timeIntervalSince(lastSend) > 5 {
                    store.publishAgentInput(Self.input, value: false)
                    store.publishAgentInput(Self.input, value: true)
                    lastSend = Date()
                }
            }
            try? await Task.sleep(nanoseconds: 40_000_000)
        }
    }
}

extension AppStore {
    /// The mascot on the desk has a talk about the latest update. Not
    /// during the first-launch tour: the talk cannot start then, and a
    /// pulsing megaphone drew new people away from the tour to a button
    /// that did nothing.
    var canPlayWhatsNew: Bool {
        guard firstLaunchTour == nil,
              let config = overlayManager?.currentConfig, overlayManager?.isOverlayActive == true else { return false }
        return WhatsNewTalk.canPlay(config)
    }

    /// The mascot on the desk has a talk the person has not heard.
    var hasUnheardWhatsNew: Bool {
        guard canPlayWhatsNew, let config = overlayManager?.currentConfig else { return false }
        return WhatsNewTalk.isUnheard(in: config)
    }

    /// Makes the mascot talk about the latest update. Nothing while the
    /// tour or another talk runs.
    func playWhatsNew() {
        guard let overlayManager, canPlayWhatsNew, whatsNewTalk == nil, firstLaunchTour == nil else { return }
        let talk = WhatsNewTalk(store: self, overlay: overlayManager)
        whatsNewTalk = talk
        talk.start()
    }
}
