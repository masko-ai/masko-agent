import Foundation
import Network
import XCTest
@testable import masko

/// Invariants I01 to I05 and I08 (permission and question cards), checked on
/// the real NotificationStore, its channels and the real transports.
/// "PROVED up to N" means every sequence within the bound was run.
@MainActor
final class InteractionInvariantTests: PropertySuite {
    private var sandbox: TestSandbox!
    private var notifications: NotificationStore!

    override func setUp() async throws {
        sandbox = TestSandbox()
        notifications = NotificationStore(storageDirectory: sandbox.directory, livenessInterval: 3600)
    }

    override func tearDown() async throws {
        notifications.stopTimers()
        notifications = nil
        sandbox.cleanup()
    }

    private func clearCards() {
        for id in notifications.activeRequestNotificationIds {
            notifications.controlResponseResolver.silentRemove(id: id)
        }
    }

    // MARK: - I01: one outcome per card

    private enum CardKind: CaseIterable { case claudeHook, nativePrompt, hermesQuestion, openCodeQuestion }

    private enum Action: CaseIterable {
        case allow, deny, answer, allowAll, dismiss, silentRemove, agentClosed, focus
    }

    private struct Card {
        let id: UUID
        let transport: ResponseTransport
        let counting: CountingTransport?
    }

    private func addCard(_ kind: CardKind) throws -> Card {
        let session = "s-\(UUID().uuidString.prefix(6))"
        let channel = notifications.controlInteractionChannel
        switch kind {
        case .claudeHook, .nativePrompt:
            let native = kind == .nativePrompt
            let transport = CountingTransport(
                capabilities: native ? HookConnectionTransport.nativePromptCapabilities : HookConnectionTransport.answerableCapabilities
            )
            let handler: InteractionResponseHandling = native
                ? NativePromptInteractionResponseHandler(transport: transport)
                : TransportInteractionResponseHandler(transport: transport)
            let request = InteractionRequest(
                agentEvent: EventFactory.makePermission(sourceId: native ? "codex" : "claude-code", sessionId: session)
            )
            let id = try XCTUnwrap(channel.add(request: request, transport: transport, responseHandler: handler))
            // What ControlInteractionCoordinator.interact does right after the add.
            if transport.usesNativePromptHandoff {
                notifications.controlResponseResolver.releaseToNativePromptPreview(id: id)
            }
            return Card(id: id, transport: transport, counting: transport)
        case .hermesQuestion, .openCodeQuestion:
            let connection = NWConnection(host: "127.0.0.1", port: 9, using: .tcp)
            let transport: ResponseTransport = kind == .hermesQuestion
                ? HermesQuestionTransport(connection: connection, question: "Which branch?")
                : OpenCodeQuestionTransport(connection: connection, questions: [OpenCodeQuestion(question: "Which branch?", header: nil, options: [], multiple: false, custom: nil)])
            let request = InteractionRequest(agentEvent: EventFactory.makeAskQuestion(sourceId: kind == .hermesQuestion ? "hermes" : "opencode", sessionId: session))
            let id = try XCTUnwrap(channel.add(
                request: request, transport: transport,
                responseHandler: TransportInteractionResponseHandler(transport: transport)
            ))
            return Card(id: id, transport: transport, counting: nil)
        }
    }

    private func perform(_ action: Action, on card: Card) {
        let resolver = notifications.controlResponseResolver
        switch action {
        case .allow: resolver.resolve(id: card.id, kind: .decision(.allow, isExpired: false))
        case .deny: resolver.resolve(id: card.id, kind: .decision(.deny, isExpired: false))
        case .answer: resolver.resolve(id: card.id, kind: .answers(["Which branch?": "main"]))
        case .allowAll: resolver.resolveAll(decision: .allow)
        case .dismiss: resolver.dismissFromOverlay(id: card.id)
        case .silentRemove: resolver.silentRemove(id: card.id)
        case .agentClosed:
            // The agent closes its side, then the close reaches the store.
            card.counting?.isAlive = false
            if let transport = card.transport as? HermesQuestionTransport {
                transport.closeFromSource()
            } else {
                (card.transport as? SourceClosableTransport)?.closeFromSource()
            }
            notifications.activeInteractionRemoteClosed(id: card.id)
        case .focus:
            // What a focus or "open terminal" does to the transport
            // (InteractionActionRouter.focusRequest).
            notifications.activeInteractionExecution(for: card.id)?.releaseNativePromptIfSupported()
        }
    }

