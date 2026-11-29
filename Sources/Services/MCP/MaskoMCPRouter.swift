import Foundation

/// What `POST /mcp` answers: a JSON-RPC message, or 202 with no body for a
/// notification (JSON-RPC sends nothing back for those).
enum MaskoMCPHTTPReply: Equatable, Sendable {
    case json(Data)
    case accepted
}

/// The local Masko MCP: JSON-RPC 2.0 over the app's loopback server, the
/// way MCP's Streamable HTTP transport sends it (one message per POST, a
/// JSON answer, no event stream). Agents reach it through the stdio bridge
/// `masko-agent-mcp`, which forwards each stdin line here.
///
/// It speaks only what the tools need: `initialize`, `ping`, `tools/list`,
/// `tools/call` and notifications. Each request is answered on its own, so
/// nothing is kept between calls and a bridge restart loses nothing.
///
/// Performance: one JSON parse and one encode per call; the tools run on
/// the main actor, and only `ask` waits (for the person, up to its timeout).
@MainActor
final class MaskoMCPRouter {
    /// Newest first. An unknown requested version gets the newest.
    static let supportedProtocolVersions = ["2025-06-18", "2025-03-26", "2024-11-05"]
    static let serverName = "masko-agent"

    enum ErrorCode: Int {
        case parseError = -32700
        case invalidRequest = -32600
        case methodNotFound = -32601
        case invalidParams = -32602
    }

    private let toolbox: MaskoMCPToolbox
    private let serverVersion: String

    init(toolbox: MaskoMCPToolbox, serverVersion: String = MaskoMCPRouter.appVersion) {
        self.toolbox = toolbox
        self.serverVersion = serverVersion
    }

    nonisolated static var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
    }

    /// Handles one HTTP body. `clientName` is the agent's name as its
    /// bridge reported it from `initialize`, shown on question cards.
    func handle(_ body: Data, clientName: String? = nil) async -> MaskoMCPHTTPReply {
        guard let object = try? JSONSerialization.jsonObject(with: body) else {
            return .json(Self.error(id: nil, code: .parseError, message: "Body is not JSON"))
        }
        guard let message = object as? [String: Any] else {
            // MCP 2025-06-18 dropped batches; one message per request.
            return .json(Self.error(id: nil, code: .invalidRequest, message: "Send one JSON-RPC message per request"))
        }
        let id = message["id"]
        let hasId = id != nil && !(id is NSNull)
        guard message["jsonrpc"] as? String == "2.0",
              let method = message["method"] as? String else {
            // An answer from the client (to a request we never send) or junk.
            if !hasId, message["result"] != nil || message["error"] != nil { return .accepted }
            return .json(Self.error(id: id, code: .invalidRequest, message: "Expected a JSON-RPC 2.0 request"))
        }
        guard hasId else {
            // notifications/initialized, notifications/cancelled, ...: nothing to answer.
            return .accepted
        }
        let params = message["params"] as? [String: Any] ?? [:]

        switch method {
        case "initialize":
            return .json(Self.result(id: id, initializeResult(params: params)))
        case "ping":
            return .json(Self.result(id: id, [:]))
        case "tools/list":
            return .json(Self.result(id: id, ["tools": MaskoMCPToolbox.tools.map(\.listing)]))
        case "tools/call":
            guard let name = params["name"] as? String else {
                return .json(Self.error(id: id, code: .invalidParams, message: "tools/call needs a tool name"))
            }
            let arguments = params["arguments"] as? [String: Any] ?? [:]
            guard let result = await toolbox.call(name: name, arguments: arguments, clientName: clientName) else {
                return .json(Self.error(id: id, code: .invalidParams, message: "Unknown tool: \(name)"))
            }
            return .json(Self.result(id: id, result.payload))
        default:
            return .json(Self.error(id: id, code: .methodNotFound, message: "Method not found: \(method)"))
        }
    }

    private func initializeResult(params: [String: Any]) -> [String: Any] {
        let requested = params["protocolVersion"] as? String
        let version = requested.flatMap { Self.supportedProtocolVersions.contains($0) ? $0 : nil }
            ?? Self.supportedProtocolVersions[0]
        return [
            "protocolVersion": version,
            "capabilities": ["tools": ["listChanged": false]],
            "serverInfo": ["name": Self.serverName, "title": AppIdentity.productName, "version": serverVersion],
            "instructions": MaskoMCPToolbox.instructions,
        ]
    }

    // MARK: - JSON-RPC envelopes

    static func result(id: Any?, _ result: [String: Any]) -> Data {
        encode(["jsonrpc": "2.0", "id": id ?? NSNull(), "result": result])
    }

    static func error(id: Any?, code: ErrorCode, message: String) -> Data {
        encode([
            "jsonrpc": "2.0",
            "id": id ?? NSNull(),
            "error": ["code": code.rawValue, "message": message],
        ])
    }

    private static func encode(_ object: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes, .sortedKeys]))
            ?? Data(#"{"jsonrpc":"2.0","id":null,"error":{"code":-32603,"message":"encode_failed"}}"#.utf8)
    }
}
