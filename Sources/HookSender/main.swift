import Darwin
import MachO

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

/// `~/.masko-agent`: port file, port owner, API token, hooks, logs. Masko
/// installs this binary in its `hooks` folder, so the folder is read from
/// the binary's own path.
///
/// Performance: asking the system for the home directory is a round trip to
/// another process, 3 to 8 ms in a process that just started. That was most
/// of what an event cost once ps and curl were gone.
let maskoDirectory: String = {
    var capacity = UInt32(MAXPATHLEN)
    var buffer = [CChar](repeating: 0, count: Int(capacity))
    if _NSGetExecutablePath(&buffer, &capacity) == 0 {
        let executable = String(cString: buffer)
        let installed = "/.masko-agent/hooks/hook-sender"
        if executable.hasPrefix("/"), executable.hasSuffix(installed) {
            return String(executable.dropLast("/hooks/hook-sender".count))
        }
    }
    return homeDirectory() + "/.masko-agent"
}()

/// The home folder as Foundation's NSHomeDirectory() finds it outside a
/// sandbox: CFFIXED_USER_HOME, else the account's home.
func homeDirectory() -> String {
    if let fixed = environmentValue("CFFIXED_USER_HOME"), !fixed.isEmpty { return fixed }
    if let entry = getpwuid(getuid()), let directory = entry.pointee.pw_dir { return String(cString: directory) }
    return environmentValue("HOME") ?? "/"
}

/// A whole file, or nil when it cannot be read.
func readFile(_ path: String) -> [UInt8]? {
    let fd = open(path, O_RDONLY)
    guard fd >= 0 else { return nil }
    defer { close(fd) }
    return readToEnd(fd)
}

/// Everything readable from `fd` until its end, or nil on a read error.
func readToEnd(_ fd: Int32) -> [UInt8]? {
    var contents: [UInt8] = []
    var buffer = [UInt8](repeating: 0, count: 65_536)
    while true {
        let count = read(fd, &buffer, buffer.count)
        if count > 0 {
            contents.append(contentsOf: buffer[0..<count])
        } else if count == 0 {
            return contents
        } else if errno != EINTR {
            return nil
        }
    }
}

/// A UTF-8 text file without its leading and trailing white space and
/// newlines, as `String(contentsOfFile:encoding: .utf8)` and
/// `trimmingCharacters(in: .whitespacesAndNewlines)` gave it.
func readTrimmedTextFile(_ path: String) -> String? {
    guard let bytes = readFile(path), let text = validUTF8String(bytes) else { return nil }
    return trimmed(text, isTrimmed: isWhitespaceOrNewline)
}

func validUTF8String(_ bytes: [UInt8]) -> String? {
    var iterator = bytes.makeIterator()
    var decoder = UTF8()
    while true {
        switch decoder.decode(&iterator) {
        case .scalarValue: continue
        case .emptyInput: return String(decoding: bytes, as: UTF8.self)
        case .error: return nil
        }
    }
}

/// CharacterSet.whitespacesAndNewlines: Unicode Z* plus U+0009 to U+000D and U+0085.
func isWhitespaceOrNewline(_ scalar: Unicode.Scalar) -> Bool {
    (0x09...0x0D).contains(scalar.value) || scalar.value == 0x85 || isWhitespace(scalar)
        || scalar.properties.generalCategory == .lineSeparator
        || scalar.properties.generalCategory == .paragraphSeparator
}

/// CharacterSet.whitespaces: Unicode Zs plus the tab.
func isWhitespace(_ scalar: Unicode.Scalar) -> Bool {
    scalar == "\t" || scalar.properties.generalCategory == .spaceSeparator
}

func trimmed<S: StringProtocol>(_ text: S, isTrimmed: (Unicode.Scalar) -> Bool) -> String {
    let scalars = text.unicodeScalars
    guard let first = scalars.firstIndex(where: { !isTrimmed($0) }),
          let last = scalars.lastIndex(where: { !isTrimmed($0) }) else { return "" }
    var kept = String.UnicodeScalarView()
    kept.append(contentsOf: scalars[first...last])
    return String(kept)
}

/// One variable of the environment, without building the whole dictionary.
func environmentValue(_ name: String) -> String? {
    getenv(name).map { String(cString: $0) }
}
let logFile = maskoDirectory + "/hook-sender.log"
let rotatedLogFile = logFile + ".1"
let maxLogBytes: UInt64 = 2 * 1_024 * 1_024

