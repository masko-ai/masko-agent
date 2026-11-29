import Foundation
@testable import masko

/// A host that records what the tools asked for and answers with canned
/// values, so the router and the tools are tested without the app.
@MainActor
final class FakeMaskoMCPHost: MaskoMCPHost {
    var statusValue = MaskoMCPStatus(
        app: "Masko Agent", version: "0.1.0",
        mascot: MaskoMCPMascot(id: "A", name: "Ko", origin: "public_release", canvasId: "c-ko", active: true),
        mascotShown: true, snoozed: false,
        agents: [
            MaskoMCPAgent(id: "claude-code", name: "Claude Code", status: "connected"),
            MaskoMCPAgent(id: "codex", name: "Codex", status: "not_connected"),
        ],
        serverState: "running", serverPort: 46832
    )
    var diagnostics = "0 error(s), 0 warning(s), 3 ok."
    var mascotList: [MaskoMCPMascot] = []
    var knownIds: Set<UUID> = []
    var removeResult: MaskoMCPRemoveResult = .notFound
    var addResult: MaskoMCPAddResult = .failed("not set")
    var shownChanges = true
    var sayAccepted = true
    var askResult: MaskoMCPAskResult = .noAnswer
    var agentList: [MaskoMCPAgent] = []
    var agentOutcome: AgentConnectionOutcome = .connected

    private(set) var usedIds: [UUID] = []
    private(set) var removedIds: [UUID] = []
    private(set) var addedLinks: [(MascotReleaseLink, Bool)] = []
    private(set) var shownCalls: [Bool] = []
    private(set) var said: [(String, TimeInterval)] = []
    private(set) var asked: [(question: String, options: [String], timeout: TimeInterval, askedBy: String?)] = []
    private(set) var agentCalls: [(AgentConnectionTarget, Bool)] = []

    func status() async -> MaskoMCPStatus { statusValue }
    func diagnosticsText() async -> String { diagnostics }
    func mascots() -> [MaskoMCPMascot] { mascotList }

    func useMascot(id: UUID) -> Bool {
        usedIds.append(id)
        return knownIds.contains(id)
    }

    func removeMascot(id: UUID) -> MaskoMCPRemoveResult {
        removedIds.append(id)
        return removeResult
    }

    func addMascot(_ link: MascotReleaseLink, makeActive: Bool) async -> MaskoMCPAddResult {
        addedLinks.append((link, makeActive))
        return addResult
    }

    func setMascotShown(_ shown: Bool) -> Bool {
        shownCalls.append(shown)
        return shownChanges
    }

    func say(_ text: String, seconds: TimeInterval) -> Bool {
        said.append((text, seconds))
        return sayAccepted
    }

    func ask(question: String, options: [String], timeout: TimeInterval, askedBy: String?) async -> MaskoMCPAskResult {
        asked.append((question, options, timeout, askedBy))
        return askResult
    }

    func agents() async -> [MaskoMCPAgent] { agentList }

    func setAgentConnected(_ target: AgentConnectionTarget, connected: Bool) async -> AgentConnectionOutcome {
        agentCalls.append((target, connected))
        return agentOutcome
    }

    var movesValue: MaskoMCPMoves? = MaskoMCPMoves(animations: ["wave"], walks: true)
    var played: [(animation: String, at: CGPoint?, part: String?, moment: String?)] = []
    var movedTo: [CGPoint] = []
    var screenElements: [ScreenElement] = [ScreenElement(role: "AXButton", label: "Créer", frame: CGRect(x: 30, y: 70, width: 60, height: 24))]
    func moves() -> MaskoMCPMoves? { movesValue }
    func performMascot(_ animation: String, at point: CGPoint?, part: String?, moment: String?, seconds: TimeInterval) async -> MaskoMCPPerformResult {
        let known = movesValue?.animations ?? []
        guard known.contains(animation) else { return .noAnimation(known: known) }
        played.append((animation, point, part, moment))
        return .played(walked: point != nil, animation: animation, part: part ?? (point == nil ? nil : "right_hand"), moment: moment ?? (point == nil ? nil : "touch"))
    }
    func pairRemoteAgent() async -> (code: String, expiresAt: String)? { ("ABCD-2345", "soon") }
    var remoteLinks: [RemoteAgentLink]? = []
    func remoteAgents() async -> [RemoteAgentLink]? { remoteLinks }
    func unpairRemoteAgent(_ id: String) async -> Bool {
        guard let index = remoteLinks?.firstIndex(where: { $0.id == id }) else { return false }
        remoteLinks?.remove(at: index)
        return true
    }
    var motionDebug = false
    func setMotionDebug(_ shown: Bool) -> Bool { motionDebug = shown; return true }
    func findOnScreen(_ text: String, app: String?) -> Result<[ScreenElement], ScreenElementFinder.Failure> {
        let found = ScreenElementFinder.rank(screenElements, for: text, visible: [])
        return found.isEmpty ? .failure(.notFound(nearest: ScreenElementFinder.nearest(screenElements, to: text), onScreen: ScreenElementFinder.controls(screenElements, visible: []))) : .success(found)
    }
    func moveMascot(to point: CGPoint) async -> MaskoMCPMoveResult {
        movedTo.append(point)
        return .done(walked: true, x: point.x, y: point.y)
    }

    var visitAddress: String?
    var visitContacts: [String] = []
    var sentVisits: [(to: String, message: String?)] = []
    func setVisitAddress(handle: String, displayName: String?) async -> Result<String, MascotMailboxClient.Failure> {
        visitAddress = handle
        return .success(handle)
    }
    func requestVisitContact(_ address: String) async -> Result<String, MascotMailboxClient.Failure> {
        visitContacts.append(address)
        return .success("pending")
    }
    func sendVisit(to address: String, message: String?, voiceClipUrl: String?) async -> Result<String, MascotMailboxClient.Failure> {
        guard visitContacts.contains(address) else {
            return .failure(MascotMailboxClient.Failure(message: "This person has not accepted visits from you."))
        }
        sentVisits.append((address, message))
        return .success("visit-1")
    }
    var visits: [MascotVisit] = []
    func visit(_ visit: MascotVisit) async -> MascotVisitorPresenter.Answer {
        visits.append(visit)
        return .reply("see you at 1")
    }
}

enum MCPJSON {
    static func object(_ data: Data) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    static func request(id: Any = 1, method: String, params: [String: Any]? = nil) -> Data {
        var message: [String: Any] = ["jsonrpc": "2.0", "id": id, "method": method]
        if let params { message["params"] = params }
        return try! JSONSerialization.data(withJSONObject: message)
    }

    static func reply(_ reply: MaskoMCPHTTPReply) -> [String: Any] {
        guard case let .json(data) = reply else { return [:] }
        return object(data)
    }
}
