import AppKit
import Foundation

// MARK: - What the tools read and change

/// One mascot on this Mac, as the tools report it.
struct MaskoMCPMascot: Encodable, Equatable, Sendable {
    let id: String
    let name: String
    /// public_release, app_link, marketplace, owner, dev or local.
    let origin: String
    let canvasId: String?
    let active: Bool

    enum CodingKeys: String, CodingKey {
        case id, name, origin, active
        case canvasId = "canvas_id"
    }
}

struct MaskoMCPAgent: Encodable, Equatable, Sendable {
    let id: String
    let name: String
    /// connected, not_connected or not_installed.
    let status: String
}

struct MaskoMCPStatus: Encodable, Equatable, Sendable {
    let app: String
    let version: String
    let mascot: MaskoMCPMascot?
    /// On the desk (turned on and not snoozed).
    let mascotShown: Bool
    let snoozed: Bool
    let agents: [MaskoMCPAgent]
    let serverState: String
    let serverPort: UInt16

    enum CodingKeys: String, CodingKey {
        case app, version, mascot, snoozed, agents
        case mascotShown = "mascot_shown"
        case serverState = "server_state"
        case serverPort = "server_port"
    }
}

enum MaskoMCPAddResult: Equatable, Sendable {
    case added(MaskoMCPMascot, isNew: Bool)
    case failed(String)
}

enum MaskoMCPRemoveResult: Equatable, Sendable {
    case removed(name: String, newActive: MaskoMCPMascot?)
    case notFound
}

enum MaskoMCPAskResult: Equatable, Sendable {
    case answered(String)
    /// No answer before the timeout; the card was taken away.
    case noAnswer
    /// The person closed the card without answering.
    case dismissed
    case unavailable(String)
}

/// The app behind the tools. `AppStore` provides the live one; tests a fake.
@MainActor
protocol MaskoMCPHost: AnyObject {
    func status() async -> MaskoMCPStatus
    func diagnosticsText() async -> String
    func mascots() -> [MaskoMCPMascot]
    /// False when no mascot has this id.
    func useMascot(id: UUID) -> Bool
    func removeMascot(id: UUID) -> MaskoMCPRemoveResult
    func addMascot(_ link: MascotReleaseLink, makeActive: Bool) async -> MaskoMCPAddResult
    /// Returns whether anything changed.
    func setMascotShown(_ shown: Bool) -> Bool
    /// False when there is no mascot to speak.
    func say(_ text: String, seconds: TimeInterval) -> Bool
    func ask(question: String, options: [String], timeout: TimeInterval, askedBy: String?) async -> MaskoMCPAskResult
    func agents() async -> [MaskoMCPAgent]
    func setAgentConnected(_ target: AgentConnectionTarget, connected: Bool) async -> AgentConnectionOutcome
    /// What the mascot on the desk can do for an agent: its animations, and
    /// whether its canvas walks. Nil without a mascot.
    func moves() -> MaskoMCPMoves?
    /// Moves the mascot's centre to a screen point (top-left origin).
    func moveMascot(to point: CGPoint) async -> MaskoMCPMoveResult
    /// Plays an animation; with a screen point (top-left origin), first walks
    /// the mascot so the animation's part at its moment lands on it.
    func performMascot(_ animation: String, at point: CGPoint?, part: String?, moment: String?, seconds: TimeInterval) async -> MaskoMCPPerformResult
    /// A pairing code a remote agent (a Hermes on a server) exchanges for
    /// its relay key; nil when masko.ai cannot be reached.
    func pairRemoteAgent() async -> (code: String, expiresAt: String)?
    /// The remote agents paired with this Mac; nil when masko.ai cannot be reached.
    func remoteAgents() async -> [RemoteAgentLink]?
    /// Unpairs a remote agent; false when it was not found or masko.ai cannot be reached.
    func unpairRemoteAgent(_ id: String) async -> Bool
    /// Shows or hides the motion debug view; false without a mascot.
    func setMotionDebug(_ shown: Bool) -> Bool
    /// Elements of an app's windows whose text matches, best first.
    func findOnScreen(_ text: String, app: String?) -> Result<[ScreenElement], ScreenElementFinder.Failure>
    /// Another mascot visits with a message; returns the person's answer.
    func visit(_ visit: MascotVisit) async -> MascotVisitorPresenter.Answer
    /// This install's visit address on masko.ai, with the mascot on the desk
    /// as the one that visits others.
    func setVisitAddress(handle: String, displayName: String?) async -> Result<String, MascotMailboxClient.Failure>
    /// Asks an address to accept visits; returns pending or accepted.
    func requestVisitContact(_ address: String) async -> Result<String, MascotMailboxClient.Failure>
    /// Sends the mascot on the desk to a contact's screen with a message.
    func sendVisit(to address: String, message: String?, voiceClipUrl: String?) async -> Result<String, MascotMailboxClient.Failure>
}