    private static func sequences<T>(of alphabet: [T], upTo length: Int) -> [[T]] {
        var all: [[T]] = [[]]
        var layer: [[T]] = [[]]
        for _ in 0..<length {
            layer = layer.flatMap { prefix in alphabet.map { prefix + [$0] } }
            all += layer
        }
        return all
    }

    /// PROVED up to bound: every sequence of at most 3 actions over the 8
    /// card actions, for the 4 transport kinds (4 x 584 runs). Length 4
    /// (4 x 4680 runs, 100 s) also passed once; it is not run every time.
    func testI01_EveryCardEndsWithExactlyOneOutcome_exhaustiveUpTo3Actions() throws {
        for kind in CardKind.allCases {
            // Length 2 by default (2.5 s less); SLOW_PROPERTIES runs length 3.
            for actions in Self.sequences(of: Action.allCases, upTo: PropertySeeds.bound(fast: 2, full: 3)) {
                try checkOutcomes(kind, actions)
            }
        }
    }

    /// HELD on 400 random runs of 4 to 8 actions.
    func testI01_EveryCardEndsWithExactlyOneOutcome_randomLongerSequences() {
        forAll(runs: 400, generate: { g in (kind: g.pick(CardKind.allCases), actions: g.array(4...8) { $0.pick(Action.allCases) }) }) { input in
            try self.checkOutcomes(input.kind, input.actions)
        }
    }

    private func checkOutcomes(_ kind: CardKind, _ actions: [Action]) throws {
        clearCards()
        let card = try addCard(kind)
        var agentClosedFirst = false
        for action in actions {
            let wasOpen = notifications.activeInteractionExecution(for: card.id) != nil
            perform(action, on: card)
            if wasOpen, action == .agentClosed { agentClosedFirst = true }
            let open = notifications.activeInteractionExecution(for: card.id) != nil
            if let counting = card.counting {
                if kind == .nativePrompt {
                    // The prompt is released when the card shows; the
                    // transport writes only the first release
                    // (testI01_HookConnectionWritesOneReplyWhateverTheCalls).
                    try expect(counting.releases >= 1, "\(kind) \(actions): never released")
                    try expect(counting.decisions.isEmpty, "a native prompt got a decision: \(actions)")
                } else {
                    let outcomes = counting.decisions.count + counting.cancels
                    try expect(counting.decisions.count <= 1, "two replies: \(kind) \(actions)")
                    if open {
                        try expectEqual(outcomes, 0, "an outcome while the card shows: \(actions)")
                    } else if !agentClosedFirst {
                        try expectEqual(outcomes, 1, "outcomes after the card left: \(kind) \(actions)")
                    }
                }
            } else {
                try expectEqual(card.transport.isAlive, open, "question alive vs card open: \(kind) \(actions)")
            }
        }
    }

    /// HELD on 40 random runs: whatever replies the channel asks for in one
    /// turn (the worst case, before the first write completes), the held hook
    /// connection receives exactly one HTTP response.
    func testI01_HookConnectionWritesOneReplyWhateverTheCalls() async throws {
        enum Call: CaseIterable { case release, allow, deny, allowInput, allowPermissions }
        let loopback = try await Loopback.start()
        defer { loopback.stop() }
        var gen = Gen(seed: PropertySeeds.replay ?? 0x1A01)
        for run in 0..<40 {
            let calls = gen.array(1...5) { $0.pick(Call.allCases) }
            let native = gen.bool()
            let (server, client) = try await loopback.connectPair()
            let transport = HookConnectionTransport(
                connection: server,
                capabilities: native ? HookConnectionTransport.nativePromptCapabilities : HookConnectionTransport.answerableCapabilities
            )
            for call in calls {
                switch call {
                case .release: transport.releaseToNativePrompt()
                case .allow: transport.sendDecision(.allow)
                case .deny: transport.sendDecision(.deny)
                case .allowInput: transport.sendAllowWithUpdatedInput(["a": 1])
                case .allowPermissions: transport.sendAllowWithUpdatedPermissions([])
                }
            }
            let received = await Loopback.readAll(client)
            let responses = received.components(separatedBy: "HTTP/1.1 ").count - 1
            XCTAssertEqual(responses, 1, "run \(run) native=\(native) calls=\(calls): \(responses) responses")
            client.cancel()
        }
    }

