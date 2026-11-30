import AppKit
import Foundation
import XCTest
@testable import masko

/// Rules of permission cards and toasts: which events close which card, how
/// a card ends, what survives a restart and where the bubble sits.
@MainActor
final class CardPropertyTests: PropertySuite {
    private var sandbox: TestSandbox!
    private var notifications: NotificationStore!

    override func setUp() async throws {
        sandbox = TestSandbox()
        notifications = NotificationStore(storageDirectory: sandbox.directory)
    }

    override func tearDown() async throws {
        notifications.stopTimers()
        notifications = nil
        sandbox.cleanup()
    }

    private struct Card: Equatable {
        let session: String
        let agent: String?
        let toolUseId: String?
    }

    private func add(_ card: Card, run: String, command: String, source: String = "claude-code") -> UUID? {
        notifications.controlInteractionChannel.add(
            event: AgentEvent(
                hookEventName: "PermissionRequest", sessionId: card.session, toolName: "Bash",
                toolInput: ["command": AnyCodable(command)], toolUseId: card.toolUseId,
                source: source, agentId: card.agent
            ),
            transport: MockResponseTransport()
        )
    }

    private func clearCards() {
        for id in notifications.activeRequestNotificationIds {
            notifications.controlResponseResolver.silentRemove(id: id)
        }
    }

    // CARD-01 (masko-desktop 37472b1, 8360387, b2a9d41, 637ea59): matching by id missed cards without one; matching by session closed other subagents' cards.
    func testDismissalsCloseOnlyCardsOfTheirSessionAndAgentOrTheirToolUseId() {
        enum Dismissal { case agent(session: Int, agent: Int), toolUse(session: Int, id: Int) }
        let agents: [String?] = [nil, "sub-a", "sub-b"]
        forAll(runs: 200, generate: { g in
            (cards: g.array(1...8) { g in (session: g.int(0...2), agent: g.int(0...2), id: g.optional(0.6) { $0.int(0...3) }) },
             dismissals: g.array(1...6) { g -> Dismissal in
                 g.bool() ? .agent(session: g.int(0...2), agent: g.int(0...2)) : .toolUse(session: g.int(0...2), id: g.int(0...3))
             })
        }) { input in
            self.clearCards()
            let run = UUID().uuidString.prefix(6)
            var open: [UUID: Card] = [:]
            for (index, raw) in input.cards.enumerated() {
                let card = Card(session: "s\(raw.session)-\(run)", agent: agents[raw.agent], toolUseId: raw.id.map { "t\($0)" })
                if let id = self.add(card, run: String(run), command: "cmd-\(index)") { open[id] = card }
            }
            let lifecycle = self.notifications.controlInteractionLifecycle
            for dismissal in input.dismissals {
                let before = open
                switch dismissal {
                case let .agent(session, agent):
                    let sessionId = "s\(session)-\(run)"
                    lifecycle.dismissForAgent(sessionId: sessionId, agentId: agents[agent])
                    open = open.filter { !($0.value.session == sessionId && $0.value.agent == agents[agent]) }
                    try expectEqual(Set(self.notifications.activeRequestNotificationIds), Set(open.keys), "cards after \(dismissal)")
                case let .toolUse(session, id):
                    let sessionId = "s\(session)-\(run)"
                    lifecycle.dismissByToolUseId(sessionId: sessionId, toolUseId: "t\(id)")
                    let now = Set(self.notifications.activeRequestNotificationIds)
                    let closed = Set(before.keys).subtracting(now)
                    let candidates = before.filter { $0.value.session == sessionId && $0.value.toolUseId == "t\(id)" }
                    try expectEqual(closed.count, candidates.isEmpty ? 0 : 1, "cards closed by \(dismissal)")
                    try expect(closed.isSubset(of: Set(candidates.keys)), "\(dismissal) closed a card of another session or tool use")
                    open = open.filter { now.contains($0.key) }
                }
            }
        }
    }