struct MaskoMCPMoves: Encodable, Equatable, Sendable {
    let animations: [String]
    let walks: Bool
}

enum MaskoMCPPerformResult: Equatable {
    case played(walked: Bool, animation: String, part: String?, moment: String?)
    case noMascot
    case noAnimation(known: [String])
    case noMoment(known: [String])
}

enum MaskoMCPMoveResult: Equatable {
    case done(walked: Bool, x: Double, y: Double)
    case noMascot
}

// MARK: - Tools

struct MaskoMCPTool {
    let name: String
    let title: String
    let description: String
    let properties: [String: [String: Any]]
    let required: [String]
    let readOnly: Bool

    var listing: [String: Any] {
        [
            "name": name,
            "title": title,
            "description": description,
            "inputSchema": [
                "type": "object",
                "properties": properties,
                "required": required,
                "additionalProperties": false,
            ] as [String: Any],
            "annotations": ["readOnlyHint": readOnly, "openWorldHint": false],
        ]
    }
}

struct MaskoMCPToolResult {
    var text: String
    var isError = false
    var structured: [String: Any]?

    var payload: [String: Any] {
        var payload: [String: Any] = [
            "content": [["type": "text", "text": text]],
            "isError": isError,
        ]
        if let structured { payload["structuredContent"] = structured }
        return payload
    }

    static func failure(_ text: String) -> MaskoMCPToolResult {
        MaskoMCPToolResult(text: text, isError: true)
    }
}

/// The local tools an agent calls: their descriptions, argument checks and
/// answers. The app work itself is the host's.
@MainActor
final class MaskoMCPToolbox {
    static let sayMaxCharacters = 280
    static let askMaxOptions = 6
    static let askDefaultTimeout: TimeInterval = 120
    static let askTimeoutRange: ClosedRange<TimeInterval> = 10...600

    /// Sent at `initialize`. Kept under 1,500 characters.
    static let instructions = """
    Masko Agent shows an animated mascot on this Mac's desktop. It already reacts on its own while agents work. Use it when it helps the person:
    - When they ask where something is on screen, or to be shown something in an app, show it: the mascot walks over and points at it. read_guide show first.
    - When something finishes or needs them while they may be away from the terminal, tell them through the mascot. read_guide talk first.
    - Never click or type for the person. One or two mascot actions in a turn.
    Other guides: mascots (installing, switching, making mascots; connecting agents; diagnostics), visits (other people's mascots).
    """

