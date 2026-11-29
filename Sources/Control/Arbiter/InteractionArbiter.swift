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

        let incoming = canonicalInputSignature(request.toolInput)
        if activeInteractions.contains(where: {
            $0.request.sessionId == sessionId
                && $0.request.agentId == request.agentId
                && $0.request.toolName == request.toolName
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
