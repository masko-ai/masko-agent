import AppKit
import Foundation

/// The live app behind the local Masko MCP tools. Every tool goes through
/// the same paths the menu bar and the quick actions use, so an agent can
/// do nothing a person could not do from the mascot.
@MainActor
final class MaskoMCPAppHost: MaskoMCPHost {
    /// Interactions from this MCP carry this source on their cards.
    static let interactionSource = "masko-agent-mcp"

    private weak var store: AppStore?

    init(store: AppStore) {
        self.store = store
    }

    // MARK: - Status

    func status() async -> MaskoMCPStatus {
        let agents = await agents()
        guard let store else {
            return MaskoMCPStatus(
                app: AppIdentity.productName, version: MaskoMCPRouter.appVersion, mascot: nil,
                mascotShown: false, snoozed: false, agents: agents, serverState: "stopped", serverPort: 0
            )
        }
        let overlay = store.overlayManager
        return MaskoMCPStatus(
            app: AppIdentity.productName,
            version: MaskoMCPRouter.appVersion,
            mascot: mascots().first(where: \.active),
            mascotShown: isMascotShown,
            snoozed: overlay?.isSnoozed ?? false,
            agents: agents,
            serverState: store.localServer.lifecycleState.rawValue,
            serverPort: store.localServer.port
        )
    }

    func diagnosticsText() async -> String {
        guard let store else { return "Masko Agent is shutting down." }
        let doctor = ConnectionDoctor(
            localServer: store.localServer,
            notifications: store.notificationStore,
            sessions: store.controlSessionSurface,
            mascotStore: store.mascotStore
        )
        await doctor.runDiagnostics()
        var report = ConnectionDoctor.textReport(doctor.checks)
        if let launchError = store.lastHookInstallError {
            report += "\n[error] Launch hook install: \(launchError)"
        }
        return report
    }

    // MARK: - Mascots

    func mascots() -> [MaskoMCPMascot] {
        guard let store else { return [] }
        return store.mascotStore.mascots
            .filter(\.isAllowedLibraryMascot)
            .map { Self.summary($0, activeId: store.activeMascotId) }
    }

    func useMascot(id: UUID) -> Bool {
        guard let store, let overlayManager = store.overlayManager,
              store.mascotStore.mascots.contains(where: { $0.id == id && $0.isAllowedLibraryMascot }) else {
            return false
        }
        store.useMascot(id, overlayManager: overlayManager, reason: "mcp")
        return true
    }

    func removeMascot(id: UUID) -> MaskoMCPRemoveResult {
        guard let store,
              let mascot = store.mascotStore.mascots.first(where: { $0.id == id && $0.isAllowedLibraryMascot }) else {
            return .notFound
        }
        store.mascotStore.remove(id: id)
        AnalyticsService.shared.track(.mascotRemoved, properties: [
            "reason": "mcp",
            "mascot_name": mascot.name,
            "canvas_id": mascot.publicCanvasId ?? "",
        ])
        var newActive: MaskoMCPMascot?
        if store.activeMascotId == id {
            store.setActiveMascotId(nil)
            if let overlayManager = store.overlayManager {
                let next = store.reconcileActiveMascotAfterLibrarySync(
                    overlayManager: overlayManager,
                    activateIfNeeded: true
                )
                newActive = next.map { Self.summary($0, activeId: store.activeMascotId) }
            }
        }
        return .removed(name: mascot.name, newActive: newActive)
    }

    func addMascot(_ link: MascotReleaseLink, makeActive: Bool) async -> MaskoMCPAddResult {
        let outcome = await PublicCanvasReleaseClient.fetch(link: link)
        guard let store else { return .failed("Masko Agent is shutting down.") }
        let release: PublicCanvasRelease
        switch outcome {
        case let .success(fresh):
            release = fresh
        case .notFound:
            switch link {
            case .publicCanvas:
                return .failed("This canvas has no public release. Release it with release_canvas and make it public, or use its private app link with the key.")
            case .appLink:
                return .failed("No release at this link. Release the canvas with release_canvas first, and check the key belongs to this canvas's mascot.")
            }
        case let .other(status) where status == 401 || status == 403:
            return .failed("Masko refused the key in this link (HTTP \(status)). Get a fresh link from get_release_delivery.")
        case let .other(status):
            return .failed("Masko answered HTTP \(status) for this link.")
        case let .transport(error):
            return .failed("Could not read the release: \(error.localizedDescription)")
        }

        let isNew = store.mascotStore.publicReleaseMascot(canvasId: release.canvasId) == nil
        guard let mascot = store.mascotStore.installPublicRelease(
            release,
            analyticsProperties: ["install_source": "mcp"]
        ) else {
            return .failed("The release could not be saved on this Mac.")
        }
        if makeActive {
            // Shown once its first loop is here, so it never appears blank.
            _ = await VideoCache.shared.preloadInitialLoop(in: mascot.config)
            if let overlayManager = store.overlayManager {
                store.useMascot(mascot.id, overlayManager: overlayManager, reason: "mcp_add_mascot")
            } else {
                store.setActiveMascotId(mascot.id)
            }
        } else if store.activeMascotId == mascot.id, let overlayManager = store.overlayManager {
            // An update of the mascot on the desk shows the new release.
            store.applyPublicReleaseMascotUpdates(
                [PublicReleaseMascotUpdate(
                    mascotId: mascot.id, canvasId: release.canvasId, name: mascot.name,
                    previousNumber: nil, number: release.number, releaseId: release.releaseId,
                    config: mascot.config
                )],
                overlayManager: overlayManager
            )
        }
        return .added(Self.summary(mascot, activeId: store.activeMascotId), isNew: isNew)
    }