    static let tools: [MaskoMCPTool] = [
        MaskoMCPTool(
            name: "read_guide", title: "Read a guide",
            description: "How to use a group of these tools well. Topics: show, talk, mascots, visits.",
            properties: ["topic": ["type": "string", "description": "show, talk, mascots or visits."]],
            required: ["topic"], readOnly: true
        ),
        MaskoMCPTool(
            name: "get_status", title: "Status",
            description: "The mascot on the desk with its animations, the connected agents and Masko Agent's version.",
            properties: [:], required: [], readOnly: true
        ),
        MaskoMCPTool(
            name: "get_diagnostics", title: "Diagnostics",
            description: "Connection checks, problems first, for when the mascot does not react to an agent. Takes a few seconds.",
            properties: [:], required: [], readOnly: true
        ),
        MaskoMCPTool(
            name: "list_mascots", title: "List mascots",
            description: "The mascots installed on this Mac, their ids and which one is on the desk.",
            properties: [:], required: [], readOnly: true
        ),
        MaskoMCPTool(
            name: "use_mascot", title: "Use mascot",
            description: "Puts an installed mascot on the desk.",
            properties: ["id": ["type": "string", "description": "Mascot id."]],
            required: ["id"], readOnly: false
        ),
        MaskoMCPTool(
            name: "remove_mascot", title: "Remove mascot",
            description: "Removes an installed mascot; if it was on the desk, another one takes its place.",
            properties: ["id": ["type": "string", "description": "Mascot id."]],
            required: ["id"], readOnly: false
        ),
        MaskoMCPTool(
            name: "add_mascot", title: "Add mascot",
            description: "Installs a released Masko mascot from its link and puts it on the desk; adding it again updates it. Read first: read_guide mascots.",
            properties: [
                "link": ["type": "string", "description": "Release link or public canvas id."],
                "make_active": ["type": "boolean", "description": "Put it on the desk. Default true."],
            ],
            required: ["link"], readOnly: false
        ),
        MaskoMCPTool(
            name: "show_mascot", title: "Show mascot",
            description: "Puts the mascot back on the desk.",
            properties: [:], required: [], readOnly: false
        ),
        MaskoMCPTool(
            name: "hide_mascot", title: "Hide mascot",
            description: "Takes the mascot off the desk until it is shown again.",
            properties: [:], required: [], readOnly: false
        ),
        MaskoMCPTool(
            name: "say", title: "Say",
            description: "A short line in a bubble next to the mascot, up to 280 characters. Read first: read_guide talk.",
            properties: [
                "text": ["type": "string", "description": "What the mascot says."],
                "seconds": ["type": "number", "description": "How long it stays, 2 to 60. Default 6."],
            ],
            required: ["text"], readOnly: false
        ),
        MaskoMCPTool(
            name: "ask", title: "Ask the person",
            description: "A question card next to the mascot; waits and returns the answer, or no answer at the timeout. Read first: read_guide talk.",
            properties: [
                "question": ["type": "string", "description": "One or two sentences."],
                "options": ["type": "array", "items": ["type": "string"], "description": "Up to 6 short answers."],
                "timeout_seconds": ["type": "number", "description": "10 to 600. Default 120."],
            ],
            required: ["question"], readOnly: false
        ),
        MaskoMCPTool(
            name: "play", title: "Play an animation",
            description: "Plays one of the mascot's animations, in place or fitted onto something on screen. Read first: read_guide show.",
            properties: [
                "animation": ["type": "string", "description": "One of moves.animations from the status."],
                "app": ["type": "string", "description": "App of the element, such as Claude. Default: the front app."],
                "element": ["type": "string", "description": "Visible text of the target."],
                "x": ["type": "number", "description": "Or screen x, in screenshot points."],
                "y": ["type": "number", "description": "Screen y, in screenshot points."],
                "part": ["type": "string", "description": "Part to put on the target."],
                "at": ["type": "string", "description": "Moment: touch, landing, takeoff, turn, appears or disappears."],
                "say": ["type": "string", "description": "A line said while it plays."],
                "seconds": ["type": "number", "description": "Held once in place, 1 to 30. Default 4."],
            ],
            required: ["animation"], readOnly: false
        ),
        MaskoMCPTool(
            name: "move_to", title: "Move the mascot",
            description: "Walks the mascot to something on screen, a point or a corner. Read first: read_guide show.",
            properties: [
                "app": ["type": "string", "description": "App of the element, such as Claude. Default: the front app."],
                "element": ["type": "string", "description": "Visible text of the target."],
                "x": ["type": "number", "description": "Or screen x, in screenshot points."],
                "y": ["type": "number", "description": "Screen y, in screenshot points."],
                "place": ["type": "string", "description": "Or a corner: top_left, top_right, bottom_left, bottom_right, center."],
            ],
            required: [], readOnly: false
        ),
        MaskoMCPTool(
            name: "find_on_screen", title: "Find something on screen",
            description: "Where a text is in an app's windows (buttons, links, rows), best match first; lists the buttons on screen when nothing matches. Read first: read_guide show.",
            properties: [
                "text": ["type": "string", "description": "The visible text."],
                "app": ["type": "string", "description": "App to look in. Default: the front app."],
            ],
            required: ["text"], readOnly: true
        ),
        MaskoMCPTool(
            name: "debug_motion", title: "Motion debug view",
            description: "Draws the motion analysis boxes and the last fit over the mascot, to check precision.",
            properties: ["show": ["type": "boolean", "description": "true to show, false to hide."]],
            required: ["show"], readOnly: false
        ),
        MaskoMCPTool(
            name: "visit", title: "Send a visiting mascot",
            description: "Another mascot visits this screen with a message and returns the person's reply. Read first: read_guide visits.",
            properties: [
                "mascot_link": ["type": "string", "description": "The visitor's release link."],
                "message": ["type": "string", "description": "Up to 280 characters."],
                "from": ["type": "string", "description": "Who it is from."],
                "voice_clip_url": ["type": "string", "description": "Optional talking clip."],
            ],
            required: ["mascot_link"], readOnly: false
        ),
        MaskoMCPTool(
            name: "set_address", title: "Choose a visit address",
            description: "This Mac's address for mascot visits, like @sam. Read first: read_guide visits.",
            properties: [
                "handle": ["type": "string", "description": "3 to 32 lowercase letters, digits, dots, dashes or underscores."],
                "name": ["type": "string", "description": "Name shown on visits."],
            ],
            required: ["handle"], readOnly: false
        ),
        MaskoMCPTool(
            name: "add_contact", title: "Ask to visit someone",
            description: "Asks someone to accept visits from this Mac's mascot. Read first: read_guide visits.",
            properties: ["address": ["type": "string", "description": "Their address, such as @alice."]],
            required: ["address"], readOnly: false
        ),
        MaskoMCPTool(
            name: "send_visit", title: "Send the mascot to someone",
            description: "Sends the mascot with a message to a contact's screen. Read first: read_guide visits.",
            properties: [
                "to": ["type": "string", "description": "Their address, such as @alice."],
                "message": ["type": "string", "description": "Up to 280 characters."],
                "voice_clip_url": ["type": "string", "description": "Optional talking clip."],
            ],
            required: ["to"], readOnly: false
        ),
        MaskoMCPTool(
            name: "pair_remote_agent", title: "Pair a remote agent",
            description: "A code that connects an agent running on another machine, such as a Hermes on a server, to this mascot through masko.ai. Good for 10 minutes, once.",
            properties: [:], required: [], readOnly: false
        ),
        MaskoMCPTool(
            name: "list_remote_agents", title: "List remote agents",
            description: "The agents on other machines paired with this mascot through masko.ai, each with its id.",
            properties: [:], required: [], readOnly: true
        ),
        MaskoMCPTool(
            name: "unpair_remote_agent", title: "Unpair a remote agent",
            description: "Cuts a paired remote agent off for good: its key stops working at once. Pairing again needs a new code.",
            properties: ["id": ["type": "string", "description": "The paired agent's id."]],
            required: ["id"], readOnly: false
        ),
        MaskoMCPTool(
            name: "list_agents", title: "List agents",
            description: "The coding agents on this Mac and whether each is connected.",
            properties: [:], required: [], readOnly: true
        ),
        MaskoMCPTool(
            name: "connect_agent", title: "Connect agent",
            description: "Connects an installed coding agent so the mascot reacts to it.",
            properties: ["agent": ["type": "string", "description": "claude-code, codex, cursor, kimi-code, grok-build, opencode or hermes."]],
            required: ["agent"], readOnly: false
        ),
        MaskoMCPTool(
            name: "disconnect_agent", title: "Disconnect agent",
            description: "Takes an agent's hooks and this MCP entry out of its config.",
            properties: ["agent": ["type": "string", "description": "claude-code, codex, cursor, kimi-code, grok-build, opencode or hermes."]],
            required: ["agent"], readOnly: false
        ),
    ]

