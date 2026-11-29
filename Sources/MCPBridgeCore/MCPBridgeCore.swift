import Foundation

/// The pure parts of the `masko-agent-mcp` stdio bridge, kept apart from
/// its `main.swift` so they are tested: reading the app's port and key,
/// splitting stdin into messages, and the answers the bridge writes itself
/// when the app cannot answer.
///
/// The bridge is a separate executable and cannot import the app, so the
/// names below repeat `AppIdentity` (`~/.masko-agent`, `MASKO_AGENT_`).
public enum MCPBridgeCore {
    public static let dataDirectoryName = ".masko-agent"
    public static let tokenEnvironmentKey = "MASKO_AGENT_API_TOKEN"
    public static let clientHeader = "Masko-Agent-Client"
    /// JSON-RPC server error code for "the app is not there".
    public static let appUnavailableCode = -32000

    // MARK: - Config

    public static func portFilePath(home: String) -> String {
        home + "/" + dataDirectoryName + "/port"
    }

    public static func tokenFilePath(home: String) -> String {
        home + "/" + dataDirectoryName + "/http-api-token"
    }

    /// The port Masko Agent wrote at launch. There is no default: guessing
    /// one would send the key to whatever listens there.
    public static func readPort(atPath path: String) -> UInt16? {
        guard let raw = try? String(contentsOfFile: path, encoding: .utf8),
              let port = UInt16(raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              port > 0 else { return nil }
        return port
    }

    /// The local API key: the environment first, then the file the app
    /// writes at every launch. A key is URL-safe base64; anything else
    /// would break the header, so it counts as missing.
    public static func readToken(environment: [String: String], atPath path: String) -> String? {
        if let value = environment[tokenEnvironmentKey]?.trimmingCharacters(in: .whitespacesAndNewlines),
           isValidToken(value) {
            return value
        }
        guard let raw = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return isValidToken(value) ? value : nil
    }

    static func isValidToken(_ value: String) -> Bool {
        !value.isEmpty
            && value.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }

    // MARK: - Framing

    /// MCP's stdio transport: one JSON-RPC message per line, no embedded
    /// newlines. Takes every complete line out of `buffer` and leaves a
    /// partial last line there. Blank lines are skipped.
    public static func takeMessages(from buffer: inout Data) -> [Data] {
        var messages: [Data] = []
        while let newline = buffer.firstIndex(of: 0x0A) {
            var line = buffer[buffer.startIndex..<newline]
            buffer = Data(buffer[buffer.index(after: newline)...])
            while let last = line.last, last == 0x0D || last == 0x20 || last == 0x09 {
                line = line.dropLast()
            }
            while let first = line.first, first == 0x20 || first == 0x09 {
                line = line.dropFirst()
            }
            if !line.isEmpty { messages.append(Data(line)) }
        }
        return messages
    }

    /// One line for stdout: the reply without surrounding whitespace, then
    /// a newline. A reply that holds a raw newline (never from the app,
    /// which writes compact JSON) is re-encoded on one line.
    public static func outputLine(_ reply: Data) -> Data {
        var trimmed = reply
        while let last = trimmed.last, last == 0x0A || last == 0x0D || last == 0x20 { trimmed = trimmed.dropLast() }
        if trimmed.contains(0x0A),
           let object = try? JSONSerialization.jsonObject(with: trimmed),
           let compact = try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes]) {
            trimmed = compact
        }
        var line = Data(trimmed)
        line.append(0x0A)
        return line
    }

    // MARK: - Reading messages

    public struct MessageInfo {
        public let method: String?
        /// The id exactly as sent (string or number), nil for a notification.
        public let id: Any?

        public var isNotification: Bool { id == nil }
    }

    public static func info(of message: Data) -> MessageInfo? {
        guard let object = (try? JSONSerialization.jsonObject(with: message)) as? [String: Any] else {
            return nil
        }
        let id = object["id"].flatMap { $0 is NSNull ? nil : $0 }
        return MessageInfo(method: object["method"] as? String, id: id)
    }

    /// The agent's name from `initialize` (`clientInfo.name`), cleaned for
    /// an HTTP header: printable ASCII, at most 64 characters.
    public static func clientName(fromInitialize message: Data) -> String? {
        guard let object = (try? JSONSerialization.jsonObject(with: message)) as? [String: Any],
              object["method"] as? String == "initialize",
              let params = object["params"] as? [String: Any],
              let clientInfo = params["clientInfo"] as? [String: Any] else { return nil }
        let raw = (clientInfo["title"] as? String) ?? (clientInfo["name"] as? String) ?? ""
        let printable = String(String.UnicodeScalarView(raw.unicodeScalars.filter { (0x20...0x7E).contains($0.value) }))
        let cleaned = String(printable.prefix(64)).trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? nil : cleaned
    }

    // MARK: - What the app answered

    /// Why the app did not answer.
    public enum Failure: Equatable {
        /// No port file, or nothing listening on it.
        case notRunning
        /// The key was refused (old key file, or an old app).
        case unauthorized
        /// Any other HTTP status or a broken answer.
        case httpStatus(Int)
        case transport(String)
    }

    public static let notRunningText =
        "Masko Agent is not running. Ask the person to open it (open -a \"Masko Agent\"), or install it, then try again."

    public static func text(for failure: Failure) -> String {
        switch failure {
        case .notRunning:
            return notRunningText
        case .unauthorized:
            return "Masko Agent refused this bridge's key. Ask the person to quit and reopen Masko Agent, then try again."
        case let .httpStatus(status):
            return "Masko Agent answered HTTP \(status). Run get_diagnostics, or reopen Masko Agent."
        case let .transport(message):
            return "Could not reach Masko Agent: \(message)"
        }
    }

    /// What the bridge writes when the app could not answer `message`:
    /// nothing for a notification, a tool result with `isError` for a tool
    /// call (agents show those to the model), else a JSON-RPC error.
    public static func failureReply(for message: Data, failure: Failure) -> Data? {
        guard let info = info(of: message) else {
            return encode(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "Not JSON"]])
        }
        guard let id = info.id else { return nil }
        let text = text(for: failure)
        if info.method == "tools/call" {
            return encode([
                "jsonrpc": "2.0",
                "id": id,
                "result": ["content": [["type": "text", "text": text]], "isError": true],
            ])
        }
        return encode([
            "jsonrpc": "2.0",
            "id": id,
            "error": ["code": appUnavailableCode, "message": text],
        ])
    }

    /// Maps the app's HTTP answer to what goes to stdout: the body for 200,
    /// nothing for 202, else the failure reply.
    public static func reply(for message: Data, status: Int, body: Data?) -> Data? {
        switch status {
        case 200:
            guard let body, !body.isEmpty else {
                return failureReply(for: message, failure: .httpStatus(status))
            }
            return body
        case 202:
            return nil
        case 401:
            return failureReply(for: message, failure: .unauthorized)
        default:
            return failureReply(for: message, failure: .httpStatus(status))
        }
    }

    private static func encode(_ object: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes, .sortedKeys]))
            ?? Data(#"{"jsonrpc":"2.0","id":null,"error":{"code":-32603,"message":"encode_failed"}}"#.utf8)
    }
}