    // MARK: - Showing and talking

    func setMascotShown(_ shown: Bool) -> Bool {
        guard let store, let overlayManager = store.overlayManager else { return false }
        let before = isMascotShown
        if shown {
            store.showMascotOverlay(overlayManager, source: "mcp")
        } else {
            store.hideMascotOverlay(overlayManager, source: "mcp")
        }
        return before != isMascotShown
    }

    func moves() -> MaskoMCPMoves? {
        guard let config = store?.overlayManager?.currentConfig, isMascotShown else { return nil }
        let walks = MascotDirector.walks(in: config)
        return MaskoMCPMoves(
            animations: MascotDirector.animations(in: config),
            walks: walks.right != nil || walks.left != nil
        )
    }



    func visit(_ visit: MascotVisit) async -> MascotVisitorPresenter.Answer {
        guard let overlay = store?.overlayManager else { return .timedOut }
        return await overlay.visitor.present(visit) { visit, timeout in
            let message = visit.message?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmptyValue
                ?? "Came to say hi."
            let result = await self.ask(
                question: message,
                options: MascotVisitorPresenter.cardOptions(for: visit),
                timeout: timeout,
                askedBy: MascotVisitorPresenter.cardHeader(for: visit)
            )
            return MascotVisitorPresenter.answer(from: result, for: visit)
        }
    }

    // MARK: - Visits through masko.ai

    /// The link others' Macs play this install's mascot from: the public
    /// release when it has one, else its app link.
    private var deskMascotLink: String? {
        guard let store, let id = store.activeMascotId,
              let mascot = store.mascotStore.mascots.first(where: { $0.id == id }) else { return nil }
        if let canvasId = mascot.publicCanvasId, !canvasId.isEmpty {
            return "https://api.masko.ai/v1/public/canvases/\(canvasId)/delivery"
        }
        return mascot.appDeliveryLink
    }

    func setVisitAddress(handle: String, displayName: String?) async -> Result<String, MascotMailboxClient.Failure> {
        await MascotMailboxClient.setAddress(handle: handle, displayName: displayName, mascotLink: deskMascotLink).map(\.handle)
    }

    func requestVisitContact(_ address: String) async -> Result<String, MascotMailboxClient.Failure> {
        await MascotMailboxClient.requestContact(address)
    }

    func sendVisit(to address: String, message: String?, voiceClipUrl: String?) async -> Result<String, MascotMailboxClient.Failure> {
        await MascotMailboxClient.sendVisit(to: address, message: message, voiceClipUrl: voiceClipUrl, mascotLink: deskMascotLink)
    }


    func moveMascot(to point: CGPoint) async -> MaskoMCPMoveResult {
        await direct(point) { director, target in await director.move(center: target) }
    }

    func performMascot(_ animation: String, at point: CGPoint?, part: String?, moment: String?, seconds: TimeInterval) async -> MaskoMCPPerformResult {
        guard let overlay = store?.overlayManager, isMascotShown, let config = overlay.currentConfig,
              let mainHeight = NSScreen.screens.first?.frame.height else { return .noMascot }
        let known = MascotDirector.animations(in: config)
        guard let input = MascotDirector.inputName(for: animation, in: config) else { return .noAnimation(known: known) }
        let target = point.map { MascotDirector.appKitPoint(fromTopLeft: $0, mainScreenHeight: mainHeight) }
        switch await overlay.director.perform(input, at: target, part: part, moment: moment, hold: seconds) {
        case .noMascot: return .noMascot
        case .noAnimation: return .noAnimation(known: known)
        case let .noMoment(names): return .noMoment(known: names)
        case let .played(walked, played, part, moment): return .played(walked: walked, animation: played, part: part, moment: moment)
        }
    }

    func pairRemoteAgent() async -> (code: String, expiresAt: String)? {
        guard let pairing = await AgentRelayClient.pairingCode() else { return nil }
        store?.relayClient.expectPairing()
        return pairing
    }

    func remoteAgents() async -> [RemoteAgentLink]? {
        await AgentRelayClient.remoteAgents()
    }