    private let host: any MaskoMCPHost

    init(host: any MaskoMCPHost) {
        self.host = host
    }

    /// Runs one tool. Nil when no tool has this name.
    func call(name: String, arguments: [String: Any], clientName: String? = nil) async -> MaskoMCPToolResult? {
        switch name {
        case "read_guide":
            let topic = (Self.text(arguments["topic"]) ?? "").lowercased()
            guard let guide = MaskoMCPGuides.topics[topic] else {
                return .failure("topic is show, talk, mascots or visits.")
            }
            return MaskoMCPToolResult(text: guide)
        case "get_status":
            let status = await host.status()
            return Self.encoded(StatusWithMoves(status: status, moves: host.moves()), summary: Self.statusSummary(status))
        case "get_diagnostics":
            return MaskoMCPToolResult(text: await host.diagnosticsText())
        case "list_mascots":
            let mascots = host.mascots()
            let summary = mascots.isEmpty ? "No mascot is installed." : "\(mascots.count) mascot(s) installed."
            return Self.encoded(["mascots": mascots], summary: summary)
        case "use_mascot":
            guard let id = Self.uuid(arguments["id"]) else { return .failure("id must be a mascot id from list_mascots.") }
            return host.useMascot(id: id)
                ? MaskoMCPToolResult(text: "The mascot is on the desk.")
                : .failure("No mascot has this id. Call list_mascots.")
        case "remove_mascot":
            guard let id = Self.uuid(arguments["id"]) else { return .failure("id must be a mascot id from list_mascots.") }
            switch host.removeMascot(id: id) {
            case let .removed(name, newActive):
                let next = newActive.map { " \($0.name) is on the desk now." } ?? ""
                return MaskoMCPToolResult(text: "Removed \(name).\(next)")
            case .notFound:
                return .failure("No mascot has this id. Call list_mascots.")
            }
        case "add_mascot":
            return await addMascot(arguments)
        case "show_mascot":
            let changed = host.setMascotShown(true)
            return MaskoMCPToolResult(text: changed ? "The mascot is on the desk." : "The mascot was already on the desk.")
        case "hide_mascot":
            let changed = host.setMascotShown(false)
            return MaskoMCPToolResult(text: changed ? "The mascot is hidden." : "The mascot was already hidden.")
        case "say":
            return say(arguments)
        case "ask":
            return await ask(arguments, clientName: clientName)
        case "play":
            return await play(arguments)
        case "move_to":
            return await move(arguments)
        case "find_on_screen":
            return find(arguments)
        case "pair_remote_agent":
            guard let pairing = await host.pairRemoteAgent() else {
                return .failure("masko.ai could not be reached. Try again in a moment.")
            }
            // pair.py talks to masko.ai unless told otherwise: name the server
            // when this app uses another one (a dev build), or the pairing
            // would go to the wrong place.
            let server = AgentRelayClient.baseURL == "https://masko.ai" ? "" : " \(AgentRelayClient.baseURL)"
            return MaskoMCPToolResult(text: "Pairing code \(pairing.code), good for 10 minutes. On the remote machine, with the Masko Agent Hermes plugin installed, run: python3 ~/.hermes/plugins/masko-agent/pair.py \(pairing.code)\(server)")
        case "list_remote_agents":
            guard let agents = await host.remoteAgents() else {
                return .failure("masko.ai could not be reached. Try again in a moment.")
            }
            guard !agents.isEmpty else { return MaskoMCPToolResult(text: "No remote agent is paired with this Mac.") }
            let lines = agents.map { agent in
                "- \(agent.label) (id \(agent.id))" + (agent.lastUsedAt.map { ", last seen \($0)" } ?? "")
            }
            return MaskoMCPToolResult(text: "Paired remote agents:\n" + lines.joined(separator: "\n"))
        case "unpair_remote_agent":
            guard let id = Self.text(arguments["id"]) else { return .failure("id is required. Call list_remote_agents.") }
            return await host.unpairRemoteAgent(id)
                ? MaskoMCPToolResult(text: "Unpaired. That agent can no longer reach this Mac.")
                : .failure("No paired agent has this id, or masko.ai could not be reached. Call list_remote_agents.")
        case "debug_motion":
            let show = (arguments["show"] as? Bool) ?? true
            return host.setMotionDebug(show)
                ? MaskoMCPToolResult(text: show ? "The motion debug view is on." : "The motion debug view is off.")
                : .failure("No mascot is on the desk.")
        case "visit":
            return await visit(arguments, clientName: clientName)
        case "set_address":
            guard let handle = Self.text(arguments["handle"]) else { return .failure("handle is required.") }
            let address = handle.lowercased().replacingOccurrences(of: "@", with: "")
            switch await host.setVisitAddress(handle: address, displayName: Self.text(arguments["name"])) {
            case let .success(saved): return MaskoMCPToolResult(text: "This Mac's visit address is @\(saved).")
            case let .failure(error): return .failure(error.message)
            }
        case "add_contact":
            guard let address = Self.text(arguments["address"]) else { return .failure("address is required.") }
            switch await host.requestVisitContact(address) {
            case .success("accepted"): return MaskoMCPToolResult(text: "\(address) already accepts visits. Use send_visit.")
            case .success: return MaskoMCPToolResult(text: "Asked. \(address) sees the request on their screen; send_visit works once they accept.")
            case let .failure(error): return .failure(error.message)
            }
        case "send_visit":
            guard let address = Self.text(arguments["to"]) else { return .failure("to is required.") }
            let message = Self.text(arguments["message"]).map { String($0.prefix(Self.sayMaxCharacters)) }
            switch await host.sendVisit(to: address, message: message, voiceClipUrl: Self.text(arguments["voice_clip_url"])) {
            case .success: return MaskoMCPToolResult(text: "Sent. The mascot visits \(address) when their Mac is on; their answer comes back here as a visit.")
            case let .failure(error): return .failure(error.message)
            }
        case "list_agents":
            return Self.encoded(["agents": await host.agents()], summary: nil)
        case "connect_agent", "disconnect_agent":
            return await setAgent(arguments, connect: name == "connect_agent")
        default:
            return nil
        }
    }