/// Performance: one open, one fstat and one append per line, no formatter.
/// The agent waits for this process, so a line must cost microseconds.
/// The time is written by hand: strftime loads the time zone files first,
/// 0.7 ms on the first line.
func log(_ msg: String) {
    var now = time(nil)
    var utc = tm()
    gmtime_r(&now, &utc)
    func twoDigits(_ value: Int32) -> String { value < 10 ? "0\(value)" : "\(value)" }
    let stamp = "\(utc.tm_year + 1900)-\(twoDigits(utc.tm_mon + 1))-\(twoDigits(utc.tm_mday))"
        + "T\(twoDigits(utc.tm_hour)):\(twoDigits(utc.tm_min)):\(twoDigits(utc.tm_sec))Z"
    let line = Array("[\(stamp)] \(msg)\n".utf8)

    var fd = open(logFile, O_WRONLY | O_APPEND | O_CREAT, 0o600)
    guard fd >= 0 else { return }
    var info = stat()
    if fstat(fd, &info) == 0 {
        if UInt64(info.st_size) + UInt64(line.count) > maxLogBytes {
            close(fd)
            rename(logFile, rotatedLogFile)
            fd = open(logFile, O_WRONLY | O_APPEND | O_CREAT, 0o600)
            guard fd >= 0 else { return }
        } else if info.st_mode & 0o777 != 0o600 {
            fchmod(fd, 0o600)
        }
    }
    _ = line.withUnsafeBufferPointer { write(fd, $0.baseAddress, $0.count) }
    close(fd)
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
    if let raw = environmentValue("MASKO_AGENT_API_TOKEN"),
       case let value = trimmed(raw, isTrimmed: isWhitespaceOrNewline),
       !value.isEmpty {
        return value
    }
    let tokenFile = maskoDirectory + "/http-api-token"
    guard let value = readTrimmedTextFile(tokenFile) else { return nil }
    // A token is URL-safe base64. Anything else (a newline, a quote) would
    // break the header, so it is treated as missing.
    guard !value.isEmpty,
          value.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") })
    else { return nil }
    return value
}()

func readPortFromFile() -> UInt16? {
    let portFile = maskoDirectory + "/port"
    guard let contents = readTrimmedTextFile(portFile),
        let p = UInt16(contents),
        p > 0 else {
        return nil
    }
    return p
}

/// True when the Masko that wrote the port file has stopped without
/// removing it (it was killed or it crashed). Masko writes its process id in
/// `port-owner` beside the port. An unreadable owner file says nothing.
func portFileOwnerHasStopped() -> Bool {
    guard let text = readTrimmedTextFile(maskoDirectory + "/port-owner"),
          let owner = pid_t(text),
          owner > 0 else {
        return false
    }
    return kill(owner, 0) == -1 && errno == ESRCH
}

// MARK: - Read stdin

let inputData = readToEnd(STDIN_FILENO) ?? []
guard !inputData.isEmpty else { exit(0) }

// MARK: - Parse event name

/// The payload as a JSON object. Parsed once: the event name is read from it
/// and the injected fields are added to it.
let parsedPayload: HookJSON? = {
    guard let value = HookJSON.parse(inputData), case .object = value else { return nil }
    return value
}()

/// `hook_event_name`, else `hookEventName`. A name that is present but not
/// a string makes the payload unreadable, as a typed decode would.
func hookEventName(in object: HookJSON) -> String? {
    for key in ["hook_event_name", "hookEventName"] {
        guard let value = object[key], !value.isNull else { continue }
        return value.stringValue
    }
    return nil
}

guard let payloadObject = parsedPayload, let eventName = hookEventName(in: payloadObject) else {
    log("ERROR: failed to parse event name")
    exit(0)
}

log("Event: \(eventName) | source: \(sourceTag ?? "-") | port: \(port.map(String.init) ?? "-") | bytes: \(inputData.count)")

// No port file means Masko Agent is not running (it removes the file when it
// quits) or was deleted. Leave at once, before any process walk or health
// probe: synchronous hooks (Codex, Cursor, Claude permission requests) wait
// for this process, and the agent shows its own prompt when nothing answers.
guard let listeningPort = port else {
    log("Skipped: \(eventName) Masko is not running")
    exit(0)
}

