import Foundation

// MARK: - Args

/// Optional `--source <id>` flag so a single hook-sender binary can be
/// registered by multiple agents (Claude, Codex) and the server can route
/// the payload to the right event source. When absent, no source tag is
/// injected and the server falls back to heuristic detection on the
/// payload shape — keeping backwards compatibility with older installs
/// that don't pass the flag.
let sourceTag: String? = {
    let args = CommandLine.arguments
    guard let idx = args.firstIndex(of: "--source"), idx + 1 < args.count else {
        return nil
    }
    let value = args[idx + 1]
    return value.isEmpty ? nil : value
}()

// MARK: - Logging

let logFile = NSHomeDirectory() + "/.masko-agent/hook-sender.log"
let rotatedLogFile = logFile + ".1"
let maxLogBytes: UInt64 = 2 * 1_024 * 1_024
func log(_ msg: String) {
    let ts = ISO8601DateFormatter().string(from: Date())
    let line = "[\(ts)] \(msg)\n"
    if let attributes = try? FileManager.default.attributesOfItem(atPath: logFile),
       let size = attributes[.size] as? NSNumber,
       size.uint64Value + UInt64(line.utf8.count) > maxLogBytes {
        try? FileManager.default.removeItem(atPath: rotatedLogFile)
        try? FileManager.default.moveItem(atPath: logFile, toPath: rotatedLogFile)
    }
    if let fh = FileHandle(forWritingAtPath: logFile) {
        fh.seekToEndOfFile()
        fh.write(line.data(using: .utf8)!)
        fh.closeFile()
    } else {
        FileManager.default.createFile(atPath: logFile, contents: line.data(using: .utf8))
    }
    try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: logFile)
    try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: rotatedLogFile)
}

// MARK: - Config

/// The port Masko wrote at launch into `~/.masko-agent` (mode 0700). There
/// is no default port: guessing one would send the token, and trust the
/// approval answer, of whatever program another user left listening there
/// while Masko is not running. No port file means Masko is not running.
let port: UInt16? = readPortFromFile()

/// The local API token, read the same way the Hermes and OpenCode plugins
/// read it: `MASKO_AGENT_API_TOKEN`, then `~/.masko-agent/http-api-token`
/// (written by the app at every launch). Masko answers 401 without it, and
/// the agent then falls back to its own prompt.
let apiToken: String? = {
    if let value = ProcessInfo.processInfo.environment["MASKO_AGENT_API_TOKEN"]?
        .trimmingCharacters(in: .whitespacesAndNewlines),
       !value.isEmpty {
        return value
    }
    let tokenFile = NSHomeDirectory() + "/.masko-agent/http-api-token"
    guard let raw = try? String(contentsOfFile: tokenFile, encoding: .utf8) else { return nil }
    let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    // A token is URL-safe base64. Anything else (a newline, a quote) would
    // break the header, so it is treated as missing.
    guard !value.isEmpty,
          value.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") })
    else { return nil }
    return value
}()

/// curl arguments carrying the token. The token goes in argv, never in a
/// shell script's text; argv is only visible to this user and root, who can
/// read the token file anyway.
func authorizationArguments() -> [String] {
    guard let apiToken else { return [] }
    return ["-H", "Authorization: Bearer \(apiToken)"]
}

func readPortFromFile() -> UInt16? {
    let portFile = NSHomeDirectory() + "/.masko-agent/port"
    guard let contents = try? String(contentsOfFile: portFile, encoding: .utf8)
        .trimmingCharacters(in: .whitespacesAndNewlines),
        let p = UInt16(contents),
        p > 0 else {
        return nil
    }
    return p
}

// MARK: - Read stdin

let inputData = FileHandle.standardInput.readDataToEndOfFile()
guard !inputData.isEmpty else { exit(0) }

// MARK: - Parse event name

struct HookPayload: Decodable {
    let eventName: String?