    // MARK: - Tool bodies

    private func play(_ arguments: [String: Any]) async -> MaskoMCPToolResult {
        guard let animation = Self.text(arguments["animation"]) else { return .failure("animation is required.") }
        let seconds = min(30, max(1, (arguments["seconds"] as? NSNumber)?.doubleValue ?? 4))
        let target: CGPoint?
        switch self.target(arguments) {
        case let .success(point): target = point
        case let .failure(error): return .failure(error.message)
        }
        if let line = Self.text(arguments["say"]) { _ = host.say(String(line.prefix(Self.sayMaxCharacters)), seconds: max(6, seconds + 2)) }
        switch await host.performMascot(animation, at: target, part: Self.text(arguments["part"]), moment: Self.text(arguments["at"]), seconds: seconds) {
        case .noMascot:
            return .failure("No mascot is on the desk. Call show_mascot first.")
        case let .noAnimation(known):
            return .failure(known.isEmpty
                ? "The mascot on the desk has no animations an agent can play."
                : "The mascot has no animation \"\(animation)\". It has: \(known.joined(separator: ", ")).")
        case let .noMoment(known):
            return .failure(known.isEmpty
                ? "\(animation) has no moments; leave at out."
                : "\(animation) has no moment \"\(Self.text(arguments["at"]) ?? "")\". It has: \(known.joined(separator: ", ")).")
        case let .played(walked, played, part, moment):
            guard let target else { return MaskoMCPToolResult(text: "Playing \(played) for \(Int(seconds)) s.") }
            var how = ""
            if let part { how += " with its \(part)" }
            if let moment { how += " at its \(moment)" }
            if part == nil && moment == nil { how = " beside it" }
            return MaskoMCPToolResult(text: "The mascot \(walked ? "walked over and " : "")played \(played)\(how) on x \(Int(target.x)), y \(Int(target.y)).")
        }
    }