// Same answer when the port file was left behind by a Masko that is gone,
// for events that do not wait. A permission request still waits for a
// healthy server below: a Masko reopened right after a crash may be starting.
let waitsForServer = eventName == "PermissionRequest" && sourceTag != "kimi-code"
guard waitsForServer || !portFileOwnerHasStopped() else {
    log("Skipped: \(eventName) Masko is not running (port file left behind)")
    exit(0)
}

// MARK: - Loopback HTTP on a plain socket

func monotonicSeconds() -> Double {
    Double(clock_gettime_nsec_np(CLOCK_MONOTONIC)) / 1_000_000_000
}

/// Waits until `fd` is ready for `events` or `deadline` passes.
func waitForSocket(_ fd: Int32, _ events: Int32, until deadline: Double) -> Bool {
    while true {
        let remaining = deadline - monotonicSeconds()
        guard remaining > 0 else { return false }
        var descriptor = pollfd(fd: fd, events: Int16(events), revents: 0)
        let ready = poll(&descriptor, 1, Int32(min((remaining * 1_000).rounded(.up), 3_600_000)))
        if ready > 0 { return true }
        if ready == 0 || errno != EINTR { return false }
    }
}

/// One HTTP/1.1 request to Masko on 127.0.0.1, answered or given up within
/// `totalTimeout`, or `replyTimeout` after the request is sent. Status 0
/// means no answer (nothing listening, timeout).
///
/// Performance: about 1 ms. No child process: the agent waits for this
/// process on every synchronous hook, and curl cost 15 ms per call.
func loopbackRequest(
    method: String,
    path: String,
    port: UInt16,
    body: [UInt8]?,
    connectTimeout: Double,
    totalTimeout: Double,
    replyTimeout: Double? = nil
) -> (statusCode: Int, body: [UInt8]?) {
    let start = monotonicSeconds()
    var deadline = start + totalTimeout
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else { return (0, nil) }
    defer { close(fd) }

    var on: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &on, socklen_t(MemoryLayout<Int32>.size))
    _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)

    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = port.bigEndian
    address.sin_addr.s_addr = UInt32(0x7F00_0001).bigEndian
    let connected = withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
        }
    }
    if connected != 0 {
        guard errno == EINPROGRESS,
              waitForSocket(fd, POLLOUT, until: min(start + connectTimeout, deadline)) else { return (0, nil) }
        var socketError: Int32 = 0
        var length = socklen_t(MemoryLayout<Int32>.size)
        guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &socketError, &length) == 0, socketError == 0 else {
            return (0, nil)
        }
    }

    var head = "\(method) \(path) HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nAccept: */*\r\nConnection: close\r\n"
    if let apiToken, body != nil {
        head += "Authorization: Bearer \(apiToken)\r\n"
    }
    if let body {
        head += "Content-Type: application/json\r\nContent-Length: \(body.count)\r\n"
    }
    head += "\r\n"
    var request = Array(head.utf8)
    if let body { request.append(contentsOf: body) }

    var sent = 0
    while sent < request.count {
        let written = request.withUnsafeBytes { write(fd, $0.baseAddress! + sent, request.count - sent) }
        if written > 0 {
            sent += written
        } else if written < 0, errno == EAGAIN {
            guard waitForSocket(fd, POLLOUT, until: deadline) else { return (0, nil) }
        } else if written < 0, errno == EINTR {
            continue
        } else {
            return (0, nil)
        }
    }

    // The request is with Masko. A caller that must not wait gives the
    // answer a shorter time than the whole exchange.
    if let replyTimeout {
        deadline = min(deadline, monotonicSeconds() + replyTimeout)
    }

    // Masko always answers with Content-Length and closes.
    var response: [UInt8] = []
    var buffer = [UInt8](repeating: 0, count: 65_536)
    while true {
        if let reply = parseHTTPResponse(response, atEndOfStream: false) {
            return reply
        }
        let count = read(fd, &buffer, buffer.count)
        if count > 0 {
            response.append(contentsOf: buffer[0..<count])
        } else if count == 0 {
            return parseHTTPResponse(response, atEndOfStream: true) ?? (0, nil)
        } else if errno == EAGAIN {
            guard waitForSocket(fd, POLLIN, until: deadline) else { return (0, nil) }
        } else if errno != EINTR {
            return (0, nil)
        }
    }
}

