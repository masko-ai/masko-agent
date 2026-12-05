import Foundation

// MARK: - AppMenuItem

/// One chip of the quick actions dial, the single place for the mascot's
/// actions. The dial opens on Agents, Connect, Change mascot, Snooze and
/// Settings. Connect, Change mascot, Snooze, Settings and Size (in
/// Settings) open a level of their own (`opensLevel`), with Back to return.
enum AppMenuItem: Identifiable, Equatable {
    /// The agents running on this Mac, in the session list next to the mascot.
    case sessions
    /// Opens the agents Masko can connect.
    case connectMenu
    /// One agent and whether it is connected; choosing it connects or
    /// disconnects it.
    case agent(AgentConnectionTarget, AgentConnectionStatus)
    /// The next page of agents, when they do not fit on one level.
    case moreAgents(page: Int)
    /// Opens the mascots on this Mac.
    case changeMascot
    /// Opens the snooze lengths.
    case snoozeMenu
    /// Opens the mascot sizes.
    case sizeMenu
    /// Opens Settings: Size, Mute, Hide, Replay the tour, your own mascot
    /// and Quit.
    case settingsMenu
    /// Mutes or unmutes the mascot; `isMuted` is the state now.
    case mute(isMuted: Bool)
    /// Turns the mascot off until it is shown again from the menu bar.
    case hideMascot
    /// Plays the first-launch tour again.
    case replayTour
    /// Makes the mascot talk about the latest update (`WhatsNewTalk`).
    case whatsNew
    /// Opens masko.ai to make your own mascot with the Masko connector.
    case ownMascot
    /// Quits Masko Agent.
    case quit
    /// One mascot on this Mac; picking it puts it on the desk.
    case mascot(id: UUID, name: String, thumbnailURL: URL?, isActive: Bool)
    /// The next page of mascots, when they do not fit on one level.
    case moreMascots(page: Int)
    /// Hides the mascot for `minutes`; 0 means until it is woken.
    case snooze(minutes: Int)
    /// One mascot size; `isCurrent` marks the size it has now.
    case size(OverlaySize, isCurrent: Bool)
    /// Shows a drag handle on the mascot to pick any size; `isCurrent`
    /// marks a saved size that is none of the presets.
    /// Returns to the level before.
    case back

    /// The snooze lengths, the same choices the right-click menu had.
    static let snoozeMinutes = [15, 30, 60, 120, 0]

    /// How many mascots one level shows, so the chips stay in an arc
    /// above the mascot at every size.
    static let mascotsPerPage = 5
    /// The same limit for agents: Back, five agents and More.
    static let agentsPerPage = 5

    var id: String {
        switch self {
        case .sessions: return "builtin:sessions"
        case .connectMenu: return "builtin:connectMenu"
        case let .agent(target, _): return "agent:\(target.rawValue)"
        case let .moreAgents(page): return "agents:more:\(page)"
        case .changeMascot: return "builtin:changeMascot"
        case .snoozeMenu: return "builtin:snoozeMenu"
        case .sizeMenu: return "builtin:sizeMenu"
        case .settingsMenu: return "builtin:settingsMenu"
        case .mute: return "settings:mute"
        case .hideMascot: return "settings:hide"
        case .replayTour: return "settings:replayTour"
        case .whatsNew: return "settings:whatsNew"
        case .ownMascot: return "settings:ownMascot"
        case .quit: return "settings:quit"
        case let .mascot(id, _, _, _): return "mascot:\(id.uuidString)"
        case let .moreMascots(page): return "mascots:more:\(page)"
        case let .snooze(minutes): return "snooze:\(minutes)"
        case let .size(size, _): return "size:\(size.rawValue)"
        case .back: return "builtin:back"
        }
    }

    /// The label shown under the dial when this item is selected.
    var title: String {
        switch self {
        case .sessions: return "Agents"
        case .connectMenu: return "Connect"
        case let .agent(target, status): return "\(target.displayName): \(status.label)"
        case .moreAgents: return "More agents"
        case .changeMascot: return "Change mascot"
        case .snoozeMenu: return "Snooze"
        case .sizeMenu: return "Size"
        case .settingsMenu: return "Settings"
        case let .mute(isMuted): return isMuted ? "Unmute" : "Mute"
        case .hideMascot: return "Hide"
        case .replayTour: return "Replay the tour"
        case .whatsNew: return "What's new"
        case .ownMascot: return "Make your own mascot"
        case .quit: return "Quit"
        case let .mascot(_, name, _, _): return name
        case .moreMascots: return "More mascots"
        case let .snooze(minutes): return Self.snoozeTitle(minutes: minutes)
        case let .size(size, _): return Self.sizeTitle(size)
        case .back: return "Back"
        }
    }

