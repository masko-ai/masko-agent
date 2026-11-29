import Foundation

/// Normalized session fact consumed by shared session memory and stats.
///
/// Connector payloads such as ``AgentEvent`` stay at the connector/app
/// boundary. Session memory should receive only facts that are honest for all
/// agent apps: session started, work began, compacting began, work became
/// idle, session ended, and subagent count changes.
struct AgentSessionEvent: Equatable {
    enum Kind: Equatable {
        case started
        case running
        case compacting
        case idle
        case ended
        case subagentStarted(id: String?)
        case subagentStopped(id: String?)
    }

    let sessionId: String
    let kind: Kind
    let projectDir: String?
    let projectName: String?
    let source: AgentSource
    let toolName: String?
    let terminalPid: Int?
    let shellPid: Int?
    let transcriptPath: String?
    /// The Claude desktop app's id for the conversation, when it runs there.
    let hostSessionId: String?
    /// The person's message, on the event that sends one.
    let prompt: String?
    /// The agent's own name for the session, when its event carries one.
    let agentTitle: String?
    let occurredAt: Date
    /// What the agent does inside its turn once this event lands, until the
    /// next event: reading files, thinking, or neither.
    let activityDetail: AgentSessionActivity.Detail

    init(
        sessionId: String,
        kind: Kind,
        projectDir: String? = nil,
        projectName: String? = nil,
        source: AgentSource = .unknown,
        toolName: String? = nil,
        terminalPid: Int? = nil,
        shellPid: Int? = nil,
        transcriptPath: String? = nil,
        hostSessionId: String? = nil,
        prompt: String? = nil,
        agentTitle: String? = nil,
        occurredAt: Date = Date(),
        activityDetail: AgentSessionActivity.Detail = .other
    ) {
        self.sessionId = sessionId
        self.kind = kind
        self.projectDir = projectDir
        self.projectName = projectName
        self.source = source
        self.toolName = toolName
        self.terminalPid = terminalPid
        self.shellPid = shellPid
        self.transcriptPath = transcriptPath
        self.hostSessionId = hostSessionId
        self.prompt = prompt
        self.agentTitle = agentTitle
        self.occurredAt = occurredAt
        self.activityDetail = activityDetail
    }
}

/// Read-only session state returned to the Agent App that owns the session.
/// SessionStore owns persistence and reconciliation. Agent Apps own the
/// behavior requests they derive from these facts.
struct AgentSessionActivity: Equatable {
    enum Phase: Equatable {
        case idle
        case running
        case compacting
    }

    /// What a running session does right now, sent to the mascot as a held
    /// action next to "working".
    enum Detail: Equatable {
        /// Running a tool other than a read, or no event says.
        case other
        case reading
        case thinking
        /// Running a named tool. `candidates` are action names, most
        /// specific first (`tool:linear.create_issue`, then `tool:linear`):
        /// the app holds the first one the mascot's canvas listens to.
        case tool(candidates: [String])

        /// The `action::{name}` the Agent App holds for this detail.
        var actionName: String? {
            switch self {
            case .other, .tool: nil
            case .reading: "reading"
            case .thinking: "thinking"
            }
        }

        /// The action to hold, given which inputs the canvas listens to.
        func resolvedActionName(supports: (String) -> Bool) -> String? {
            guard case let .tool(candidates) = self else { return actionName }
            return candidates.first { supports(MascotCanvasInput.Action.inputName(for: $0)) }
        }
    }

    let sessionId: String
    let phase: Phase
    var detail: Detail = .other
    /// The session's name (``AgentSessionTitles``), when known.
    var title: String? = nil
}

struct AgentSessionActivitySubscription: Hashable {
    let id: UUID

    static func placeholder() -> AgentSessionActivitySubscription {
        AgentSessionActivitySubscription(id: UUID())
    }
}