    private func move(_ arguments: [String: Any]) async -> MaskoMCPToolResult {
        let target: CGPoint
        switch self.target(arguments) {
        case let .success(point?): target = point
        case .success(nil): return .failure("Give element (with app), or x and y, or place.")
        case let .failure(error): return .failure(error.message)
        }
        switch await host.moveMascot(to: target) {
        case .noMascot:
            return .failure("No mascot is on the desk. Call show_mascot first.")
        case let .done(walked, x, y):
            return MaskoMCPToolResult(text: "The mascot \(walked ? "walked" : "glided") and is now at x \(Int(x)), y \(Int(y)).")
        }
    }

    private func find(_ arguments: [String: Any]) -> MaskoMCPToolResult {
        guard let text = Self.text(arguments["text"]) else { return .failure("text is required.") }
        switch host.findOnScreen(text, app: Self.text(arguments["app"])) {
        case let .success(found):
            let rows = found.prefix(10).map { e in
                ["role": e.role, "text": e.label, "x": Int(e.center.x), "y": Int(e.center.y), "width": Int(e.frame.width), "height": Int(e.frame.height)] as [String: Any]
            }
            let data = (try? JSONSerialization.data(withJSONObject: ["found": rows], options: [.prettyPrinted, .sortedKeys])) ?? Data()
            return MaskoMCPToolResult(text: "\(found.count) match(es), best first. x and y are each one's centre.\n" + (String(data: data, encoding: .utf8) ?? ""), structured: ["found": rows])
        case let .failure(failure):
            return .failure(Self.message(failure))
        }
    }

    /// The screen point an agent named: an element found through
    /// Accessibility, x and y, a window spot or a corner. Nil when none.
    private func target(_ arguments: [String: Any]) -> Result<CGPoint?, TargetError> {
        if let element = Self.text(arguments["element"]) {
            switch host.findOnScreen(element, app: Self.text(arguments["app"])) {
            case let .success(found):
                guard let best = found.first else { return .failure(TargetError("Nothing on screen reads \"\(element)\".")) }
                return .success(best.center)
            case let .failure(failure):
                return .failure(TargetError(Self.message(failure)))
            }
        }
        guard ["x", "y", "place"].contains(where: { arguments[$0] != nil }) else { return .success(nil) }
        switch MaskoMCPScreenTarget.resolve(arguments) {
        case let .success(point): return .success(point)
        case let .failure(message): return .failure(TargetError(message))
        }
    }

    struct TargetError: Error {
        let message: String
        init(_ message: String) { self.message = message }
    }

