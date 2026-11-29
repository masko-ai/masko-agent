import Foundation
import GRDB

// MARK: - Shared enums

enum NotificationKind: String, Codable, CaseIterable, Sendable {
    case toast = "passive"
    case request = "permission"

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        switch raw {
        case "passive": self = .toast
        case "permission", "elicitation", "question": self = .request
        default: self = .toast
        }
    }
}

enum NotificationCategory: String, Codable, CaseIterable, Sendable {
    case permissionRequest = "permission_request"
    case idleAlert         = "idle_alert"
    case elicitationDialog = "elicitation_dialog"
    case sessionLifecycle  = "session_lifecycle"
    case taskCompleted     = "task_completed"
    case toolFailed        = "tool_failed"
    case generationComplete = "generation_complete"
    case generationFailed   = "generation_failed"
    case auth
    case system
    case pluginNotification = "plugin_notification"
}

enum NotificationPriority: String, Codable, Sendable {
    case low, normal, high, urgent
}

enum ResolutionOutcome: String, Codable, Sendable {
    case pending, allowed, denied, expired, unknown
}

struct NotificationCounts: Equatable, Sendable {
    var pendingTotal: Int = 0
    var activeRequests: Int = 0
    var activeElicitations: Int = 0
    var unread: Int = 0
    var activeBySource: [String: Int] = [:]
    var unreadBySource: [String: Int] = [:]
}

// MARK: - Payloads

enum PayloadType {
    // Claude Code
    static let claudePermission  = "claude.permission"
    static let claudeElicitation = "claude.elicitation"
    static let claudeInfo        = "claude.info"
    // Plugin generic
    static let ask   = "ask"
    static let toast = "toast"
    // System / internal
    static let system = "system"
}

struct ClaudePermissionPayload: Codable, Equatable, Sendable {
    var toolName: String
    var projectName: String?
    var sessionId: String?
    var agentId: String?
    var toolUseId: String?
    var eventId: UUID?
    var assistantName: String?
}

struct ClaudeElicitationPayload: Codable, Equatable, Sendable {
    var sessionId: String?
    var projectName: String?
    var assistantName: String?
    var promptText: String
}

/// Catch-all for passive Claude notifications - task complete, session
/// start/end, idle alert, tool failed, pre-compact. The semantic distinction
/// lives in the row's `category` column.
struct ClaudeInfoPayload: Codable, Equatable, Sendable {
    var sessionId: String?
    var projectName: String?
    var assistantName: String?
    var detail: String?
}

struct AskOption: Codable, Equatable, Sendable, Identifiable {
    var id: String { label }
    var label: String
    var description: String?
}

struct AskPayload: Codable, Equatable, Sendable {
    var pluginId: String
    var capabilityId: String?
    var title: String
    var body: String?
    var options: [AskOption]
    var allowTextInput: Bool
}

struct ToastPayload: Codable, Equatable, Sendable {
    var pluginId: String
    var title: String
    var body: String?
}

struct SystemPayload: Codable, Equatable, Sendable {
    var sourceLabel: String
    var title: String
    var body: String?
}

// MARK: - Row

struct NotificationMessage: Identifiable, Codable, Equatable, Sendable {
    var id: UUID

    var kind: NotificationKind
    var category: NotificationCategory
    var priority: NotificationPriority
    var source: AgentSource
    var sourceId: String
    var title: String
    var body: String?

    var createdAt: Date
    var isRead: Bool
    var readAt: Date?
    var resolution: ResolutionOutcome
    var resolvedAt: Date?
    var snoozedUntil: Date?
    var archivedAt: Date?
    var isActive: Bool

    /// Identifies which renderer and payload struct applies to this row.
    var payloadType: String

    /// Opaque Codable bytes, decoded by the registered renderer for
    /// `payloadType`.
    var payload: Data?

    func isPending(at now: Date = Date()) -> Bool {
        guard resolution == .pending, archivedAt == nil else { return false }
        if let until = snoozedUntil, until > now { return false }
        return true
    }

    func decode<T: Decodable>(_ type: T.Type = T.self) -> T? {
        guard let payload else { return nil }
        return try? JSONDecoder().decode(T.self, from: payload)
    }
}

extension NotificationMessage: FetchableRecord, PersistableRecord, TableRecord {
    static let databaseTableName = "notifications"

    enum Columns {
        static let id           = Column(CodingKeys.id)
        static let kind         = Column(CodingKeys.kind)
        static let category     = Column(CodingKeys.category)
        static let priority     = Column(CodingKeys.priority)
        static let source       = Column(CodingKeys.source)
        static let sourceId     = Column(CodingKeys.sourceId)
        static let title        = Column(CodingKeys.title)
        static let body         = Column(CodingKeys.body)
        static let createdAt    = Column(CodingKeys.createdAt)
        static let isRead       = Column(CodingKeys.isRead)
        static let readAt       = Column(CodingKeys.readAt)
        static let resolution   = Column(CodingKeys.resolution)
        static let resolvedAt   = Column(CodingKeys.resolvedAt)
        static let snoozedUntil = Column(CodingKeys.snoozedUntil)
        static let archivedAt   = Column(CodingKeys.archivedAt)
        static let isActive     = Column(CodingKeys.isActive)
        static let payloadType  = Column(CodingKeys.payloadType)
        static let payload      = Column(CodingKeys.payload)
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, category, priority, source, title, body
        case sourceId     = "source_id"
        case createdAt    = "created_at"
        case isRead       = "is_read"
        case readAt       = "read_at"
        case resolution
        case resolvedAt   = "resolved_at"
        case snoozedUntil = "snoozed_until"
        case archivedAt   = "archived_at"
        case isActive     = "is_active"
        case payloadType  = "payload_type"
        case payload      = "payload"
    }
}
