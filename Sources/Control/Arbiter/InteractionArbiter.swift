import Foundation

struct ActiveInteractionSnapshot {
    let id: UUID
    let request: InteractionRequest
    let resolvedToolUseId: String?
}

enum InteractionAdmissionDecision: Equatable {
    case accept(resolvedToolUseId: String?)
    case duplicate
}

enum InteractionArbiter {
    static func resolveAdmission(
        request: InteractionRequest,
        cachedToolUseId: String?,
        activeInteractions: [ActiveInteractionSnapshot]
    ) -> InteractionAdmissionDecision {
        let resolvedToolUseId = request.toolUseId ?? cachedToolUseId
        guard let sessionId = request.sessionId else {
            return .accept(resolvedToolUseId: resolvedToolUseId)
        }

        if let resolvedToolUseId,
           activeInteractions.contains(where: {
               $0.request.sessionId == sessionId
                   && ($0.request.toolUseId == resolvedToolUseId || $0.resolvedToolUseId == resolvedToolUseId)
           }) {
            return .duplicate
        }

        // Same input as an open card: the same hook sent twice. Two calls
        // whose tool-use ids are both known and differ are two calls, even
        // with identical input (invariant I04).
        let incoming = canonicalInputSignature(request.toolInput)
        if activeInteractions.contains(where: {
            let existingId = $0.request.toolUseId ?? $0.resolvedToolUseId
            let distinctCalls = resolvedToolUseId != nil && existingId != nil
            return $0.request.sessionId == sessionId
                && $0.request.agentId == request.agentId
                && $0.request.toolName == request.toolName
                && !distinctCalls
                && canonicalInputSignature($0.request.toolInput) == incoming
        }) {
            return .duplicate
        }

        return .accept(resolvedToolUseId: resolvedToolUseId)
    }

    private static func canonicalInputSignature(_ input: [String: AnyCodable]?) -> String {
        guard let input else { return "" }
        let raw = input.mapValues(\.value)
        if JSONSerialization.isValidJSONObject(raw),
           let data = try? JSONSerialization.data(withJSONObject: raw, options: [.sortedKeys]),
           let signature = String(data: data, encoding: .utf8) {
            return signature
        }
        return raw.description
    }
}