    // MARK: - I02: every parked caller resumes once

    private enum CoordinatorStep: CaseIterable { case interact, interactSameId, resolve, silentRemove, dismiss, rebind, stopTimers }

    /// HELD on 300 random runs of up to 6 steps, with the fixed duplicate-id
    /// counterexample below. Drives AgentSystemApp (attention) on the real
    /// ControlInteractionCoordinator.
    func testI02_EveryParkedInteractionResumesOnceAndAttentionFollowsIt() async {
        let steps: [CoordinatorStep] = [.interact, .resolve, .silentRemove, .dismiss, .rebind, .stopTimers]
        await forAllAsync(runs: 300, generate: { g in g.array(1...6) { $0.pick(steps) } }) { steps in
            try await self.runCoordinator(steps)
        }
    }

    /// COUNTEREXAMPLE (fixed): two interact calls with one request id. The
    /// second overwrote the first's continuation, which never resumed. The
    /// coordinator now parks callers in a list per request id; a refused
    /// duplicate returns alone and the first waits for its card.
    func testI02_TwoInteractionsWithOneRequestIdBothResume() async throws {
        try await runCoordinator([.interact, .interactSameId, .resolve, .resolve])
    }

    private func runCoordinator(_ steps: [CoordinatorStep]) async throws {
        let sandbox = TestSandbox()
        defer { sandbox.cleanup() }
        let store = NotificationStore(storageDirectory: sandbox.directory, livenessInterval: 3600)
        defer { store.stopTimers() }
        let control = NotificationControlComposition(notificationStore: store, sessionStore: SessionStore())
        let coordinator = control.interactionCoordinator
        let mascot = AppRuntimeMascotControl(publish: { _ in }, placeMascot: { _, _ in }, supportsInput: { _ in true })
        let context = AppRuntimeContext(
            mascot: mascot.context(for: "claude-code"),
            interactions: InteractionsContext(request: { submission in
                await coordinator.interact(request: submission.request, transport: submission.transport, responseHandler: submission.responseHandler)
            }),
            haptics: .noop,
            agent: AgentContext(sessions: .noop, tokens: .noop, permissions: .noop, lifecycle: .noop)
        )
        let app = AgentSystemApp(spec: .claudeCode)
        var started = 0
        var resumed = 0
        var lastRequest: InteractionRequest?
        func interact(_ request: InteractionRequest) {
            started += 1
            let interaction = ConnectorInteraction(sourceId: "claude-code-hooks", request: request, transport: MockResponseTransport())
            Task { @MainActor in
                await app.onConnectorInteraction(interaction, from: "claude-code-hooks", context: context)
                resumed += 1
            }
        }
        func settle() async { for _ in 0..<6 { await Task.yield() } }
        for step in steps {
            switch step {
            case .interact:
                let request = InteractionRequest(agentEvent: EventFactory.makePermission())
                lastRequest = request
                interact(request)
            case .interactSameId:
                if let lastRequest { interact(lastRequest) }
            case .resolve:
                if let id = store.activeRequestNotificationIds.first {
                    store.controlResponseResolver.resolve(id: id, kind: .decision(.allow, isExpired: false))
                }
            case .silentRemove:
                if let id = store.activeRequestNotificationIds.first { store.controlResponseResolver.silentRemove(id: id) }
            case .dismiss:
                if let id = store.activeRequestNotificationIds.first { store.controlResponseResolver.dismissFromOverlay(id: id) }
            case .rebind:
                store.rebind(database: AppDatabase(directory: sandbox.directory.appendingPathComponent(UUID().uuidString)))
            case .stopTimers:
                store.stopTimers()
            }
            await settle()
            let parked = started - resumed
            let attention = mascot.activeRequests.filter { $0.family == .attention }.count
            try expectEqual(attention, parked, "attention requests vs parked interactions after \(steps)")
            try expectEqual(store.activeInteractionRequestCount <= parked, true, "a card without a parked caller after \(steps)")
        }
        store.stopTimers()
        await settle()
        try expectEqual(resumed, started, "resumed vs started after \(steps) and a shutdown")
    }