    private enum CodingKeys: String, CodingKey {
        case snake = "hook_event_name"
        case camel = "hookEventName"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        eventName = try container.decodeIfPresent(String.self, forKey: .snake)
            ?? container.decodeIfPresent(String.self, forKey: .camel)
    }
}

guard let payload = try? JSONDecoder().decode(HookPayload.self, from: inputData),
      let eventName = payload.eventName else {
    log("ERROR: failed to parse event name")
    exit(0)
}

log("Event: \(eventName) | source: \(sourceTag ?? "-") | port: \(port.map(String.init) ?? "-") | bytes: \(inputData.count)")

// No port file means Masko Agent is not running (it removes the file when it
// quits) or was deleted. Leave at once, before any process walk or health
// probe: synchronous hooks (Codex, Cursor, Claude permission requests) wait
// for this process, and the agent shows its own prompt when nothing answers.
guard port != nil else {
    log("Skipped: \(eventName) Masko is not running")
    exit(0)
}

// MARK: - Synchronous HTTP POST (no URLSession, no RunLoop issues)

func syncPost(url: String, body: Data, timeout: String) -> (statusCode: Int, body: Data?) {
    let pipe = Pipe()
    let errPipe = Pipe()
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
    process.arguments = [
        "-s", "-w", "\n%{http_code}",
        "--noproxy", "*",
        "-X", "POST",
        "-H", "Content-Type: application/json",
    ] + authorizationArguments() + [
        "--data-binary", "@-",
        "--connect-timeout", "1",
        "--max-time", timeout,
        url,
    ]
    process.standardInput = Pipe()
    process.standardOutput = pipe
    process.standardError = errPipe

    do { try process.run() } catch {
        log("ERROR: curl failed to start: \(error)")
        return (0, nil)
    }

    // Write body to stdin
    let stdinPipe = process.standardInput as! Pipe
    stdinPipe.fileHandleForWriting.write(body)
    stdinPipe.fileHandleForWriting.closeFile()

    process.waitUntilExit()

    let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    let lines = output.split(separator: "\n", omittingEmptySubsequences: false)

    let statusCode = Int(lines.last ?? "") ?? 0
    let responseBody = lines.dropLast().joined(separator: "\n")

    return (statusCode, responseBody.data(using: .utf8))
}

func backgroundPost(url: String, body: Data, timeout: String) -> Bool {
    let bodyURL = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("masko-agent-hook-\(UUID().uuidString).json")

    do {
        try body.write(to: bodyURL, options: .atomic)
    } catch {
        log("ERROR: failed to stage background hook body: \(error)")
        return false
    }

    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = [
        "-c",
        """
        trap '' HUP
        if [ -n "$4" ]; then
          /usr/bin/curl -s --noproxy '*' -X POST -H 'Content-Type: application/json' -H "Authorization: Bearer $4" --data-binary @"$1" --connect-timeout 0.2 --max-time "$3" "$2" >/dev/null 2>&1
        else
          /usr/bin/curl -s --noproxy '*' -X POST -H 'Content-Type: application/json' --data-binary @"$1" --connect-timeout 0.2 --max-time "$3" "$2" >/dev/null 2>&1
        fi
        rm -f "$1"
        """,
        "masko-hook-sender",
        bodyURL.path,
        url,
        timeout,
        apiToken ?? "",
    ]
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice

    do {
        try process.run()
        return true
    } catch {
        try? FileManager.default.removeItem(at: bodyURL)
        log("ERROR: background curl failed to start: \(error)")
        return false
    }
}

func isServerHealthy(on port: UInt16, timeout: String = "0.4") -> Bool {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
    process.arguments = [
        "-s",
        "--noproxy", "*",
        "--connect-timeout", timeout,
        "--max-time", timeout,
        "http://127.0.0.1:\(port)/health",
        "-o", "/dev/null",
    ]
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    do { try process.run() } catch { return false }
    process.waitUntilExit()
    return process.terminationStatus == 0
}