    private func agentContext() -> AppRuntimeContext {
        let lifecycle = notifications.controlInteractionLifecycle
        return AppRuntimeContext(
            mascot: AppRuntimeMascotControl(publish: { _ in }, placeMascot: { _, _ in }, supportsInput: { _ in true }).context(for: "agent"),
            interactions: .noop,
            haptics: .noop,
            agent: AgentContext(
                sessions: .noop, tokens: .noop,
                permissions: AgentPermissionsContext(
                    cache: { lifecycle.cachePreToolUse(sessionId: $0, agentId: $1, toolName: $2, toolUseId: $3, command: $4) },
                    dismissByToolUseId: { lifecycle.dismissByToolUseId(sessionId: $0, toolUseId: $1) },
                    dismissForAgent: { lifecycle.dismissForAgent(sessionId: $0, agentId: $1) },
                    hasActivePermissionRequest: { lifecycle.hasActiveInteraction(sessionId: $0) },
                    dismissToastsForSession: { _ in }
                ),
                lifecycle: .noop
            )
        )
    }

    // CARD-02 (masko-desktop d6f649a, 32a2b6f): SessionEnd did not dismiss cards, so a card lingered after its session ended.
    func testStopPromptAndSessionEndCloseEveryCardOfTheirSessionOnly() {
        let specs = AgentAppSpec.all.filter { $0.permissions != nil }
        let context = agentContext()
        forAll(runs: 200, generate: { g in
            (spec: g.int(0..<specs.count), event: g.pick(["Stop", "UserPromptSubmit", "SessionEnd"]),
             cards: g.array(1...5) { g in g.int(0...1) })
        }) { input in
            self.clearCards()
            let spec = specs[input.spec]
            let rules = try XCTUnwrap(spec.permissions)
            let app = AgentSystemApp(spec: spec)
            let run = UUID().uuidString.prefix(6)
            var cards: [UUID: String] = [:]
            for (index, session) in input.cards.enumerated() {
                let card = Card(session: "s\(session)-\(run)", agent: nil, toolUseId: "t\(index)")
                if let id = self.add(card, run: String(run), command: "c\(index)") { cards[id] = card.session }
            }
            let ended = "s0-\(run)"
            let event = AgentEvent(hookEventName: input.event, sessionId: ended, source: spec.policy.sessionSource.appId)
            app.handle(event: event, context: context)
            let closes = rules.dismissAllOn.contains(try XCTUnwrap(event.eventType))
            let expected = Set(cards.filter { !closes || $0.value != ended }.keys)
            try expectEqual(Set(self.notifications.activeRequestNotificationIds), expected, "\(spec.id) cards after \(input.event)")
        }
        // Every agent drops its cards when a turn ends or a new prompt starts;
        // Claude Code, which reports it, also when its session ends.
        for spec in specs {
            XCTAssertTrue(spec.permissions!.dismissAllOn.isSuperset(of: [.stop, .userPromptSubmit]), spec.id)
        }
        XCTAssertTrue(AgentAppSpec.claudeCode.permissions!.dismissAllOn.contains(.sessionEnd))
    }

    // CARD-03 (masko-desktop 2a3d201): dismiss on a pending approval did nothing and resolved approvals stayed pending.
    func testEveryResolutionPathEndsTheRecordExactlyOnceWithItsOutcome() {
        enum Path: CaseIterable { case allow, deny, expire, dismiss, agentClosed, removed }
        let surface = ControlSurfaceTestFactory.interactionSurface(for: notifications)
        var resolutions: [(UUID, ResolutionOutcome)] = []
        let token = surface.onResolved { resolutions.append(($0.requestId, $1)) }
        defer { surface.removeLifecycleHandler(token) }
        forAll(runs: 200, generate: { g in g.array(1...5) { g in g.pick(Path.allCases) } }) { paths in
            resolutions = []
            let id = try XCTUnwrap(self.notifications.controlInteractionChannel.add(
                event: EventFactory.makePermission(), transport: MockResponseTransport()
            ))
            for path in paths {
                switch path {
                case .allow: surface.decide(interactionId: id, .allow)
                case .deny: surface.decide(interactionId: id, .deny)
                case .expire: self.notifications.controlResponseResolver.resolve(id: id, kind: .decision(.deny, isExpired: true))
                case .dismiss: surface.dismissFromOverlay(interactionId: id)
                case .agentClosed: self.notifications.activeInteractionRemoteClosed(id: id)
                case .removed: self.notifications.controlResponseResolver.silentRemove(id: id)
                }
            }
            let expected: ResolutionOutcome = switch paths[0] {
            case .allow: .allowed
            case .deny: .denied
            case .expire, .agentClosed: .expired
            case .dismiss, .removed: .unknown
            }
            try expectEqual(resolutions.count, 1, "resolutions for \(paths)")
            try expectEqual(resolutions.first?.1, expected, "outcome for \(paths)")
            try expect(!self.notifications.pending.contains { $0.id == id }, "still pending after \(paths)")
            let row = try XCTUnwrap(self.notifications.history.first { $0.id == id }, "the record left the history")
            try expectEqual(row.resolution, expected, "stored outcome for \(paths)")
        }
    }