    /// What the chip draws.
    enum ChipContent: Equatable {
        case symbol(String)
        case text(String)
        /// A mascot's picture, with its first letter while it loads.
        case thumbnail(URL?, fallback: String)
        /// An agent's logo (its short name when the logo is missing) with a
        /// dot for its connection.
        case agent(String, AgentConnectionStatus, logo: String)
    }

    var chipContent: ChipContent {
        switch self {
        case .sessions: return .symbol("rectangle.stack")
        case .connectMenu: return .symbol("powerplug.fill")
        case let .agent(target, status): return .agent(Self.agentChipText(target), status, logo: "agent-logo-\(target.rawValue)")
        case .moreAgents: return .symbol("ellipsis")
        case .changeMascot: return .symbol("person.2.fill")
        case .snoozeMenu: return .symbol("moon.zzz.fill")
        case .sizeMenu: return .symbol("arrow.up.left.and.arrow.down.right")
        case .settingsMenu: return .symbol("gearshape.fill")
        case let .mute(isMuted): return .symbol(isMuted ? "speaker.wave.2.fill" : "speaker.slash.fill")
        case .hideMascot: return .symbol("eye.slash.fill")
        case .replayTour: return .symbol("play.fill")
        case .whatsNew: return .symbol("megaphone.fill")
        case .ownMascot: return .symbol("sparkles")
        case .quit: return .symbol("power")
        case let .mascot(_, name, thumbnailURL, _):
            return .thumbnail(thumbnailURL, fallback: String(name.prefix(1)).uppercased())
        case .moreMascots: return .symbol("ellipsis")
        case let .snooze(minutes): return minutes == 0 ? .symbol("infinity") : .text(Self.snoozeChipText(minutes: minutes))
        case let .size(size, _): return .text(Self.sizeChipText(size))
        case .back: return .symbol("chevron.backward")
        }
    }

    /// The mascot on the desk, or the size it has now: the chip shows a ring.
    var isCurrent: Bool {
        switch self {
        case let .mascot(_, _, _, isActive): return isActive
        case let .size(_, isCurrent): return isCurrent
        default: return false
        }
    }

    /// True when choosing the item changes the dial's level instead of
    /// acting and closing it.
    var opensLevel: Bool {
        switch self {
        case .connectMenu, .moreAgents, .changeMascot, .snoozeMenu, .sizeMenu, .settingsMenu, .moreMascots, .back: return true
        case .sessions, .agent, .mascot, .snooze, .size, .mute, .hideMascot, .replayTour, .whatsNew, .ownMascot, .quit: return false
        }
    }

    var analyticsKind: String {
        switch self {
        case .sessions, .connectMenu, .changeMascot, .snoozeMenu, .sizeMenu, .settingsMenu, .back: return "builtin"
        case .mute, .hideMascot, .replayTour, .whatsNew, .ownMascot, .quit: return "settings"
        case .agent, .moreAgents: return "agent"
        case .mascot, .moreMascots: return "mascot"
        case .snooze: return "snooze"
        case .size: return "size"
        }
    }

    var analyticsAction: String {
        switch self {
        case .sessions: return "sessions"
        case .connectMenu: return "connect_menu"
        case let .agent(_, status): return status == .connected ? "disconnect_agent" : "connect_agent"
        case .moreAgents: return "more_agents"
        case .changeMascot: return "change_mascot"
        case .snoozeMenu: return "snooze_menu"
        case .sizeMenu: return "size_menu"
        case .settingsMenu: return "settings_menu"
        case let .mute(isMuted): return isMuted ? "unmute" : "mute"
        case .hideMascot: return "hide_mascot"
        case .replayTour: return "replay_tour"
        case .whatsNew: return "whats_new"
        case .ownMascot: return "own_mascot"
        case .quit: return "quit"
        case .mascot: return "use_mascot"
        case .moreMascots: return "more_mascots"
        case let .snooze(minutes): return minutes == 0 ? "snooze_indefinite" : "snooze_\(minutes)m"
        case let .size(size, _): return "size_\(size.analyticsName)"
        case .back: return "back"
        }
    }