func waitForHealthyServer(maxAttempts: Int, delayMs: useconds_t, healthTimeout: String = "0.4") -> UInt16? {
    var candidatePort = port
    for attempt in 1...maxAttempts {
        if let latestPort = readPortFromFile() {
            candidatePort = latestPort
        }
        if let candidatePort, isServerHealthy(on: candidatePort, timeout: healthTimeout) {
            if candidatePort != port {
                log("Health check recovered on updated port: \(candidatePort)")
            }
            return candidatePort
        }
        if attempt < maxAttempts {
            usleep(delayMs * 1_000)
        }
    }
    return nil
}

// MARK: - Process tree walker (PermissionRequest only)

func walkProcessTree() -> (terminalPid: Int?, shellPid: Int?) {
    let terminals: Set<String> = [
        "Terminal", "iTerm2", "wezterm-gui", "kitty", "Cursor", "Code",
        "Windsurf", "ghostty", "alacritty", "Warp", "Zed",
        "pycharm", "idea", "webstorm", "goland", "clion",
        "phpstorm", "rubymine", "rider", "Claude"
    ]
    let shells: Set<String> = [
        "zsh", "bash", "fish", "sh", "nu", "pwsh", "elvish",
        "-zsh", "-bash", "-fish", "-sh"
    ]

    var current = ProcessInfo.processInfo.processIdentifier
    var lastShell: Int?

    while current > 1 {
        let pipe = Pipe()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        process.arguments = ["-o", "ppid=,comm=", "-p", "\(current)"]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { break }
        process.waitUntilExit()

        let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !output.isEmpty else { break }

        let parts = output.split(separator: " ", maxSplits: 1)
        guard parts.count == 2, let parentPid = Int(parts[0]) else { break }
        let comm = String(parts[1]).split(separator: "/").last.map(String.init) ?? String(parts[1])

        if shells.contains(comm) {
            lastShell = Int(current)
        } else if terminals.contains(comm) {
            return (Int(current), lastShell)
        }

        current = Int32(parentPid)
    }

    return (nil, nil)
}

// MARK: - Inject terminal_pid / source into JSON

func canonicalHookEventName(_ value: String) -> String {
    switch value {
    case "session_start": return "SessionStart"
    case "session_end": return "SessionEnd"
    case "user_prompt_submit": return "UserPromptSubmit"
    case "pre_tool_use": return "PreToolUse"
    case "post_tool_use": return "PostToolUse"
    case "post_tool_use_failure": return "PostToolUseFailure"
    case "permission_denied": return "PermissionDenied"
    case "stop": return "Stop"
    case "stop_failure": return "StopFailure"
    case "stop_cancelled": return "StopCancelled"
    case "notification": return "Notification"
    case "subagent_start": return "SubagentStart"
    case "subagent_stop": return "SubagentStop"
    case "pre_compact": return "PreCompact"
    case "post_compact": return "PostCompact"
    default: return value
    }
}

func normalizeGrokFields(_ json: inout [String: Any]) {
    let aliases = [
        "sessionId": "session_id",
        "permissionMode": "permission_mode",
        "promptId": "task_id",
        "toolName": "tool_name",
        "toolInput": "tool_input",
        "toolResult": "tool_response",
        "toolUseId": "tool_use_id",
        "notificationType": "notification_type",
        "stopHookActive": "stop_hook_active",
        "lastAssistantMessage": "last_assistant_message",
        "subagentType": "agent_type",
    ]
    for (upstream, normalized) in aliases where json[normalized] == nil {
        json[normalized] = json[upstream]
    }
    if let rawName = (json["hook_event_name"] ?? json["hookEventName"]) as? String {
        json["hook_event_name"] = canonicalHookEventName(rawName)
    }
}