    // CARD-04 (masko-desktop 49e4ffd, v0.19.0, 5bcfb77, v0.25.1): pending rows came back after a crash; another account's cards stayed after a switch.
    func testNoRowIsPendingAfterStartAndARebindDropsEveryLiveCard() {
        forAll(runs: 40, generate: { g in (cards: g.int(0...5), rebind: g.bool()) }) { input in
            let directory = self.sandbox.directory.appendingPathComponent(UUID().uuidString)
            let database = AppDatabase(directory: directory)
            let first = NotificationStore(database: database)
            defer { first.stopTimers() }
            var ids: [UUID] = []
            for _ in 0..<input.cards {
                ids.append(try XCTUnwrap(first.controlInteractionChannel.add(event: EventFactory.makePermission(), transport: MockResponseTransport())))
            }
            try expectEqual(first.pending.count, input.cards, "cards on screen")
            if input.rebind {
                let other = AppDatabase(directory: directory.appendingPathComponent("other"))
                first.rebind(database: other)
                try expectEqual(first.activeInteractionRequestCount, 0, "live cards after a rebind")
                try expect(first.pending.isEmpty && first.activeInteractionDisplays.isEmpty, "the previous account's cards are visible")
            }
            // A new start on the same file (the app crashed with cards open).
            let restarted = NotificationStore(database: database)
            defer { restarted.stopTimers() }
            try expect(restarted.pending.isEmpty, "pending rows after a start: \(restarted.pending.count)")
            for id in ids {
                try expect(restarted.history.contains { $0.id == id && $0.resolution != .pending }, "row \(id) was not reconciled")
            }
        }
    }

    // CARD-05 (masko-desktop 964e73a, v0.13.0): per-row timers and a full recount of unread rows cost 35 % CPU.
    func testTheUnreadCountFollowsEveryAddReadAndClear() {
        enum Step: CaseIterable { case card, toast, answer, agentClosed, removed }
        let channel = notifications.controlNotificationChannel
        forAll(runs: 150, generate: { g in g.array(1...12) { g in g.pick(Step.allCases) } }) { steps in
            self.clearCards()
            var unread = self.notifications.unread
            var open: [UUID] = []
            for step in steps {
                switch step {
                case .card:
                    if let id = self.notifications.controlInteractionChannel.add(event: EventFactory.makePermission(), transport: MockResponseTransport()) {
                        open.append(id)
                        unread += 1
                    }
                case .toast:
                    channel.showToast(title: "Done", sourceId: "claude-code", duration: 30)
                case .answer:
                    guard let id = open.popLast() else { continue }
                    self.notifications.controlResponseResolver.resolve(id: id, kind: .decision(.allow, isExpired: false))
                    unread -= 1
                case .agentClosed:
                    guard let id = open.popLast() else { continue }
                    self.notifications.activeInteractionRemoteClosed(id: id)
                case .removed:
                    guard let id = open.popLast() else { continue }
                    self.notifications.controlResponseResolver.silentRemove(id: id)
                }
                try expectEqual(self.notifications.unread, unread, "unread after \(steps)")
            }
        }
    }

    // CARD-06 (masko-desktop 2700e53, 62939f2): for Codex and other sources the card position and keyboard card were not refreshed.
    func testEveryCardAndToastChangeInvalidatesTheDisplayOnceAndAtOnce() {
        let events = notifications.controlInteractionLifecycleEvents
        var visible = 0
        var requests = 0
        let tokens = [events.onVisibleContentChanged { visible += 1 }, events.onActiveRequestsChanged { requests += 1 }]
        defer { tokens.forEach(events.remove) }
        let sources = ["claude-code", "codex-cli", "cursor", "hermes", "opencode", "grok-build", "kimi-code"]
        enum Step { case card(String), answer, toast(String), dismissToast }
        forAll(runs: 150, generate: { g in
            g.array(1...10) { g -> Step in
                switch g.int(0..<4) {
                case 0: return .card(g.pick(sources))
                case 1: return .answer
                case 2: return .toast(g.pick(sources))
                default: return .dismissToast
                }
            }
        }) { steps in
            self.clearCards()
            for step in steps {
                let (visibleBefore, requestsBefore) = (visible, requests)
                var changed = true
                var cardChange = false
                switch step {
                case let .card(source):
                    changed = self.notifications.controlInteractionChannel.add(
                        event: EventFactory.makePermission(sourceId: source), transport: MockResponseTransport()
                    ) != nil
                    cardChange = true
                case .answer:
                    guard let id = self.notifications.activeRequestNotificationIds.first else { continue }
                    self.notifications.controlResponseResolver.resolve(id: id, kind: .decision(.deny, isExpired: false))
                    cardChange = true
                case let .toast(source):
                    self.notifications.controlNotificationChannel.showToast(title: "Done", sourceId: source, duration: 30)
                case .dismissToast:
                    guard let id = self.notifications.oldestToastId else { continue }
                    self.notifications.controlNotificationChannel.dismissToast(id: id)
                }
                try expectEqual(visible - visibleBefore, changed ? 1 : 0, "display invalidations for \(step)")
                try expectEqual(requests - requestsBefore, changed && cardChange ? 1 : 0, "card invalidations for \(step)")
            }
        }
    }

