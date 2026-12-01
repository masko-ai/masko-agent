import Foundation

/// Masko Agent's link to masko.ai for agents that run elsewhere, such as a
/// Hermes on a server: a heartbeat so masko.ai knows this install is running,
/// pairing codes for remote agents, and the relay inbox. Each message from a
/// remote agent is replayed into this app's own local Hermes endpoints, so it
/// shows on the mascot exactly like a local Hermes; answers to its questions
/// and approvals go back through masko.ai.
///
/// Identity is the install token: no account. Performance: a heartbeat a
/// minute and the inbox (one waiting request at a time) only while a remote
/// agent is paired or a pairing code is out; otherwise one heartbeat at
/// launch and one a day (`HeartbeatSchedule`).
/// A remote agent paired with this Mac through masko.ai.
struct RemoteAgentLink: Equatable {
    let id: String
    let label: String
    let lastUsedAt: String?
}

@MainActor
final class AgentRelayClient {
    static let inboxWait: TimeInterval = 25

    private var heartbeatTask: Task<Void, Never>?
    /// The heartbeat loop's current wait; cancelled to ping right away.
    private var heartbeatSleep: Task<Void, Never>?
    private var inboxTask: Task<Void, Never>?
    private(set) var pairedAgents = 0
    /// When the last pairing code handed out expires.
    private var pairingUntil: Date?
    private var lastPing: HeartbeatSchedule.Ping?
    private let replay = RelayReplayPump(
        local: { path, body, timeout in await AgentRelayClient.local(path, body: body, timeout: timeout) },
        answer: { id, answer in
            _ = await AgentRelayClient.call("POST", "/api/agent/relay/messages/\(id)/answer", body: ["answer": answer])
        }
    )

    /// masko.ai, or in a debug build MASKO_AGENT_RELAY_URL (a local server).
    static var baseURL: String {
        #if DEBUG
        if let override = ProcessInfo.processInfo.environment["MASKO_AGENT_RELAY_URL"], !override.isEmpty {
            return override.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        }
        #endif
        return Constants.agentServiceBaseURL
    }