    /// Closed keys only: never a mascot's name.
    var analyticsProperties: [String: Any] {
        var properties: [String: Any] = [
            "item_kind": analyticsKind,
            "action": analyticsAction,
        ]
        switch self {
        case .mascot, .moreMascots:
            break
        default:
            properties["title"] = title
        }
        if case let .snooze(minutes) = self {
            properties["minutes"] = minutes
        }
        if case let .agent(target, status) = self {
            properties["app_id"] = target.rawValue
            properties["agent_status"] = status.rawValue
        }
        if case let .size(size, _) = self {
            properties["size_pixels"] = size.rawValue
        }
        return properties
    }

    static func snoozeTitle(minutes: Int) -> String {
        switch minutes {
        case 0: return "Until I wake it"
        case 60: return "1 hour"
        case let m where m % 60 == 0: return "\(m / 60) hours"
        default: return "\(minutes) minutes"
        }
    }

    static func snoozeChipText(minutes: Int) -> String {
        minutes % 60 == 0 ? "\(minutes / 60)h" : "\(minutes)m"
    }

    static func sizeTitle(_ size: OverlaySize) -> String {
        switch size {
        case .small: return "Small"
        case .medium: return "Medium"
        case .large: return "Large"
        case .extraLarge: return "Extra large"
        case .huge: return "Huge"
        }
    }

    static func sizeChipText(_ size: OverlaySize) -> String {
        switch size {
        case .small: return "S"
        case .medium: return "M"
        case .large: return "L"
        case .extraLarge: return "XL"
        case .huge: return "XXL"
        }
    }

    static func agentChipText(_ target: AgentConnectionTarget) -> String {
        switch target {
        case .claudeCode: return "CC"
        case .codex: return "Cx"
        case .cursor: return "Cu"
        case .kimiCode: return "Ki"
        case .grokBuild: return "Gk"
        case .openCode: return "OC"
        case .hermes: return "He"
        }
    }

    /// Back, one page of agents in `AgentConnectionTarget` order (the menu
    /// bar's order) and, when they do not fit, More. An agent whose state is
    /// not read yet shows as not connected. Pure.
    static func connectLevel(
        states: [AgentConnectionTarget: AgentConnectionState],
        page: Int
    ) -> [AppMenuItem] {
        let agents = AgentConnectionTarget.allCases.map { target in
            AppMenuItem.agent(target, states[target]?.status ?? .notConnected)
        }
        let pageCount = max(1, (agents.count + agentsPerPage - 1) / agentsPerPage)
        let page = min(max(0, page), pageCount - 1)
        let slice = agents.dropFirst(page * agentsPerPage).prefix(agentsPerPage)
        let more: [AppMenuItem] = pageCount > 1 ? [.moreAgents(page: (page + 1) % pageCount)] : []
        return [.back] + slice + more
    }

    /// Back, then the snooze lengths; the first length is selected.
    /// Settings: Back, Size, Mute, Hide, What's new (when the mascot has a
    /// talk) or else Replay the tour (when it has one), your own mascot and
    /// Quit. Seven chips at most, like Connect: with a talk, the tour is
    /// replayed from the menu bar.
    static func settingsLevel(isMuted: Bool, canReplayTour: Bool, hasWhatsNew: Bool = false) -> [AppMenuItem] {
        [.back, .sizeMenu, .mute(isMuted: isMuted), .hideMascot]
            + (hasWhatsNew ? [.whatsNew] : canReplayTour ? [.replayTour] : [])
            + [.ownMascot, .quit]
    }

    static func snoozeLevel() -> [AppMenuItem] {
        [.back] + snoozeMinutes.map { .snooze(minutes: $0) }
    }

    /// Back, then the sizes; the size the mascot has now is marked. Any
    /// other size comes from the drag handle shown while this level is open.
    static func sizeLevel(currentPixels: Int) -> [AppMenuItem] {
        [.back] + OverlaySize.allCases.map { .size($0, isCurrent: $0.rawValue == currentPixels) }
    }

