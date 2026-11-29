import Foundation

enum ActiveInteractionNotificationFactory {
    static func makeMessage(for request: InteractionRequest) -> NotificationMessage? {
        switch request.notificationType {
        case "permission_prompt":
            return make(
                request: request,
                title: request.title ?? "Permission Required",
                body: request.message ?? "\(request.assistantDisplayName) needs your approval",
                category: .permissionRequest,
                payloadType: PayloadType.claudePermission,
                payload: permissionPayload(for: request)
            )
        case "elicitation_dialog":
            let body = request.message ?? "\(request.assistantDisplayName) needs your input"
            return make(
                request: request,
                title: request.title ?? "Input Needed",
                body: body,
                category: .elicitationDialog,
                payloadType: PayloadType.claudeElicitation,
                payload: elicitationPayload(for: request, promptText: body)
            )
        case .some:
            return nil
        case nil:
            let isAsk = request.toolName == "AskUserQuestion"
            let body = permissionBody(for: request)
            return make(
                request: request,
                title: isAsk ? "Question" : "Permission Requested",
                body: body,
                category: isAsk ? .elicitationDialog : .permissionRequest,
                payloadType: isAsk ? PayloadType.claudeElicitation : PayloadType.claudePermission,
                payload: isAsk
                    ? elicitationPayload(for: request, promptText: body)
                    : permissionPayload(for: request)
            )
        }
    }

    private static func make(
        request: InteractionRequest,
        title: String,
        body: String?,
        category: NotificationCategory,
        payloadType: String,
        payload: Data?
    ) -> NotificationMessage {
        let source = ControlSource(request.source)
        return NotificationMessage(
            id: UUID(),
            kind: .request,
            category: category,
            priority: .high,
            source: source.legacyAgentSource,
            sourceId: source.rawId,
            title: title,
            body: body,
            createdAt: Date(),
            isRead: false,
            readAt: nil,
            resolution: .pending,
            resolvedAt: nil,
            snoozedUntil: nil,
            archivedAt: nil,
            isActive: true,
            payloadType: payloadType,
            payload: payload
        )
    }

    private static func permissionPayload(for request: InteractionRequest) -> Data? {
        let payload = ClaudePermissionPayload(
            toolName: request.toolName ?? "Unknown",
            projectName: request.projectName,
            sessionId: request.sessionId,
            agentId: request.agentId,
            toolUseId: request.toolUseId,
            eventId: request.id,
            assistantName: request.assistantDisplayName
        )
        return try? JSONEncoder().encode(payload)
    }

    private static func elicitationPayload(for request: InteractionRequest, promptText: String) -> Data? {
        let payload = ClaudeElicitationPayload(
            sessionId: request.sessionId,
            projectName: request.projectName,
            assistantName: request.assistantDisplayName,
            promptText: promptText
        )
        return try? JSONEncoder().encode(payload)
    }

    private static func permissionBody(for request: InteractionRequest) -> String {
        if request.toolName == "AskUserQuestion",
           let questions = request.toolInput?["questions"]?.value as? [Any],
           let firstQuestion = questions.first,
           let question = (firstQuestion as? [String: Any])?["question"] as? String {
            return question
        }

        if request.toolName == "AskUserQuestion",
           let questions = request.toolInput?["questions"]?.value as? [[String: AnyCodable]],
           let firstQuestion = questions.first,
           let question = firstQuestion["question"]?.value as? String {
            return question
        }

        if let message = request.message, !message.isEmpty { return message }
        return "\(request.assistantDisplayName) wants to use \(request.toolName ?? "a tool") in \(request.projectName ?? "a project")"
    }
}