/// The status and body of `response` once it is complete, else nil.
func parseHTTPResponse(
    _ response: [UInt8],
    atEndOfStream: Bool
) -> (statusCode: Int, body: [UInt8]?)? {
    guard response.count >= 4,
          let headEnd = (0...(response.count - 4)).first(where: {
              response[$0] == 13 && response[$0 + 1] == 10 && response[$0 + 2] == 13 && response[$0 + 3] == 10
          }),
          let head = validUTF8String(Array(response[0..<headEnd])) else {
        return nil
    }
    let lines = head.split(separator: "\r\n", omittingEmptySubsequences: false).map(String.init)
    let statusParts = lines[0].split(separator: " ", maxSplits: 2)
    guard statusParts.count >= 2, statusParts[0].hasPrefix("HTTP/"), let status = Int(statusParts[1]) else {
        return atEndOfStream ? (0, nil) : nil
    }
    let available = response[(headEnd + 4)...]
    let declaredLength = lines.dropFirst().lazy.compactMap { line -> Int? in
        guard let colon = line.firstIndex(of: ":"),
              line[..<colon].lowercased() == "content-length" else { return nil }
        return Int(trimmed(line[line.index(after: colon)...], isTrimmed: isWhitespace))
    }.first
    if let declaredLength {
        if available.count >= declaredLength {
            return (status, Array(available.prefix(declaredLength)))
        }
        return atEndOfStream ? (status, Array(available)) : nil
    }
    return atEndOfStream ? (status, Array(available)) : nil
}

func postHook(
    to port: UInt16,
    body: [UInt8],
    connectTimeout: Double,
    timeout: Double,
    replyTimeout: Double? = nil
) -> (statusCode: Int, body: [UInt8]?) {
    loopbackRequest(
        method: "POST",
        path: "/hook",
        port: port,
        body: body,
        connectTimeout: connectTimeout,
        totalTimeout: timeout,
        replyTimeout: replyTimeout
    )
}

func isServerHealthy(on port: UInt16, timeout: Double = 0.4) -> Bool {
    loopbackRequest(
        method: "GET",
        path: "/health",
        port: port,
        body: nil,
        connectTimeout: timeout,
        totalTimeout: timeout
    ).statusCode != 0
}

func waitForHealthyServer(maxAttempts: Int, delayMs: useconds_t, healthTimeout: Double = 0.4) -> UInt16? {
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

// MARK: - Process tree walker

/// Parent and command of one process, as `ps -o ppid=,comm=` reports them:
/// the command is the process's own `argv[0]`.
///
/// Performance: two sysctl calls, a few microseconds. Each `ps` cost about
/// 56 ms, six times per event.
func parentAndCommand(
    of pid: pid_t,
    argumentBuffer: UnsafeMutableBufferPointer<UInt8>
) -> (parent: pid_t, command: String)? {
    var info = kinfo_proc()
    var infoSize = MemoryLayout<kinfo_proc>.stride
    var infoQuery = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
    guard sysctl(&infoQuery, 4, &info, &infoSize, nil, 0) == 0, infoSize > 0, info.kp_proc.p_pid == pid else {
        return nil
    }
    let shortName = withUnsafeBytes(of: &info.kp_proc.p_comm) { raw in
        String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
    }

    // KERN_PROCARGS2: argc, the executable path, zero padding, then argv.
    var argumentQuery = [CTL_KERN, KERN_PROCARGS2, pid]
    var size = argumentBuffer.count
    var command = shortName
    if sysctl(&argumentQuery, 3, argumentBuffer.baseAddress, &size, nil, 0) == 0,
       size > MemoryLayout<Int32>.size {
        var index = MemoryLayout<Int32>.size
        while index < size, argumentBuffer[index] != 0 { index += 1 }
        while index < size, argumentBuffer[index] == 0 { index += 1 }
        let start = index
        while index < size, argumentBuffer[index] != 0 { index += 1 }
        if index > start {
            command = String(decoding: UnsafeBufferPointer(rebasing: argumentBuffer[start..<index]), as: UTF8.self)
        }
    }
    return (info.kp_eproc.e_ppid, command)
}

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

    var argumentLimit: Int32 = 0
    var argumentLimitSize = MemoryLayout<Int32>.size
    var argumentLimitQuery = [CTL_KERN, KERN_ARGMAX]
    if sysctl(&argumentLimitQuery, 2, &argumentLimit, &argumentLimitSize, nil, 0) != 0 || argumentLimit <= 0 {
        argumentLimit = 1_048_576
    }
    // Not zeroed: the kernel fills what it returns and the rest is never read.
    let argumentBuffer = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: Int(argumentLimit))
    defer { argumentBuffer.deallocate() }

    var current = getpid()
    var lastShell: Int?
    // A process tree is a few levels deep; the bound only guards a loop.
    var remainingLevels = 64

    while current > 1, remainingLevels > 0 {
        remainingLevels -= 1
        guard let (parentPid, fullCommand) = parentAndCommand(of: current, argumentBuffer: argumentBuffer) else {
            break
        }
        let comm = fullCommand.split(separator: "/").last.map(String.init) ?? fullCommand

        if shells.contains(comm) {
            lastShell = Int(current)
        } else if terminals.contains(comm) {
            return (Int(current), lastShell)
        }

        current = parentPid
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

func normalizeGrokFields(_ json: inout HookJSON) {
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
        if let value = json[upstream] { json.set(normalized, value) }
    }
    if let rawName = (json["hook_event_name"] ?? json["hookEventName"])?.stringValue {
        json.set("hook_event_name", .string(canonicalHookEventName(rawName)))
    }
}