    /// Back, one page of mascots and, when they do not fit, More (which
    /// wraps to the first page after the last). Pure.
    static func mascotLevel(_ mascots: [AppMenuItem], page: Int) -> [AppMenuItem] {
        let pageCount = max(1, (mascots.count + mascotsPerPage - 1) / mascotsPerPage)
        let page = min(max(0, page), pageCount - 1)
        let slice = mascots.dropFirst(page * mascotsPerPage).prefix(mascotsPerPage)
        let more: [AppMenuItem] = pageCount > 1 ? [.moreMascots(page: (page + 1) % pageCount)] : []
        return [.back] + slice + more
    }
}

// MARK: - Analytics keys

/// What opened the ring, the `trigger` of `desktop_radial_menu_opened`.
enum AppMenuOpenTrigger: String, CaseIterable {
    case doubleTap = "double_tap"
    case rightClick = "right_click"
}

/// How a wedge was chosen, the `input` of `desktop_radial_menu_action_selected`.
enum AppMenuSelectionInput: String, CaseIterable {
    case pointer, keyboard
}

// MARK: - AppMenuStore

/// Observable state for the radial app menu opened by double-tap Option (⌥⌥).
///
/// Modeled on ``SessionSwitcherStore``: an active flag, a wrapped selection
/// index, an auto-dismiss timer, and a `confirm()` that returns the selected
/// item. `AppStore.activateMenuItem(_:)` acts on the confirmed item; the
/// ``AppRadialMenuView`` renders it.
@Observable
@MainActor
final class AppMenuStore {
    nonisolated static let surfaceDefinition = MaskoSurfaceDefinition(
        id: "host.app-menu",
        archetype: .space,
        keyboardPolicy: .modal,
        cardinality: .one,
        shortcutScope: .modal,
        shortcuts: [
            .next, .previous, .confirm, .exit,
            .unmodifiedNavigation, .unmodifiedConfirm, .unmodifiedExit,
            .confirmOnDoubleTap
        ]
    )
    private nonisolated static let attentionPriority: Double = 90
    private(set) var isActive = false
    private(set) var selectedIndex: Int = 0
    private(set) var items: [AppMenuItem] = []
    /// Number of notification toasts/cards hidden behind the menu while it is
    /// open (snapshotted at open time). Shown as a small "N waiting" badge so
    /// nothing feels lost while the menu has focus.
    private(set) var hiddenCount: Int = 0
    private var openedAt: Date?
    /// The levels under the current one, each with the selection it had,
    /// so Back returns where the person was. Empty on the first level.
    private var levelStack: [(items: [AppMenuItem], selectedIndex: Int)] = []

    /// True while a level opened from the first one shows.
    var canGoBack: Bool { !levelStack.isEmpty }

    /// Called when an item is activated (keyboard confirm or wedge tap).
    /// AppStore wires this to `activateMenuItem(_:)`.
    var onConfirm: ((AppMenuItem) -> Void)?
    /// Called when auto-dismiss fires so presentation and arbitration refresh.
    var onAutoDismiss: (() -> Void)?
    /// Opens the ring the way ⌥⌥ does, from another trigger (a right-click
    /// on the mascot). AppStore wires it to the same open path.
    var onOpenRequest: ((AppMenuOpenTrigger) -> Void)?
    @ObservationIgnored var track: (AnalyticsEvent, [String: Any]) -> Void = { event, properties in
        AnalyticsService.shared.track(event, properties: properties)
    }
    private var autoDismissTask: Task<Void, Never>?
    /// The pointer is over the open dial: someone reading the choices is not
    /// idle, so the dial never closes by itself then.
    private(set) var isPointerInside = false
    /// The first-launch tour is showing the dial: it never closes by itself
    /// then, as while the pointer is over it.
    var isGuided = false
    /// What the mascot is saying during the tour, shown under the ring in
    /// place of the speech bubble the dial hides.
    var guideCaption: String?
    /// The item that asks to be chosen, by `AppMenuItem.id`: What's new
    /// while the mascot has a talk the person has not heard. Its chip
    /// pulses in the ring.
    var attentionItemID: String?

    func setPointerInside(_ inside: Bool) {
        isPointerInside = inside
        if isActive { resetAutoDismissTimer() }
    }
    private var lastInteractionAt: Date?

    var surfaceParticipation: MaskoSurfaceParticipation? {
        guard isActive else { return nil }
        return MaskoSurfaceParticipation(
            definition: Self.surfaceDefinition,
            attention: MaskoSurfaceAttention(
                mode: .interrupt,
                priority: Self.attentionPriority
            )
        )
    }

