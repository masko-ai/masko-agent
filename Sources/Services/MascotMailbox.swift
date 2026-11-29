import Foundation

/// Mascot visits through masko.ai: this install's address, its contacts, and
/// the mailbox where visits wait while a Mac is off. Every call carries the
/// install token; there is no account. masko.ai only lets a visit through
/// when its recipient accepted the sender, and caps visits per day.
///
/// Performance: one small GET every `pollInterval` while the app runs, and
/// nothing else unless someone sends or answers.
enum MascotMailboxClient {
    struct Failure: Error, LocalizedError, Equatable {
        let message: String
        var errorDescription: String? { message }
    }

    struct ContactRequest: Decodable, Equatable, Sendable {
        let from: String?
        let fromName: String

        enum CodingKeys: String, CodingKey {
            case from
            case fromName = "from_name"
        }
    }

    struct Inbox: Decodable, Equatable, Sendable {
        let contactRequests: [ContactRequest]
        let visits: [MascotVisit]

        enum CodingKeys: String, CodingKey {
            case contactRequests = "contact_requests"
            case visits
        }
    }

    struct Address: Decodable, Equatable, Sendable {
        let handle: String
        let displayName: String
        let mascotLink: String?

        enum CodingKeys: String, CodingKey {
            case handle
            case displayName = "display_name"
            case mascotLink = "mascot_link"
        }
    }

    static func setAddress(handle: String, displayName: String?, mascotLink: String?) async -> Result<Address, Failure> {
        var body: [String: Any] = ["handle": handle]
        if let displayName { body["display_name"] = displayName }
        if let mascotLink { body["mascot_link"] = mascotLink }
        return await send("POST", "/api/agent/address", body: body)
    }

    /// Asks `address` to accept visits from this install. "pending" until they do.
    static func requestContact(_ address: String) async -> Result<String, Failure> {
        struct Status: Decodable { let status: String }
        let result: Result<Status, Failure> = await send("POST", "/api/agent/contacts", body: ["address": address])
        return result.map(\.status)
    }

    static func decideContact(_ address: String, accept: Bool) async -> Result<String, Failure> {
        struct Status: Decodable { let status: String }
        let result: Result<Status, Failure> = await send(
            "POST", "/api/agent/contacts/decide",
            body: ["address": address, "action": accept ? "accept" : "block"]
        )
        return result.map(\.status)
    }

    static func sendVisit(to address: String, message: String?, voiceClipUrl: String?, mascotLink: String?) async -> Result<String, Failure> {
        struct Sent: Decodable { let id: String }
        var body: [String: Any] = ["to": address]
        if let message { body["message"] = message }
        if let voiceClipUrl { body["voice_clip_url"] = voiceClipUrl }
        if let mascotLink { body["mascot_link"] = mascotLink }
        let result: Result<Sent, Failure> = await send("POST", "/api/agent/visits", body: body)
        return result.map(\.id)
    }

    static func inbox() async -> Result<Inbox, Failure> {
        await send("GET", "/api/agent/inbox", body: nil)
    }

    static func answer(visit id: String, text: String?) async {
        let _: Result<Ignored, Failure> = await send(
            "POST", "/api/agent/visits/\(id)/answer", body: text.map { ["text": $0] } ?? [:]
        )
    }

    static func report(visit id: String) async {
        let _: Result<Ignored, Failure> = await send("POST", "/api/agent/visits/\(id)/report", body: [:])
    }

    private struct Ignored: Decodable {}

    private struct Envelope<T: Decodable>: Decodable {
        struct Problem: Decodable { let message: String }
        let data: T?
        let error: Problem?
    }