    func unpairRemoteAgent(_ id: String) async -> Bool {
        await AgentRelayClient.unpair(id)
    }

    func setMotionDebug(_ shown: Bool) -> Bool {
        guard let overlay = store?.overlayManager else { return false }
        overlay.setMotionDebug(shown)
        return true
    }

    func findOnScreen(_ text: String, app: String?) -> Result<[ScreenElement], ScreenElementFinder.Failure> {
        ScreenElementFinder.find(text, in: app)
    }

    private func direct(
        _ topLeftPoint: CGPoint,
        _ action: (MascotDirector, CGPoint) async -> MascotDirector.Outcome
    ) async -> MaskoMCPMoveResult {
        guard let overlay = store?.overlayManager, isMascotShown,
              let mainHeight = NSScreen.screens.first?.frame.height else { return .noMascot }
        let target = MascotDirector.appKitPoint(fromTopLeft: topLeftPoint, mainScreenHeight: mainHeight)
        switch await action(overlay.director, target) {
        case .noMascot:
            return .noMascot
        case let .moved(walked, end):
            return .done(walked: walked, x: end.x, y: mainHeight - end.y)
        }
    }

    func say(_ text: String, seconds: TimeInterval) -> Bool {
        guard let store, isMascotShown else { return false }
        store.mascotSpeechSurface.submit(MascotSpeechRequest(
            source: Self.interactionSource,
            text: text,
            priority: 60,
            mode: .interrupt,
            ttl: seconds,
            typing: false,
            linkedBehavior: nil,
            // A new line replaces the previous one instead of queueing.
            dedupeKey: "say"
        ))
        return true
    }

    func ask(question: String, options: [String], timeout: TimeInterval, askedBy: String?) async -> MaskoMCPAskResult {
        guard let store, let bus = store.bus else { return .unavailable("Masko Agent is not ready yet.") }
        guard isMascotShown else {
            return .unavailable("The mascot is hidden, so nobody would see the question. Call show_mascot first, or ask in the terminal.")
        }
        let transport = MaskoMCPQuestionTransport(question: question)
        let name = askedBy?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmptyValue ?? "Your agent"
        let questions: [[String: Any]] = [[
            "question": question,
            "header": name,
            "options": options.map { ["label": $0] },
            "multiSelect": false,
        ]]
        let request = InteractionRequest(
            id: UUID(),
            toolName: "AskUserQuestion",
            toolInput: ["questions": AnyCodable(questions)],
            toolUseId: "mcp-\(UUID().uuidString)",
            source: Self.interactionSource,
            assistantDisplayName: name
        )
        let submission = InteractionSubmission(
            sourceId: Self.interactionSource,
            request: request,
            transport: transport,
            responseHandler: TransportInteractionResponseHandler(transport: transport)
        )
        // Control holds the card until it is resolved; when that returns
        // without an answer reaching the transport, the call ends too.
        Task { @MainActor in
            await bus.interact(submission)
            transport.finishIfPending()
        }
        let timer = Task {
            try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
            guard !Task.isCancelled else { return }
            transport.expire(.noAnswer)
        }
        let result = await withTaskCancellationHandler {
            await transport.waitForOutcome()
        } onCancel: {
            // The agent stopped waiting (the bridge closed the request).
            transport.expire(.noAnswer)
        }
        timer.cancel()
        return result
    }

    // MARK: - Agents

    func agents() async -> [MaskoMCPAgent] {
        guard let store else { return [] }
        await store.agentConnections.refreshNow()
        return AgentConnectionTarget.allCases.map { target in
            let status = store.agentConnections.state(target)?.status ?? .notInstalled
            return MaskoMCPAgent(id: target.rawValue, name: target.displayName, status: status.rawValue)
        }
    }

    func setAgentConnected(_ target: AgentConnectionTarget, connected: Bool) async -> AgentConnectionOutcome {
        guard let store else { return .failed("Masko Agent is shutting down.") }
        await store.agentConnections.refreshNow()
        let state = store.agentConnections.state(target)
        if state?.connected == connected {
            return connected ? .connected : .disconnected
        }
        if connected, state?.status == .notInstalled {
            return .notInstalled
        }
        return await store.toggleAgentConnection(target)
    }

    // MARK: - Helpers

    private var isMascotShown: Bool {
        guard let overlay = store?.overlayManager else { return false }
        return overlay.isOverlayEnabled && !overlay.isSnoozed
    }

    static func summary(_ mascot: SavedMascot, activeId: UUID?) -> MaskoMCPMascot {
        MaskoMCPMascot(
            id: mascot.id.uuidString,
            name: mascot.name,
            origin: mascot.appDeliveryLink != nil ? "app_link" : mascot.origin,
            canvasId: mascot.publicCanvasId,
            active: mascot.id == activeId
        )
    }
}

private extension String {
    var nonEmptyValue: String? { isEmpty ? nil : self }
}