    /// Nonisolated so this can be used as a default-argument value for the
    /// `@MainActor` overlay context structs (default args evaluate in a
    /// nonisolated context). Only sets stored defaults, so it is actor-safe.
    nonisolated init() {}

    /// Opens the ring. Opening it while it is open replaces its items and
    /// sends nothing: the first open was already recorded.
    func open(
        items: [AppMenuItem],
        waiting: Int = 0,
        trigger: AppMenuOpenTrigger = .doubleTap
    ) {
        guard !items.isEmpty else { return }
        let wasActive = isActive
        if wasActive {
            close(reason: "replaced")
        }
        self.items = items
        self.selectedIndex = 0
        self.hiddenCount = max(0, waiting)
        self.levelStack = []
        self.isActive = true
        self.openedAt = Date()
        self.lastInteractionAt = Date()
        resetAutoDismissTimer()
        guard !wasActive else { return }
        track(.radialMenuOpened, [
            "item_count": items.count,
            "hidden_notification_count": max(0, waiting),
            "items": items.map(\.analyticsAction),
            "trigger": trigger.rawValue,
        ])
    }

    /// Shows `items` as a new level over the current one, in the same open
    /// ring: one analytics session per open, and Back returns here.
    func push(items: [AppMenuItem], selectedIndex: Int = 0) {
        guard isActive, !items.isEmpty else { return }
        levelStack.append((self.items, self.selectedIndex))
        showLevel(items, selectedIndex: selectedIndex)
    }

    /// Replaces the current level (the next page of mascots), keeping what
    /// Back returns to.
    func replaceLevel(items: [AppMenuItem], selectedIndex: Int = 0) {
        guard isActive, !items.isEmpty else { return }
        showLevel(items, selectedIndex: selectedIndex)
    }

    /// Returns to the level before. False on the first level.
    @discardableResult
    func pop() -> Bool {
        guard isActive, let previous = levelStack.popLast() else { return false }
        showLevel(previous.items, selectedIndex: previous.selectedIndex)
        return true
    }

    private func showLevel(_ items: [AppMenuItem], selectedIndex: Int) {
        self.items = items
        self.selectedIndex = min(max(0, selectedIndex), items.count - 1)
        resetAutoDismissTimer()
    }

    /// Wrap selection one wedge counter-clockwise.
    func moveLeft() {
        guard isActive, !items.isEmpty else { return }
        selectedIndex = (selectedIndex - 1 + items.count) % items.count
        resetAutoDismissTimer()
    }

    /// Wrap selection one wedge clockwise.
    func moveRight() {
        guard isActive, !items.isEmpty else { return }
        selectedIndex = (selectedIndex + 1) % items.count
        resetAutoDismissTimer()
    }

    func selectIndex(_ index: Int) {
        guard isActive, index >= 0, index < items.count else { return }
        guard selectedIndex != index else {
            resetAutoDismissTimer()
            return
        }
        selectedIndex = index
        resetAutoDismissTimer()
    }

    var selectedItem: AppMenuItem? {
        guard isActive, selectedIndex >= 0, selectedIndex < items.count else { return nil }
        return items[selectedIndex]
    }

    /// Return the selected item, and close the menu unless the item opens
    /// a level (`AppMenuItem.opensLevel`). `input` says whether a wedge
    /// click (`pointer`) or a confirm key (`keyboard`) chose it.
    @discardableResult
    func confirm(input: AppMenuSelectionInput = .keyboard) -> AppMenuItem? {
        guard isActive else { return nil }
        let item = selectedItem
        if let item {
            var properties = item.analyticsProperties
            properties["item_count"] = items.count
            properties["hidden_notification_count"] = hiddenCount
            properties["time_to_select_ms"] = selectionDurationMs()
            properties["input"] = input.rawValue
            properties["level"] = levelStack.count
            track(.radialMenuActionSelected, properties)
        }
        if item?.opensLevel != true {
            close(reason: "selected")
        }
        return item
    }

    /// Select an index then immediately confirm (wedge tap/click).
    func tapConfirm(index: Int) {
        guard isActive, index >= 0, index < items.count else { return }
        selectedIndex = index
        if let item = confirm(input: .pointer) {
            onConfirm?(item)
        }
    }