    // MARK: - I03: dead transports leave

    /// PROVED for every transport kind x {cancel, lifetime, both}: a terminal
    /// fallback card leaves after a cancel or its lifetime; a released native
    /// prompt card is the one that stays (it leaves through session events).
    func testI03_DeadTransportsLeaveWithinOneLivenessTick() async throws {
        enum Death: CaseIterable { case cancel, lifetime, both }
        for death in Death.allCases {
            for lifetime in [5.0 * 60, 30.0 * 60] {
                clearCards()
                var now = Date(timeIntervalSince1970: 1_000_000)
                let transport = TerminalFallbackTransport(
                    event: AgentEvent(hookEventName: "Notification", source: "hermes"),
                    maxLifetime: lifetime, now: { now }
                )
                let id = try await interact(transport)
                if death != .lifetime { transport.cancel() }
                if death != .cancel { now = now.addingTimeInterval(lifetime + 1) }
                for _ in 0..<6 { await Task.yield() }
                notifications.cleanupStaleInteractions()
                XCTAssertNil(notifications.activeInteractionExecution(for: id), "terminal fallback card stayed after \(death) (\(lifetime) s)")
            }
            clearCards()
            let connection = NWConnection(host: "127.0.0.1", port: 9, using: .tcp)
            let hook = HookConnectionTransport(connection: connection, capabilities: HookConnectionTransport.nativePromptCapabilities)
            let id = try await interact(hook)
            connection.cancel()
            for _ in 0..<6 { await Task.yield() }
            notifications.cleanupStaleInteractions()
            XCTAssertNotNil(notifications.activeInteractionExecution(for: id), "a released native prompt card left with its released hook")
        }
    }

    /// Adds `transport`'s card through the real coordinator path and leaves
    /// the caller parked.
    private func interact(_ transport: ResponseTransport) async throws -> UUID {
        let control = NotificationControlComposition(notificationStore: notifications, sessionStore: SessionStore())
        let before = Set(notifications.activeRequestNotificationIds)
        let request = InteractionRequest(agentEvent: EventFactory.makePermission(sourceId: "hermes"))
        Task { @MainActor in
            await control.interactionCoordinator.interact(
                request: request, transport: transport,
                responseHandler: NativePromptInteractionResponseHandler(transport: transport)
            )
        }
        for _ in 0..<6 { await Task.yield() }
        return try XCTUnwrap(Set(notifications.activeRequestNotificationIds).subtracting(before).first)
    }

    // MARK: - I04: duplicate verdicts and cached tool-use ids

    private enum CacheStep: Hashable, CustomStringConvertible {
        case pre(Int), request(Int), post(Int)
        var description: String {
            switch self {
            case let .pre(i): "pre(T\(i))"
            case let .request(i): "request(T\(i))"
            case let .post(i): "post(T\(i))"
            }
        }
    }

    private struct CacheOutcome {
        var accepted: [Int: String?] = [:]
        var wrong: [String] = []
    }

