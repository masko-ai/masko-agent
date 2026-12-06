import AppKit

/// When a conversation in the Claude app waits for the person's approval,
/// the mascot can ask whether to go there ("Claude Code needs your OK in
/// ‹title›. Go there?"). On yes it opens that conversation and walks over to
/// point at it. It never answers the approval: that stays on the approval
/// card.
///
/// Off unless the person turns it on (`approvalGuideEnabled`). It was on
/// for everyone, and a person who approves all day got a second card to
/// dismiss after every approval, on top of the approval card, which already
/// answers the request and jumps to the session.
///
/// Never for a session in a terminal: there is no row to point at.
///
/// Performance: one settings read a second while it is off; while it is on,
/// one look at the waiting approvals a second and nothing else until one
/// appears.
@MainActor
final class ApprovalGuide {
    static let defaultsKey = "approvalGuideEnabled"
    static var isEnabled: Bool { isEnabled(in: .standard) }

    /// Off when the person never chose. Pure.
    static func isEnabled(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: defaultsKey) as? Bool ?? false
    }

    private weak var store: AppStore?
    private let host: MaskoMCPAppHost
    private var seen: Set<UUID> = []
    private var timer: Timer?
    private var isGuiding = false

    init(store: AppStore, host: MaskoMCPAppHost) {
        self.store = store
        self.host = host
    }

    func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    private func tick() {
        guard Self.isEnabled, !isGuiding, let store else { return }
        let approvals = store.controlInteractionSurface.activeApprovals
        seen.formIntersection(approvals.map(\.id))
        guard let next = approvals.first(where: { !seen.contains($0.id) && $0.sessionId != nil }) else { return }
        seen.insert(next.id)
        guard let session = store.sessionStore.sessions.first(where: { $0.id == next.sessionId }) else { return }
        guard Self.asks(for: session) else { return }
        isGuiding = true
        Task { @MainActor in
            await guide(to: session)
            isGuiding = false
        }
    }

    /// Whether an approval in this session gets the "Go there?" question:
    /// only a conversation in the Claude app. Hermes is answered on its own
    /// card and often runs on another computer, and a terminal session has
    /// nothing to point at. Pure.
    static func asks(for session: AgentSession) -> Bool {
        session.agentSource != .hermes && session.hostSessionId != nil
    }

    private func guide(to session: AgentSession) async {
        let agent = AgentConnectionTarget(source: session.agentSource)?.displayName ?? "An agent"
        let title = session.title ?? session.projectName ?? "a session"
        let answer = await host.ask(
            question: "\(agent) needs your OK in “\(title)”. Go there?",
            options: ["Go there", "Later"], timeout: 60, askedBy: agent
        )
        guard case .answered("Go there") = answer else { return }
        IDETerminalFocus.focusSession(session)
        // The conversation takes a moment to come to the front.
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        guard let target = Self.target(for: session) else { return }
        let animations = host.moves()?.animations ?? []
        if let point = ["pointRight", "pointLeft"].first(where: animations.contains) ?? animations.first(where: { $0.lowercased().contains("point") }) {
            _ = await host.performMascot(point, at: target, part: nil, moment: nil, seconds: 5)
        } else {
            _ = await host.moveMascot(to: target)
        }
    }

    /// Where the session is on screen: its row in the Claude app's sidebar,
    /// found by its title. Nil when it is not visible.
    static func target(for session: AgentSession) -> CGPoint? {
        guard session.hostSessionId != nil, let title = session.title, !title.isEmpty else { return nil }
        guard case let .success(found) = ScreenElementFinder.find(String(title.prefix(28)), in: "Claude") else { return nil }
        return found.first?.center
    }
}