func injectFields(
    into payload: HookJSON,
    terminalPid: Int?,
    shellPid: Int?,
    sourceTag: String?
) -> [UInt8] {
    var json = payload
    if sourceTag == "grok-build" {
        normalizeGrokFields(&json)
    }
    if let terminalPid { json.set("terminal_pid", .integer(terminalPid)) }
    if let shellPid { json.set("shell_pid", .integer(shellPid)) }
    // The Claude desktop app names its session for every process it starts;
    // Masko uses it to open that exact conversation.
    if sourceTag == "claude-code",
       let hostSessionId = environmentValue("CLAUDE_CODE_HOST_SESSION_ID"),
       hostSessionId.hasPrefix("local_") {
        json.set("host_session_id", .string(hostSessionId))
    }
    // The installer-provided source is the authoritative routing signal.
    // Some providers may add their own source field later; keep a copy for
    // diagnostics but do not let it override the connector we installed.
    if let sourceTag {
        if let upstream = json["source"], upstream.stringValue != sourceTag {
            json.set("upstream_source", upstream)
        }
        json.set("source", .string(sourceTag))
    }
    return json.serialized()
}

// MARK: - Main logic

let isPermissionEvent = eventName == "PermissionRequest"
let isCursorEvent = sourceTag == "cursor"
let isKimiEvent = sourceTag == "kimi-code"
let isGrokEvent = sourceTag == "grok-build"

// Walk process tree for terminal positioning. Non-permission Cursor events
// have never carried it, so they still do not.
let (termPid, shellPid) = (isCursorEvent && !isPermissionEvent) ? (nil, nil) : walkProcessTree()
let finalData = injectFields(
    into: payloadObject,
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
    let (statusCode, responseData) = postHook(to: healthyPort, body: finalData, connectTimeout: 1, timeout: 120)

    log("PermissionRequest done: HTTP \(statusCode)")
    if statusCode == 401 {
        log("PermissionRequest refused: the Masko key is missing or old. Relaunch Masko to renew it.")
    }
    // Only Masko's decision bodies (200 allow, 403 deny) go to the agent.
    // Anything else exits quietly so the agent shows its own prompt.
    if statusCode == 200 || statusCode == 403, let responseData {
        var written = 0
        while written < responseData.count {
            let count = responseData.withUnsafeBytes { write(STDOUT_FILENO, $0.baseAddress! + written, responseData.count - written) }
            if count > 0 {
                written += count
            } else if count < 0, errno == EINTR {
                continue
            } else {
                break
            }
        }
    }
    exit(statusCode == 403 ? 2 : 0)

} else {
    // Fire-and-forget. Claude Code uses async:true, but Codex, Cursor, Kimi
    // and Grok wait for this process: an event is not worth delaying the
    // agent's tool call. One request, given up a quarter of a second after
    // it is sent; a Masko that is not listening refuses it at once.
    let (code, _) = postHook(to: listeningPort, body: finalData, connectTimeout: 0.25, timeout: 2, replyTimeout: 0.25)
    if code == 0 {
        log("Fire-and-forget dropped: \(eventName) server not healthy")
    } else {
        log("Fire-and-forget done: \(eventName) -> HTTP \(code)")
    }
    exit(0)
}