    /// Runs one interleaving on the real store: pre caches the id, request
    /// adds a card without a tool-use id, post is a tool result.
    private func runCache(_ steps: [CacheStep], commands: [String]) -> CacheOutcome {
        clearCards()
        let session = "s-\(UUID().uuidString.prefix(6))"
        let lifecycle = notifications.controlInteractionLifecycle
        var outcome = CacheOutcome()
        var cards: [Int: UUID] = [:]
        var posted: Set<Int> = []
        for step in steps {
            switch step {
            case let .pre(i):
                lifecycle.cachePreToolUse(sessionId: session, agentId: nil, toolName: "Bash", toolUseId: "T\(i)", command: commands[i])
            case let .request(i):
                let request = InteractionRequest(
                    id: UUID(), sessionId: session, toolName: "Bash",
                    toolInput: ["command": AnyCodable(commands[i])], source: "claude-code", assistantDisplayName: "Claude"
                )
                let transport = CountingTransport(capabilities: HookConnectionTransport.answerableCapabilities)
                if let id = notifications.controlInteractionChannel.add(
                    request: request, transport: transport,
                    responseHandler: TransportInteractionResponseHandler(transport: transport)
                ) {
                    cards[i] = id
                    let tuid = (0..<2).map { "T\($0)" }.first { notifications.firstActiveInteractionID(sessionId: session, toolUseId: $0)?.id == id }
                    outcome.accepted[i] = tuid
                    if let tuid, tuid != "T\(i)" { outcome.wrong.append("\(step) got \(tuid)") }
                } else if !posted.contains(i) {
                    let ownOpen = cards[i].map { notifications.activeInteractionExecution(for: $0) != nil } ?? false
                    if !ownOpen { outcome.wrong.append("\(step) refused with no card of its own call open") }
                }
            case let .post(i):
                posted.insert(i)
                lifecycle.dismissByToolUseId(sessionId: session, toolUseId: "T\(i)")
            }
        }
        return outcome
    }

    private static func interleavings(_ calls: Int) -> [[CacheStep]] {
        let events = (0..<calls).flatMap { [CacheStep.pre($0), .request($0), .post($0)] }
        func permute(_ rest: [CacheStep]) -> [[CacheStep]] {
            guard !rest.isEmpty else { return [[]] }
            return rest.indices.flatMap { i -> [[CacheStep]] in
                var others = rest
                let first = others.remove(at: i)
                return permute(others).map { [first] + $0 }
            }
        }
        return permute(events)
    }

    /// PROVED up to bound: all 720 orders of {pre, request, post} for two
    /// calls with different commands where each call's PreToolUse comes
    /// before its PermissionRequest (how the agents send them).
    func testI04_ACardGetsTheToolUseIdOfItsOwnCall_allOrdersWithPreFirst() {
        for order in Self.interleavings(2) {
            let preFirst = (0..<2).allSatisfy { i in order.firstIndex(of: .pre(i))! < order.firstIndex(of: .request(i))! }
            guard preFirst else { continue }
            let outcome = runCache(order, commands: ["ls", "rm x"])
            XCTAssertTrue(outcome.wrong.isEmpty, "\(order): \(outcome.wrong)")
        }
    }

    /// COUNTEREXAMPLE (fixed), minimal: [pre(T0 "ls"), request(T1 "rm x")].
    /// The request's own PreToolUse has not arrived (PreToolUse hooks are
    /// async, PermissionRequest is sync), so the tool-only fallback key hands
    /// it T0. The case where T0's own request had already spent it is fixed.
    func testI04_ARequestBeforeItsOwnPreNeverTakesAnotherCallsId() {
        XCTAssertTrue(runCache([.pre(0), .request(0), .request(1)], commands: ["ls", "rm x"]).wrong.isEmpty,
                      "a spent fallback key was handed to another command (fixed)")
        let outcome = runCache([.pre(0), .request(1)], commands: ["ls", "rm x"])
        XCTAssertTrue(outcome.wrong.isEmpty, "\(outcome.wrong)")
    }

    /// COUNTEREXAMPLE (fixed), minimal: two parallel calls with the same
    /// input and distinct ids: [pre(T0), pre(T1), request(T0), request(T1)]
    /// refuses the second as a duplicate by input signature (a silent deny).
    func testI04_TwoParallelCallsWithTheSameInputBothGetACard() {
        let outcome = runCache([.pre(0), .pre(1), .request(0), .request(1)], commands: ["ls", "ls"])
        XCTAssertTrue(outcome.wrong.isEmpty, "\(outcome.wrong)")
    }