func injectFields(into data: Data, terminalPid: Int?, shellPid: Int?, sourceTag: String?) -> Data {
    guard var json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        return data
    }
    if sourceTag == "grok-build" {
        normalizeGrokFields(&json)
    }
    if let terminalPid { json["terminal_pid"] = terminalPid }
    if let shellPid { json["shell_pid"] = shellPid }
    // The Claude desktop app names its session for every process it starts;
    // Masko uses it to open that exact conversation.
    if sourceTag == "claude-code",
       let hostSessionId = ProcessInfo.processInfo.environment["CLAUDE_CODE_HOST_SESSION_ID"],
       hostSessionId.hasPrefix("local_") {
        json["host_session_id"] = hostSessionId
    }
    // The installer-provided source is the authoritative routing signal.
    // Some providers may add their own source field later; keep a copy for
    // diagnostics but do not let it override the connector we installed.
    if let sourceTag {
        if let upstream = json["source"], (upstream as? String) != sourceTag {
            json["upstream_source"] = upstream
        }
        json["source"] = sourceTag
    }
    return (try? JSONSerialization.data(withJSONObject: json)) ?? data
}

// MARK: - Main logic

let isPermissionEvent = eventName == "PermissionRequest"
let isCursorEvent = sourceTag == "cursor"
let isKimiEvent = sourceTag == "kimi-code"
let isGrokEvent = sourceTag == "grok-build"

// Walk process tree for terminal positioning. Cursor direct hooks are
// synchronous, so skip this enrichment for non-permission Cursor events.
let (termPid, shellPid) = (isCursorEvent && !isPermissionEvent) ? (nil, nil) : walkProcessTree()
let finalData = injectFields(
    into: inputData,
    terminalPid: termPid,
    shellPid: shellPid,
    sourceTag: sourceTag
)

if isPermissionEvent && !isKimiEvent {
    // A port file can exist while Masko is still starting: wait about one
    // second for it, then let the agent show its own prompt.
    guard let healthyPort = waitForHealthyServer(maxAttempts: 8, delayMs: 150) else {
        log("PermissionRequest dropped: server not healthy after retries")
        exit(0)
    }

    // Handle SIGTERM/SIGHUP gracefully
    signal(SIGTERM) { _ in exit(0) }
    signal(SIGHUP) { _ in exit(0) }

    // Blocking POST - wait for user decision (up to 2 minutes)
    let (statusCode, responseData) = syncPost(url: "http://127.0.0.1:\(healthyPort)/hook", body: finalData, timeout: "120")

    log("PermissionRequest done: HTTP \(statusCode)")
    if statusCode == 401 {
        log("PermissionRequest refused: the Masko key is missing or old. Relaunch Masko to renew it.")
    }
    // Only Masko's decision bodies (200 allow, 403 deny) go to the agent.
    // Anything else exits quietly so the agent shows its own prompt.
    if statusCode == 200 || statusCode == 403, let responseData {
        FileHandle.standardOutput.write(responseData)
    }
    exit(statusCode == 403 ? 2 : 0)

} else {
    // Fire-and-forget: Claude Code uses async:true, but Cursor direct hooks do
    // not support async and Cursor waits for this process. Hand Cursor
    // non-permission events to a background curl and exit immediately.
    if isCursorEvent || isKimiEvent || isGrokEvent {
        guard let deliveryPort = readPortFromFile() ?? port else {
            log("Fire-and-forget dropped: \(eventName) Masko is not running")
            exit(0)
        }
        if backgroundPost(url: "http://127.0.0.1:\(deliveryPort)/hook", body: finalData, timeout: "1") {
            log("Fire-and-forget handed off: \(eventName) -> background")
        } else {
            log("Fire-and-forget dropped: \(eventName) background handoff failed")
        }
        exit(0)
    }

    // One quick probe: an event is not worth delaying the agent's tool call.
    guard let healthyPort = waitForHealthyServer(maxAttempts: 1, delayMs: 0, healthTimeout: "0.25") else {
        log("Fire-and-forget dropped: \(eventName) server not healthy")
        exit(0)
    }

    let (code, _) = syncPost(url: "http://127.0.0.1:\(healthyPort)/hook", body: finalData, timeout: "2")
    log("Fire-and-forget done: \(eventName) -> HTTP \(code)")
    exit(0)
}