    func close() {
        close(reason: "closed")
    }

    /// A pointer action outside the radial menu dismisses its presentation but
    /// must not consume the click intended for the window underneath.
    func dismissFromOutsideClick() {
        guard isActive else { return }
        close(reason: "outside_click")
        onAutoDismiss?()
    }

    private func close(reason: String) {
        guideCaption = nil
        if isActive { print("[masko-agent] quick actions closed: \(reason)") }
        isPointerInside = false
        // A reopen ("replaced") is not a dismissal: the ring stays up.
        let shouldTrackDismissal = isActive && reason != "selected" && reason != "replaced"
        let durationMs = selectionDurationMs()
        autoDismissTask?.cancel()
        autoDismissTask = nil
        isActive = false
        if shouldTrackDismissal {
            track(.radialMenuDismissed, [
                "reason": reason,
                "item_count": items.count,
                "hidden_notification_count": hiddenCount,
                "open_duration_ms": durationMs,
            ])
        }
        items = []
        selectedIndex = 0
        hiddenCount = 0
        levelStack = []
        openedAt = nil
        lastInteractionAt = nil
    }

    private func selectionDurationMs() -> Int {
        guard let openedAt else { return 0 }
        return max(0, Int(Date().timeIntervalSince(openedAt) * 1000))
    }

    /// Auto-dismiss after 5 seconds of no interaction to prevent stuck keyboard
    /// capture - the same guard SessionSwitcherStore uses.
    private func resetAutoDismissTimer() {
        lastInteractionAt = Date()
        guard autoDismissTask == nil else { return }
        autoDismissTask = Task { [weak self] in
            var wait = IdleAutoDismiss.delay
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                guard !Task.isCancelled else { return }
                let next: TimeInterval? = await MainActor.run {
                    guard let self, self.isActive else { return nil }
                    // Someone reading the dial is not idle: look again later.
                    guard !self.isPointerInside, !self.isGuided else { return IdleAutoDismiss.delay }
                    if let left = IdleAutoDismiss.remaining(since: self.lastInteractionAt, now: Date()) {
                        return left
                    }
                    self.close(reason: "auto_dismiss")
                    self.onAutoDismiss?()
                    return nil
                }
                guard let next else { return }
                wait = next
            }
        }
    }
}

/// The idle rule of the session switcher and the quick actions menu: they
/// close by themselves `delay` seconds after the last interaction.
enum IdleAutoDismiss {
    static let delay: TimeInterval = 5.0

    /// Seconds still to wait at `now`, or nil when the surface closes now.
    /// A check that wakes early waits only the rest, so the close comes
    /// `delay` after the last interaction, never a whole period later.
    static func remaining(since lastInteractionAt: Date?, now: Date) -> TimeInterval? {
        guard let lastInteractionAt else { return nil }
        let left = delay - now.timeIntervalSince(lastInteractionAt)
        return left > 0 ? left : nil
    }
}

/// Semantic commands owned by the app-menu surface. Keyboard matching and
/// visibility selection remain in the shared surface pipeline.
@MainActor
final class MaskoAppMenuSurfaceCommandHandler {
    private weak var store: AppMenuStore?
    private let activate: (AppMenuItem) -> Void
    private let close: () -> Void

    init(
        store: AppMenuStore,
        activate: @escaping (AppMenuItem) -> Void,
        close: @escaping () -> Void
    ) {
        self.store = store
        self.activate = activate
        self.close = close
    }

    var surfaceCommandRegistration: MaskoSurfaceCommandRegistration {
        MaskoSurfaceCommandRegistration(
            definition: AppMenuStore.surfaceDefinition,
            // The registration owns its command handler for exactly as long as
            // the registry owns the route. The handler itself keeps only weak
            // references to UI state, so this does not retain AppStore.
            handler: { [self] in handle($0) }
        )
    }

    func handle(_ command: MaskoSurfaceCommand) -> Bool {
        guard let store, store.isActive else { return false }
        switch command {
        case .next:
            store.moveRight()
        case .previous:
            store.moveLeft()
        case .confirm:
            guard let item = store.confirm() else {
                close()
                return true
            }
            if !item.opensLevel { close() }
            activate(item)
        case .exit:
            // Esc steps back a level first, then closes the dial.
            if !store.pop() { close() }
        default:
            return false
        }
        return true
    }
}