    private static func message(_ failure: ScreenElementFinder.Failure) -> String {
        switch failure {
        case .noPermission:
            return "Masko Agent needs the Accessibility permission to find things on screen: System Settings > Privacy & Security > Accessibility. Give x and y meanwhile."
        case let .noApp(name):
            return "\(name) is not open."
        case let .notFound(nearest, onScreen):
            var text = "Nothing on screen has this text."
            if !onScreen.isEmpty {
                text += " These buttons and links are on screen, in the app's language; pick the one that means what you want and use its exact text: \(onScreen.map { "\"\($0)\"" }.joined(separator: ", "))."
            }
            if !nearest.isEmpty { text += " Spelled close: \(nearest.prefix(3).map { "\"\($0)\"" }.joined(separator: ", "))." }
            return text
        }
    }

    private func visit(_ arguments: [String: Any], clientName: String?) async -> MaskoMCPToolResult {
        guard let link = (arguments["mascot_link"] as? String)?.trimmingCharacters(in: .whitespaces), !link.isEmpty else {
            return .failure("mascot_link is required.")
        }
        if case let .failure(error) = MascotReleaseLink.parse(link) { return .failure(error.localizedDescription) }
        let visit = MascotVisit(
            id: UUID().uuidString,
            fromName: (arguments["from"] as? String) ?? clientName ?? "A visitor",
            fromAddress: nil,
            mascotLink: link,
            message: (arguments["message"] as? String).map { String($0.prefix(Self.sayMaxCharacters)) },
            voiceClipUrl: arguments["voice_clip_url"] as? String
        )
        switch await host.visit(visit) {
        case .ok: return MaskoMCPToolResult(text: "The visitor came and went. The person said OK.")
        case let .reply(text): return MaskoMCPToolResult(text: "The person replied: \(text)")
        case .timedOut: return MaskoMCPToolResult(text: "The visitor came and went. The person did not answer.")
        case .report: return MaskoMCPToolResult(text: "The person reported this visit.")
        }
    }

    private func addMascot(_ arguments: [String: Any]) async -> MaskoMCPToolResult {
        guard let raw = arguments["link"] as? String else { return .failure("link is required.") }
        let link: MascotReleaseLink
        switch MascotReleaseLink.parse(raw) {
        case let .success(parsed): link = parsed
        case let .failure(error): return .failure(error.localizedDescription)
        }
        let makeActive = arguments["make_active"] as? Bool ?? true
        switch await host.addMascot(link, makeActive: makeActive) {
        case let .added(mascot, isNew):
            // A link from a signed-in Masko MCP links this Mac to that account, once.
            if let code = MascotReleaseLink.claimCode(in: raw) {
                Task.detached { await AgentInstallToken.claim(code) }
            }
            let verb = isNew ? "Added" : "Updated"
            let place = mascot.active ? " It is on the desk." : ""
            return Self.encoded(mascot, summary: "\(verb) \(mascot.name).\(place)")
        case let .failed(message):
            return .failure(message)
        }
    }

    private func say(_ arguments: [String: Any]) -> MaskoMCPToolResult {
        let text = (arguments["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !text.isEmpty else { return .failure("text is required.") }
        guard text.count <= Self.sayMaxCharacters else {
            return .failure("text is \(text.count) characters; keep it to \(Self.sayMaxCharacters).")
        }
        let seconds = min(max(Self.number(arguments["seconds"]) ?? 6, 2), 60)
        return host.say(text, seconds: seconds)
            ? MaskoMCPToolResult(text: "The mascot said it.")
            : .failure("No mascot is on the desk. Call show_mascot or add_mascot first.")
    }

    private func ask(_ arguments: [String: Any], clientName: String?) async -> MaskoMCPToolResult {
        let question = (arguments["question"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !question.isEmpty else { return .failure("question is required.") }
        guard question.count <= 500 else { return .failure("question is too long; keep it under 500 characters.") }
        var options: [String] = []
        if let raw = arguments["options"] {
            guard let list = raw as? [Any], list.allSatisfy({ $0 is String }) else {
                return .failure("options must be a list of strings.")
            }
            options = list.compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            guard options.count <= Self.askMaxOptions else {
                return .failure("Give at most \(Self.askMaxOptions) options.")
            }
        }
        let requested = Self.number(arguments["timeout_seconds"]) ?? Self.askDefaultTimeout
        let timeout = min(max(requested, Self.askTimeoutRange.lowerBound), Self.askTimeoutRange.upperBound)
        switch await host.ask(question: question, options: options, timeout: timeout, askedBy: clientName) {
        case let .answered(answer):
            return MaskoMCPToolResult(text: answer, structured: ["answered": true, "answer": answer])
        case .noAnswer:
            return MaskoMCPToolResult(text: "no answer", structured: ["answered": false, "reason": "timeout"])
        case .dismissed:
            return MaskoMCPToolResult(text: "no answer (the person closed the question)", structured: ["answered": false, "reason": "dismissed"])
        case let .unavailable(message):
            return .failure(message)
        }
    }

    private func setAgent(_ arguments: [String: Any], connect: Bool) async -> MaskoMCPToolResult {
        guard let target = Self.agentTarget(arguments["agent"]) else {
            let ids = AgentConnectionTarget.allCases.map(\.rawValue).joined(separator: ", ")
            return .failure("agent must be one of: \(ids).")
        }
        switch await host.setAgentConnected(target, connected: connect) {
        case .connected:
            return MaskoMCPToolResult(text: "\(target.displayName) is connected. Restart its sessions to load the hooks.")
        case .disconnected:
            return MaskoMCPToolResult(text: "\(target.displayName) is disconnected.")
        case .notInstalled:
            return .failure("\(target.displayName) is not installed on this Mac.")
        case .busy:
            return .failure("Another agent is being connected. Try again in a few seconds.")
        case let .failed(message):
            return .failure("Could not change \(target.displayName): \(message)")
        }
    }

    // MARK: - Helpers

    static func agentTarget(_ value: Any?) -> AgentConnectionTarget? {
        guard let raw = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !raw.isEmpty else { return nil }
        let squashed = raw.replacingOccurrences(of: " ", with: "-").replacingOccurrences(of: "_", with: "-")
        if let target = AgentConnectionTarget(rawValue: squashed) { return target }
        if squashed == "claude" { return .claudeCode }
        if squashed == "kimi" { return .kimiCode }
        if squashed == "grok" { return .grokBuild }
        if squashed == "open-code" { return .openCode }
        return AgentConnectionTarget.allCases.first {
            $0.displayName.lowercased().replacingOccurrences(of: " ", with: "-") == squashed
        }
    }

    static func statusSummary(_ status: MaskoMCPStatus) -> String {
        let mascot = status.mascot.map { "\($0.name) (\(status.mascotShown ? "shown" : status.snoozed ? "snoozed" : "hidden"))" }
            ?? "no mascot"
        let connected = status.agents.filter { $0.status == AgentConnectionStatus.connected.rawValue }.map(\.name)
        let agents = connected.isEmpty ? "no agent connected" : "connected: " + connected.joined(separator: ", ")
        return "\(status.app) \(status.version), \(mascot), \(agents), server \(status.serverState) on port \(status.serverPort)."
    }

    /// A non-empty trimmed string argument, else nil.
    private static func text(_ value: Any?) -> String? {
        guard let raw = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        return raw
    }

    private static func uuid(_ value: Any?) -> UUID? {
        (value as? String).flatMap { UUID(uuidString: $0.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    private static func number(_ value: Any?) -> Double? {
        if value is Bool { return nil }
        if let number = value as? NSNumber { return number.doubleValue }
        if let string = value as? String { return Double(string) }
        return nil
    }

    /// The value as pretty JSON text, with the same object as
    /// `structuredContent`, after an optional one-line summary.
    private static func encoded<T: Encodable>(_ value: T, summary: String?) -> MaskoMCPToolResult {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(value),
              let json = String(data: data, encoding: .utf8) else {
            return .failure("Could not encode the answer.")
        }
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let text = summary.map { "\($0)\n\(json)" } ?? json
        return MaskoMCPToolResult(text: text, structured: object)
    }
}

/// Where on the screen an agent means: x and y, an app's front window and a
/// spot on it, or a corner. Points come back with the origin at the top left
/// of the main display.
/// A screen point an agent gives without an element: x and y (screenshot
/// points, top-left origin of the main display) or a corner.
enum MaskoMCPScreenTarget {
    enum Result { case success(CGPoint); case failure(String) }

    static func resolve(_ arguments: [String: Any]) -> Result {
        if let x = (arguments["x"] as? NSNumber)?.doubleValue, let y = (arguments["y"] as? NSNumber)?.doubleValue {
            return .success(CGPoint(x: x, y: y))
        }
        if let place = arguments["place"] as? String, let screen = NSScreen.screens.first {
            let f = screen.frame
            let inset: CGFloat = 140
            switch place {
            case "top_left": return .success(CGPoint(x: inset, y: inset))
            case "top_right": return .success(CGPoint(x: f.width - inset, y: inset))
            case "bottom_left": return .success(CGPoint(x: inset, y: f.height - inset))
            case "bottom_right": return .success(CGPoint(x: f.width - inset, y: f.height - inset))
            case "center": return .success(CGPoint(x: f.width / 2, y: f.height / 2))
            default: return .failure("place must be top_left, top_right, bottom_left, bottom_right or center.")
            }
        }
        return .failure("Give x and y together.")
    }
}

/// get_status: the status, plus what the mascot can do for an agent.
private struct StatusWithMoves: Encodable {
    let status: MaskoMCPStatus
    let moves: MaskoMCPMoves?

    func encode(to encoder: Encoder) throws {
        try status.encode(to: encoder)
        var container = encoder.container(keyedBy: Key.self)
        try container.encodeIfPresent(moves, forKey: .moves)
    }

    private enum Key: String, CodingKey { case moves }
}
