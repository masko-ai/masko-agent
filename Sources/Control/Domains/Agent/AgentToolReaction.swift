import Foundation

/// Turns the tool an agent starts into canvas action names, so a mascot can
/// react to one tool (`tool:linear.create_issue`), a whole MCP server
/// (`tool:linear`) or a built-in tool (`tool:bash`). The canvas wires these
/// as `action::tool:...` inputs; the app holds the most specific one the
/// canvas listens to, else none and the mascot just works. Pure.
enum AgentToolReaction {
    static let prefix = "tool:"

    /// Masko's cloud MCP can arrive under a connector id (a UUID) instead of
    /// its name, so its own tool names identify it.
    static let maskoToolNames: Set<String> = [
        "create_mascot", "get_mascot", "list_mascots", "update_mascot", "animate_mascot",
        "generate_mascot_image", "create_canvas", "get_canvas", "save_canvas", "generate_canvas",
        "estimate_canvas_generation", "release_canvas", "get_release_delivery", "export_asset",
        "list_assets", "make_background", "make_talking_animation", "publish_mascot_assets",
        "sample_mascot_voices", "read_docs", "get_account", "get_job", "send_feedback"
    ]

    /// Action names for a tool, most specific first. Empty when there is no
    /// tool name.
    static func candidates(forToolName rawName: String) -> [String] {
        let name = rawName.lowercased()
        guard !name.isEmpty else { return [] }
        if let (server, tool) = mcpParts(name) {
            let server = normalizedServer(server, tool: tool)
            return ["\(prefix)\(server).\(tool)", "\(prefix)\(server)"]
        }
        return ["\(prefix)\(name)"]
    }

    /// `mcp__server__tool` (Claude Code, Codex, Hermes, Grok, Kimi; OpenCode
    /// arrives rewritten to it), `mcp:server/tool`, or `MCP:tool` (Cursor,
    /// server unknown).
    static func mcpParts(_ name: String) -> (server: String, tool: String)? {
        if name.hasPrefix("mcp__") {
            let rest = name.dropFirst(5)
            guard let range = rest.range(of: "__") else { return nil }
            let server = String(rest[..<range.lowerBound])
            let tool = String(rest[range.upperBound...])
            return server.isEmpty || tool.isEmpty ? nil : (server, tool)
        }
        if name.hasPrefix("mcp:") {
            let rest = String(name.dropFirst(4))
            guard let slash = rest.firstIndex(of: "/") else {
                // Cursor names an MCP tool without its server: `MCP:get_job`.
                return rest.isEmpty ? nil : ("", rest)
            }
            let server = String(rest[..<slash])
            let tool = String(rest[rest.index(after: slash)...])
            return server.isEmpty || tool.isEmpty ? nil : (server, tool)
        }
        return nil
    }

    static func normalizedServer(_ server: String, tool: String) -> String {
        if server.contains("masko") { return "masko" }
        if server.isEmpty { return maskoToolNames.contains(tool) ? "masko" : "mcp" }
        if isConnectorId(server), maskoToolNames.contains(tool) { return "masko" }
        if server.hasPrefix("claude_ai_") { return String(server.dropFirst("claude_ai_".count)) }
        return server
    }

    private static func isConnectorId(_ server: String) -> Bool {
        UUID(uuidString: server) != nil
    }
}