    // MARK: - I05: tombstones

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
                    dismissToastsForSession: { _ in },
                    dismissOpenByToolUseId: { lifecycle.dismissOpenByToolUseId(sessionId: $0, toolUseId: $1) },
                    dismissForAgentKeepingQuestions: { lifecycle.dismissForAgent(sessionId: $0, agentId: $1, keepingQuestions: true) }
                ),
                lifecycle: .noop
            )
        )
    }

    private enum ToolEvent: Hashable, CaseIterable, CustomStringConvertible {
        case pre0, pre1, card0, card1, post0, post1
        var call: Int { [.pre0, .card0, .post0].contains(self) ? 0 : 1 }
        var description: String {
            switch self {
            case .pre0: "pre(T0)"
            case .pre1: "pre(T1)"
            case .card0: "card(T0)"
            case .card1: "card(T1)"
            case .post0: "post(T0)"
            case .post1: "post(T1)"
            }
        }
    }

    /// Feeds one sequence to `spec`; returns the card adds that were dropped
    /// although no result of their call came before them.
    private func wronglyDropped(_ events: [ToolEvent], spec: AgentAppSpec) -> [ToolEvent] {
        clearCards()
        let session = "s-\(UUID().uuidString.prefix(6))"
        let app = AgentSystemApp(spec: spec)
        let context = agentContext()
        var posted: Set<Int> = []
        var dropped: [ToolEvent] = []
        var cards: [Int: UUID] = [:]
        for event in events {
            let toolUseId = "T\(event.call)"
            switch event {
            case .pre0, .pre1:
                app.handle(event: AgentEvent(hookEventName: "PreToolUse", sessionId: session, toolName: "Bash",
                                             toolInput: ["command": AnyCodable("c\(event.call)")], toolUseId: toolUseId,
                                             source: spec.policy.sessionSource.appId), context: context)
            case .post0, .post1:
                posted.insert(event.call)
                app.handle(event: AgentEvent(hookEventName: "PostToolUse", sessionId: session, toolName: "Bash",
                                             toolUseId: toolUseId, source: spec.policy.sessionSource.appId), context: context)
            case .card0, .card1:
                let transport = CountingTransport(capabilities: HookConnectionTransport.nativePromptCapabilities)
                let request = InteractionRequest(agentEvent: AgentEvent(
                    hookEventName: "PermissionRequest", sessionId: session, toolName: "Bash",
                    toolInput: ["command": AnyCodable("c\(event.call)")], toolUseId: toolUseId,
                    source: spec.policy.sessionSource.appId
                ))
                let added = notifications.controlInteractionChannel.add(
                    request: request, transport: transport, responseHandler: spec.responseHandler(transport)
                )
                let ownOpen = cards[event.call].map { notifications.activeInteractionExecution(for: $0) != nil } ?? false
                if let added { cards[event.call] = added }
                if added == nil, !posted.contains(event.call), !ownOpen { dropped.append(event) }
            }
        }
        return dropped
    }

    /// PROVED up to bound for Claude Code, Kimi Code, OpenCode and Grok
    /// Build (no dismiss on a tool start): every sequence of at most 3
    /// events over {pre, card, post} x {T0, T1} (258 per agent); length 4
    /// (1554 per agent, 21 s) also passed once.
    func testI05_ATombstoneOnlyDropsTheCardOfAnAnsweredCall_exhaustiveUpTo3() {
        for spec in AgentAppSpec.all where spec.permissions?.dismissOnCacheWhileActive == false {
            // Length 2 by default; SLOW_PROPERTIES runs length 3.
            for events in Self.sequences(of: ToolEvent.allCases, upTo: PropertySeeds.bound(fast: 2, full: 3)) {
                let dropped = wronglyDropped(events, spec: spec)
                XCTAssertTrue(dropped.isEmpty, "\(spec.id) \(events) dropped \(dropped)")
            }
        }
    }

    /// HELD on 300 random runs of 4 to 8 events.
    func testI05_ATombstoneOnlyDropsTheCardOfAnAnsweredCall_randomLonger() {
        let specs = AgentAppSpec.all.filter { $0.permissions?.dismissOnCacheWhileActive == false }
        forAll(runs: 300, generate: { g in (spec: g.int(0..<specs.count), events: g.array(4...8) { $0.pick(ToolEvent.allCases) }) }) { input in
            let dropped = self.wronglyDropped(input.events, spec: specs[input.spec])
            try expect(dropped.isEmpty, "\(specs[input.spec].id) \(input.events) dropped \(dropped)")
        }
    }

    /// COUNTEREXAMPLE (fixed), minimal for Codex and Hermes:
    /// [card(T0), pre(T1), card(T1)]. With card T0 open, PreToolUse(T1) ran
    /// dismissByToolUseId(T1), missed and tombstoned T1, so the card of T1
    /// was dropped although T1 was never answered. A tool start now closes
    /// only an open card of its call and leaves no tombstone; a card that
    /// lands after its call started closes on the call's result.
    func testI05_ToolStartsWhileACardIsOpenNeverDropTheNextCard() {
        for spec in [AgentAppSpec.codex, .hermes] {
            let dropped = wronglyDropped([.card0, .pre1, .card1], spec: spec)
            XCTAssertTrue(dropped.isEmpty, "\(spec.id) dropped \(dropped)")
        }
    }

    // MARK: - I08: no card outlives its session

    /// PROVED for every agent with cards x every hook event X:
    /// [SessionStart, card, X] leaves no card of the session when X is
    /// SessionEnd, and SessionEnd never closes another session's card.
    func testI08_SessionEndClosesEveryCardOfItsSession() {
        let context = agentContext()
        for spec in AgentAppSpec.all where spec.permissions != nil {
            for type in HookEventType.allCases {
                clearCards()
                let app = AgentSystemApp(spec: spec)
                let session = "s-\(UUID().uuidString.prefix(6))"
                let other = "o-\(UUID().uuidString.prefix(6))"
                let source = spec.policy.sessionSource.appId
                app.handle(event: AgentEvent(hookEventName: "SessionStart", sessionId: session, source: source), context: context)
                for sessionId in [session, other] {
                    let transport = CountingTransport(capabilities: HookConnectionTransport.nativePromptCapabilities)
                    notifications.controlInteractionChannel.add(
                        request: InteractionRequest(agentEvent: EventFactory.makePermission(sourceId: source, sessionId: sessionId)),
                        transport: transport, responseHandler: spec.responseHandler(transport)
                    )
                }
                app.handle(event: AgentEvent(hookEventName: type.rawValue, sessionId: session, source: source), context: context)
                if type == .sessionEnd {
                    XCTAssertFalse(notifications.hasActiveInteraction(sessionId: session), "\(spec.id): a card outlived SessionEnd")
                }
                XCTAssertTrue(notifications.hasActiveInteraction(sessionId: other), "\(spec.id) \(type) closed another session's card")
            }
        }
    }

    /// COUNTEREXAMPLE (fixed): the reconciler ending a session (its terminal
    /// closed, no SessionEnd hook) left its cards. A released native prompt
    /// card is exempt from liveness, so it stayed with its attention request
    /// until Masko restarted. SessionStore.endSessions now tells the control
    /// composition, which closes every card of the ended sessions.
    func testI08_TheReconcilerEndingASessionClosesItsCards() async {
        let sessions = SessionStore()
        sessions.clearInMemorySessions()
        // The production wiring from SessionStore to the cards.
        let control = NotificationControlComposition(notificationStore: notifications, sessionStore: sessions)
        let session = "s-\(UUID().uuidString.prefix(6))"
        sessions.recordSessionEvent(AgentSessionEvent(sessionId: session, kind: .running, projectDir: nil, projectName: nil, source: .codex))
        let transport = CountingTransport(capabilities: HookConnectionTransport.nativePromptCapabilities)
        let id = notifications.controlInteractionChannel.add(
            request: InteractionRequest(agentEvent: EventFactory.makePermission(sourceId: "codex", sessionId: session)),
            transport: transport, responseHandler: NativePromptInteractionResponseHandler(transport: transport)
        )
        if let id { notifications.controlResponseResolver.releaseToNativePromptPreview(id: id) }
        let ended = expectation(description: "reconciled")
        let reconciler = AgentSessionReconciler(sessionStore: sessions, processStatusProvider: { _, _ in false }, onChanged: { ended.fulfill() })
        reconciler.reconcileIfNeeded()
        await fulfillment(of: [ended], timeout: 5)
        notifications.cleanupStaleInteractions()
        let stays = notifications.hasActiveInteraction(sessionId: session)
        sessions.clearInMemorySessions()
        withExtendedLifetime(control) {}
        XCTAssertFalse(stays, "a session the reconciler ended kept its card")
    }
}