    // CARD-07 (masko-desktop c2ddeed, ResponseTransport): a request was answered twice, or a duplicate blocking hook was let through.
    nonisolated func testARequestGetsExactlyOneReplyWhateverTheOrderOfAnswersAndCloses() {
        enum Op: CaseIterable { case resolve, close, watch }
        forAll(runs: 400, generate: { g in g.array(1...8) { g in g.pick(Op.allCases) } }) { ops in
            let reply = ReplyOnce()
            var claimed = 0
            var closeHandlerRuns = 0
            var alive = true
            for op in ops {
                switch op {
                case .resolve:
                    let won = reply.resolve()
                    try expectEqual(won, alive, "resolve after \(ops)")
                    if won { claimed += 1; alive = false }
                case .close:
                    reply.closeFromRemote()
                    alive = false
                case .watch:
                    let watching = reply.onRemoteClose { closeHandlerRuns += 1 }
                    try expectEqual(watching, alive, "watch after \(ops)")
                }
            }
            try expect(claimed <= 1, "\(claimed) replies for \(ops)")
            try expect(closeHandlerRuns <= ops.filter { $0 == .watch }.count, "close handler ran too often")
            try expectEqual(reply.isAlive, alive, "alive after \(ops)")
            if !ops.contains(.resolve), !ops.contains(.close) { try expect(reply.isAlive, "nothing ended the request") }
        }
        forAll(runs: 100, generate: { g in g.subset([ResponseCapability.permissionResponse, .textInput, .updatedInput, .updatedPermissions, .openTerminal]) }) { capabilities in
            let transport = RecordingTransport(capabilities: Set(capabilities))
            transport.resolveDuplicateInteraction()
            try expect(!transport.decisions.contains(.allow), "a duplicate blocking hook was allowed")
            try expectEqual(transport.decisions.count + transport.cancels + transport.releases, 1, "replies to a duplicate with \(capabilities)")
            if transport.usesNativePromptHandoff { try expectEqual(transport.releases, 1, "native prompt not released") }
            let handler = NativePromptInteractionResponseHandler(transport: transport)
            _ = handler.handle(.decision(.allow, isExpired: false), request: InteractionRequest(id: UUID(), toolName: "Bash", assistantDisplayName: "Codex"))
            if transport.usesNativePromptHandoff { try expectEqual(transport.releases, 2, "a native prompt answer did not release it") }
            try expect(!transport.decisions.contains(.allow), "a native prompt transport sent an allow")
        }
    }