    /// One call with the install token. A 401 about the token drops it and
    /// tries once more with a new one.
    private static func send<T: Decodable>(_ method: String, _ path: String, body: [String: Any]?, retried: Bool = false) async -> Result<T, Failure> {
        guard let token = await AgentInstallToken.current() else {
            return .failure(Failure(message: "masko.ai cannot be reached."))
        }
        guard let url = URL(string: Constants.agentServiceBaseURL + path) else {
            return .failure(Failure(message: "Bad address."))
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 20
        request.setValue(token, forHTTPHeaderField: AgentInstallToken.header)
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        }
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse else {
            return .failure(Failure(message: "masko.ai cannot be reached."))
        }
        if http.statusCode == 401, http.value(forHTTPHeaderField: AgentInstallToken.requiredHeader) != nil, !retried {
            AgentInstallToken.forget()
            return await send(method, path, body: body, retried: true)
        }
        return decode(data, status: http.statusCode)
    }

    /// The `{data}` of a success, or the `{error: {message}}` of a refusal. Pure.
    static func decode<T: Decodable>(_ data: Data, status: Int) -> Result<T, Failure> {
        guard let envelope = try? JSONDecoder().decode(Envelope<T>.self, from: data) else {
            return .failure(Failure(message: "masko.ai answered HTTP \(status)."))
        }
        if (200..<300).contains(status), let value = envelope.data { return .success(value) }
        return .failure(Failure(message: envelope.error?.message ?? "masko.ai answered HTTP \(status)."))
    }
}

/// Checks the mailbox while the app runs: asks the person about each new
/// contact request (accept, block, or later) and plays each visit, then sends
/// the answer back. One thing at a time, never while a visit is on screen.
@MainActor
final class MascotMailboxPoller {
    static let pollInterval: TimeInterval = 20
    /// The longest wait after failures (masko.ai down, or the route missing).
    static let maxPollInterval: TimeInterval = 600

    /// The next wait: the base after a success, doubled after a failure, at
    /// most `maxPollInterval`. Pure.
    static func nextInterval(after current: TimeInterval, succeeded: Bool) -> TimeInterval {
        succeeded ? pollInterval : min(maxPollInterval, current * 2)
    }

    private let host: any MaskoMCPHost
    private var task: Task<Void, Never>?
    /// Requests the person put off this run: asked again after a restart.
    private var later: Set<String> = []

    init(host: any MaskoMCPHost) {
        self.host = host
    }

    func start() {
        guard task == nil else { return }
        task = Task { @MainActor [weak self] in
            var interval = Self.pollInterval
            while !Task.isCancelled {
                let succeeded = await self?.check() ?? false
                interval = Self.nextInterval(after: interval, succeeded: succeeded)
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    /// One look at the mailbox; false when masko.ai could not answer.
    @discardableResult
    func check() async -> Bool {
        guard case let .success(inbox) = await MascotMailboxClient.inbox() else { return false }
        for request in inbox.contactRequests {
            guard let address = request.from, !later.contains(address) else { continue }
            await decide(request, address: address)
        }
        for visit in inbox.visits {
            await play(visit)
        }
        return true
    }

    private func decide(_ request: MascotMailboxClient.ContactRequest, address: String) async {
        let result = await host.ask(
            question: "\(request.fromName) (@\(address)) wants to send their mascot to your screen with messages.",
            options: ["Accept", "Block", "Later"],
            timeout: 120,
            askedBy: "Visits"
        )
        switch result {
        case let .answered(answer) where answer == "Accept":
            _ = await MascotMailboxClient.decideContact(address, accept: true)
        case let .answered(answer) where answer == "Block":
            _ = await MascotMailboxClient.decideContact(address, accept: false)
        default:
            later.insert(address)
        }
    }

    private func play(_ visit: MascotVisit) async {
        switch await host.visit(visit) {
        case let .reply(text):
            await MascotMailboxClient.answer(visit: visit.id, text: text)
        case .ok:
            await MascotMailboxClient.answer(visit: visit.id, text: nil)
        case .report:
            await MascotMailboxClient.report(visit: visit.id)
        case .timedOut:
            break
        }
    }
}