    func start() {
        guard heartbeatTask == nil else { return }
        heartbeatTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let delay = HeartbeatSchedule.nextDelay(
                    pairedAgents: pairedAgents, pairingUntil: pairingUntil, lastPing: lastPing, now: Date()
                )
                if delay <= 0 {
                    await heartbeat()
                    continue
                }
                // A code that expired unused stops the inbox until a pairing.
                if !HeartbeatSchedule.isActive(pairedAgents: pairedAgents, pairingUntil: pairingUntil, now: Date()) {
                    stopInbox()
                }
                let sleep = Task<Void, Never> { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
                heartbeatSleep = sleep
                await sleep.value
                heartbeatSleep = nil
            }
        }
    }

    // MARK: - Heartbeat

    private func heartbeat() async {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
        let reply = await Self.call("POST", "/api/agent/heartbeat", body: ["app_version": version])
        lastPing = HeartbeatSchedule.Ping(at: Date(), succeeded: reply != nil)
        if let reply { pairedAgents = (reply["relay_links"] as? Int) ?? 0 }
        if let installId = reply?["install_id"] as? String {
            AnalyticsService.shared.setAgentInstallId(installId)
        }
        if HeartbeatSchedule.isActive(pairedAgents: pairedAgents, pairingUntil: pairingUntil, now: Date()) {
            startInbox()
        } else {
            stopInbox()
        }
    }

    /// A code a remote agent exchanges for its relay key, good for 10 minutes.
    static func pairingCode() async -> (code: String, expiresAt: String)? {
        guard let reply = await call("POST", "/api/agent/relay/pairings", body: [:]),
              let code = reply["code"] as? String else { return nil }
        return (code, reply["expires_at"] as? String ?? "")
    }

    /// The remote agents paired with this Mac, newest first; nil when
    /// masko.ai cannot be reached.
    static func remoteAgents() async -> [RemoteAgentLink]? {
        guard let reply = await call("GET", "/api/agent/relay/links", body: nil),
              let links = reply["links"] as? [[String: Any]] else { return nil }
        return links.compactMap { link in
            guard let id = link["id"] as? String else { return nil }
            return RemoteAgentLink(
                id: id,
                label: (link["label"] as? String) ?? "Remote agent",
                lastUsedAt: link["last_used_at"] as? String
            )
        }
    }

    /// Unpairs a remote agent: its relay key stops working at once.
    static func unpair(_ id: String) async -> Bool {
        guard let encoded = id.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-"))) else { return false }
        return await call("DELETE", "/api/agent/relay/links/\(encoded)", body: nil)?["revoked"] as? Bool == true
    }

    /// Starts listening right away, without waiting for the next heartbeat,
    /// once a code was handed out, and checks in every minute while the code
    /// is good so the pairing is noticed.
    func expectPairing() {
        pairingUntil = Date().addingTimeInterval(HeartbeatSchedule.pairingWindow)
        startInbox()
        heartbeatSleep?.cancel()
    }

    // MARK: - Inbox

    private func startInbox() {
        guard inboxTask == nil else { return }
        inboxTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let reply = await Self.call("GET", "/api/agent/relay/inbox?wait=\(Int(Self.inboxWait * 1000))", body: nil, timeout: Self.inboxWait + 15) else {
                    try? await Task.sleep(nanoseconds: 5_000_000_000)
                    continue
                }
                for message in (reply["messages"] as? [[String: Any]]) ?? [] {
                    self?.handle(message)
                }
            }
        }
    }

    private func stopInbox() {
        inboxTask?.cancel()
        inboxTask = nil
    }

    private func handle(_ message: [String: Any]) {
        replay.enqueue(message)
    }

    // MARK: - HTTP

    /// A masko.ai call with this install's token; the `data` of the reply.
    static func call(_ method: String, _ path: String, body: [String: Any]?, timeout: TimeInterval = 20) async -> [String: Any]? {
        guard let token = await RelayInstallToken.current(baseURL: baseURL),
              let url = URL(string: baseURL + path) else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = timeout
        request.setValue(token, forHTTPHeaderField: AgentInstallToken.header)
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        }
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse else { return nil }
        if http.statusCode == 401, http.value(forHTTPHeaderField: AgentInstallToken.requiredHeader) != nil {
            RelayInstallToken.forget(token, baseURL: baseURL)
            return nil
        }
        guard (200..<300).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return json["data"] as? [String: Any]
    }

    /// This app's own local API, as the Hermes plugin calls it on this Mac.
    static func local(_ path: String, body: [String: Any], timeout: TimeInterval) async -> [String: Any]? {
        let home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".masko-agent")
        guard let port = (try? String(contentsOf: home.appendingPathComponent("port"), encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines),
              let token = (try? String(contentsOf: home.appendingPathComponent("http-api-token"), encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines),
              let url = URL(string: "http://127.0.0.1:\(port)\(path)") else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (data, _) = try? await URLSession.shared.data(for: request) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
}

/// When the next heartbeat to masko.ai is due.
///
/// - Every minute while a remote agent is paired, or while a pairing code
///   handed out in the last 10 minutes may still be used.
/// - Otherwise the heartbeat is the daily "app opened" ping: one at launch,
///   then one a day.
/// - A failed daily ping is tried again after `retryInterval`, not in a
///   loop.
enum HeartbeatSchedule {
    struct Ping: Equatable {
        let at: Date
        let succeeded: Bool
    }

    static let pairedInterval: TimeInterval = 60
    static let idleInterval: TimeInterval = 24 * 60 * 60
    static let retryInterval: TimeInterval = 15 * 60
    static let pairingWindow: TimeInterval = 10 * 60

    static func isPairing(until: Date?, now: Date) -> Bool {
        guard let until else { return false }
        return now < until
    }

    /// A remote agent is paired or a pairing code may still be used: the
    /// heartbeat runs every minute and the relay inbox listens.
    static func isActive(pairedAgents: Int, pairingUntil: Date?, now: Date) -> Bool {
        pairedAgents > 0 || isPairing(until: pairingUntil, now: now)
    }

    /// Seconds from `now` until the next heartbeat; 0 when it is due.
    static func nextDelay(pairedAgents: Int, pairingUntil: Date?, lastPing: Ping?, now: Date) -> TimeInterval {
        guard let lastPing else { return 0 }
        let interval: TimeInterval
        if isActive(pairedAgents: pairedAgents, pairingUntil: pairingUntil, now: now) {
            interval = pairedInterval
        } else {
            interval = lastPing.succeeded ? idleInterval : retryInterval
        }
        return max(0, lastPing.at.addingTimeInterval(interval).timeIntervalSince(now))
    }
}

/// Replays relay inbox messages into this app's local Hermes endpoints.
///
/// - In inbox order, one after the other: an event starts once the message
///   before it is done, so a Stop never lands before the tool result before
///   it, and a question is posted only after the events the plugin flushed
///   ahead of it (invariant I09). A question's answer can take minutes, so
///   later messages only wait for the question to be posted.
/// - Each message id at most once, so a redelivered question neither opens a
///   second card nor answers the first one "unavailable" (invariant I10).
///
/// Performance: one task per message, a set of the last 512 ids.
@MainActor
final class RelayReplayPump {
    typealias Local = @MainActor (_ path: String, _ body: [String: Any], _ timeout: TimeInterval) async -> [String: Any]?
    typealias Answer = @MainActor (_ messageId: String, _ answer: [String: Any]) async -> Void

    static let rememberedIds = 512

    private let local: Local
    private let answer: Answer
    private var tail: Task<Void, Never>?
    private var seenIds: Set<String> = []
    private var seenOrder: [String] = []

    init(local: @escaping Local, answer: @escaping Answer) {
        self.local = local
        self.answer = answer
    }

    /// Queues `message`; nil when it is not a replayable message or its id
    /// was already replayed. The task ends once the message is replayed (a
    /// question once it is posted).
    @discardableResult
    func enqueue(_ message: [String: Any]) -> Task<Void, Never>? {
        guard let id = message["id"] as? String, let kind = message["kind"] as? String,
              kind == "event" || kind == "interaction",
              let body = message["body"] as? [String: Any],
              remember(id) else { return nil }
        let previous = tail
        let local = local
        let answer = answer
        let task = Task { @MainActor in
            await previous?.value
            if kind == "event" {
                _ = await local("/v1/hermes/events", body, 5)
                return
            }
            // The local endpoint waits for the person's answer on the card.
            await withCheckedContinuation { (posted: CheckedContinuation<Void, Never>) in
                Task { @MainActor in
                    posted.resume()
                    let reply = await local("/v1/hermes/interactions", body, 600) ?? ["status": "unavailable"]
                    await answer(id, reply)
                }
            }
        }
        tail = task
        return task
    }

    private func remember(_ id: String) -> Bool {
        guard seenIds.insert(id).inserted else { return false }
        seenOrder.append(id)
        if seenOrder.count > Self.rememberedIds {
            seenIds.remove(seenOrder.removeFirst())
        }
        return true
    }
}

/// The install token for the relay's server: the app's own one on masko.ai;
/// in a debug build pointed at another server, a separate token for it, so
/// the real one is never replaced.
enum RelayInstallToken {
    static func current(baseURL: String) async -> String? {
        if baseURL == Constants.agentServiceBaseURL { return await AgentInstallToken.current() }
        let file = fileURL(baseURL: baseURL)
        if let stored = (try? String(contentsOf: file, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines),
           AgentInstallToken.isToken(stored) {
            return stored
        }
        guard let url = URL(string: baseURL + "/api/agent/installs") else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["app_version": "dev-relay"])
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 201,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let token = (json["data"] as? [String: Any])?["token"] as? String,
              AgentInstallToken.isToken(token) else { return nil }
        FileManager.default.createFile(atPath: file.path, contents: Data(token.utf8), attributes: [.posixPermissions: 0o600])
        return token
    }

    static func forget(_ rejected: String, baseURL: String) {
        if baseURL == Constants.agentServiceBaseURL { AgentInstallToken.forget(rejected); return }
        let file = fileURL(baseURL: baseURL)
        let stored = (try? String(contentsOf: file, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard stored == rejected else { return }
        try? FileManager.default.removeItem(at: file)
    }

    private static func fileURL(baseURL: String) -> URL {
        let host = URL(string: baseURL)?.host ?? "other"
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".masko-agent", isDirectory: true)
            .appendingPathComponent("install-token-\(host)")
    }
}