/// Counts every reply the channel asks a transport for.
final class CountingTransport: ResponseTransport, NativePromptReleasing {
    let capabilities: Set<ResponseCapability>
    var isAlive = true
    private(set) var decisions: [PermissionDecision] = []
    private(set) var cancels = 0
    private(set) var releases = 0
    private var closeHandlers: [() -> Void] = []

    init(capabilities: Set<ResponseCapability>) { self.capabilities = capabilities }

    func sendDecision(_ decision: PermissionDecision) {
        if capabilities.contains(.permissionResponse) { decisions.append(decision) } else { releaseToNativePrompt() }
    }
    func sendAllowWithUpdatedInput(_ updatedInput: [String: Any]) { decisions.append(.allow) }
    func sendAllowWithUpdatedPermissions(_ permissions: [[String: Any]]) { decisions.append(.allow) }
    func cancel() { cancels += 1 }
    func onRemoteClose(_ handler: @escaping () -> Void) { closeHandlers.append(handler) }
    func releaseToNativePrompt() { releases += 1 }
}

/// A loopback TCP listener that hands out connected (server, client) pairs.
final class Loopback: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "invariant-loopback")
    private let lock = NSLock()
    private var waiting: [CheckedContinuation<NWConnection, Never>] = []
    private var accepted: [NWConnection] = []
    private var readyWaiter: CheckedContinuation<NWEndpoint.Port, Never>?
    private(set) var port: NWEndpoint.Port = .any

    private init(listener: NWListener) {
        self.listener = listener
    }

    static func start() async throws -> Loopback {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        let loopback = Loopback(listener: try NWListener(using: parameters))
        loopback.port = await withCheckedContinuation { continuation in
            loopback.readyWaiter = continuation
            loopback.listener.stateUpdateHandler = { [weak loopback] state in
                guard case .ready = state, let loopback else { return }
                loopback.lock.lock()
                let waiter = loopback.readyWaiter
                loopback.readyWaiter = nil
                loopback.lock.unlock()
                waiter?.resume(returning: loopback.listener.port ?? .any)
            }
            loopback.listener.newConnectionHandler = { [weak loopback] connection in loopback?.accept(connection) }
            loopback.listener.start(queue: loopback.queue)
        }
        return loopback
    }

    private func accept(_ connection: NWConnection) {
        connection.start(queue: queue)
        lock.lock()
        if waiting.isEmpty {
            accepted.append(connection)
            lock.unlock()
        } else {
            let continuation = waiting.removeFirst()
            lock.unlock()
            continuation.resume(returning: connection)
        }
    }

    private func nextAccepted() async -> NWConnection {
        await withCheckedContinuation { continuation in
            lock.lock()
            if accepted.isEmpty {
                waiting.append(continuation)
                lock.unlock()
            } else {
                let connection = accepted.removeFirst()
                lock.unlock()
                continuation.resume(returning: connection)
            }
        }
    }

    func connectPair() async throws -> (server: NWConnection, client: NWConnection) {
        let client = NWConnection(host: "127.0.0.1", port: port, using: .tcp)
        client.start(queue: queue)
        let server = await nextAccepted()
        // Wait until the server side is ready, so a send is not refused.
        for _ in 0..<200 {
            if case .ready = server.state { break }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        return (server, client)
    }

    /// Everything the client receives until the server closes.
    static func readAll(_ client: NWConnection) async -> String {
        await withCheckedContinuation { continuation in
            var data = Data()
            func next() {
                client.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { chunk, _, complete, error in
                    if let chunk { data.append(chunk) }
                    if complete || error != nil {
                        continuation.resume(returning: String(decoding: data, as: UTF8.self))
                    } else {
                        next()
                    }
                }
            }
            next()
        }
    }

    func stop() { listener.cancel() }
}