    // CARD-08 (masko-desktop 32a2b6f; masko-agent 43ed93b): an interrupted stop showed Task completed, or it showed while a permission waited.
    func testOnlyACleanStopWithoutAPendingRequestShowsTheCompletedToastAndOnce() {
        forAll(runs: 200, generate: { g in
            g.array(1...6) { g in
                (session: g.int(0...1), event: g.pick(["Stop", "Stop", "StopFailure", "Interrupt", "PreToolUse"]),
                 reason: g.pick([nil, "interrupted", "end_turn", "user_cancel"]), pending: g.bool(0.3))
            }
        }) { events in
            let mascot = AppRuntimeMascotControl(publish: { _ in }, placeMascot: { _, _ in }, supportsInput: { _ in true }).context(for: "claude-code")
            let lifecycle = AppRuntimeAgentControl.lifecycleContext(notificationChannel: self.notifications.controlNotificationChannel, mascot: mascot)
            let run = UUID().uuidString.prefix(6)
            var completedSeen: Set<Int> = []
            var expected: [Int: Int] = [:]
            for event in events {
                let agentEvent = AgentEvent(hookEventName: event.event, sessionId: "s\(event.session)-\(run)", source: "claude-code", reason: event.reason)
                lifecycle.handle(AgentLifecycleInput(agentEvent: agentEvent, sourceId: "claude-code", hasActivePermissionRequest: event.pending))
                let clean = event.event == "Stop" && event.reason != "interrupted"
                if clean, completedSeen.insert(event.session).inserted, !event.pending { expected[event.session] = 1 }
            }
            for session in 0...1 {
                let toasts = self.notifications.orderedToasts.filter {
                    $0.sessionId == "s\(session)-\(run)" && $0.notification.category == .taskCompleted
                }
                try expectEqual(toasts.count, expected[session] ?? 0, "completed toasts of session \(session) after \(events)")
            }
            for toast in self.notifications.orderedToasts { self.notifications.controlNotificationChannel.dismissToast(id: toast.notification.id) }
        }
    }

    // CARD-10 (masko-desktop 48255ef, 862a15e, 7898b2d): the permission bubble was off screen or over the mascot near edges.
    nonisolated func testTheBubbleStaysOnScreenOffTheMascotAboveOrTowardTheCenter() {
        forAll(runs: 500, generate: { g in
            let screen = NSRect(x: Double(g.int(-3000...3000)), y: Double(g.int(-1500...1500)),
                                width: Double(g.int(1280...3400)), height: Double(g.int(700...2200)))
            let side = Double(g.int(60...300))
            let mascot = NSRect(x: screen.minX + Double(g.int(0...Int(screen.width - side))),
                                y: screen.minY + Double(g.int(0...Int(screen.height - side))), width: side, height: side)
            let stats: NSRect? = g.bool(0.3) ? NSRect(x: mascot.minX, y: mascot.maxY, width: side, height: 24) : nil
            return (screen, mascot, stats, CGSize(width: Double(g.int(100...600)), height: Double(g.int(20...500))))
        }) { input in
            let (screen, mascot, stats, content) = input
            let layout = try XCTUnwrap(MascotHUDLayoutPolicy.permissionLayout(
                mascotFrame: mascot, statsFrame: stats, contentSize: content, screenFrame: screen
            ))
            let rect = layout.rect
            try expect(screen.contains(rect), "bubble \(rect) leaves the screen \(screen)")
            try expect(!rect.intersects(mascot), "bubble \(rect) covers the mascot \(mascot)")
            let top = stats?.maxY ?? mascot.maxY
            let roomAbove = top + MascotHUDLayoutPolicy.gap + rect.height <= screen.maxY
            if roomAbove {
                try expectEqual(layout.tailSide, .bottom, "bubble not above while there is room")
            } else if layout.tailSide == .right || layout.tailSide == .left {
                let towardCenter: TailSide = mascot.midX > screen.midX ? .right : .left
                let centerSideFits = towardCenter == .right
                    ? mascot.minX - rect.width - MascotHUDLayoutPolicy.gap >= screen.minX + MascotHUDLayoutPolicy.edgeInset
                    : mascot.maxX + MascotHUDLayoutPolicy.gap + rect.width <= screen.maxX - MascotHUDLayoutPolicy.edgeInset
                if centerSideFits { try expectEqual(layout.tailSide, towardCenter, "bubble not on the side toward the center") }
            }
        }
    }
}

/// A transport that records every reply at once, for duplicate and
/// native-prompt rules.
private final class RecordingTransport: ResponseTransport, NativePromptReleasing {
    let capabilities: Set<ResponseCapability>
    var isAlive = true
    private(set) var decisions: [PermissionDecision] = []
    private(set) var cancels = 0
    private(set) var releases = 0

    init(capabilities: Set<ResponseCapability>) { self.capabilities = capabilities }

    func sendDecision(_ decision: PermissionDecision) { decisions.append(decision) }
    func sendAllowWithUpdatedInput(_ updatedInput: [String: Any]) { decisions.append(.allow) }
    func sendAllowWithUpdatedPermissions(_ permissions: [[String: Any]]) { decisions.append(.allow) }
    func cancel() { cancels += 1 }
    func onRemoteClose(_ handler: @escaping () -> Void) {}
    func releaseToNativePrompt() { releases += 1 }
}
