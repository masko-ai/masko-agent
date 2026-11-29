import Foundation

enum AgentProcessDetector {
    nonisolated static func isRunning(
        source: AgentSource,
        matchers: [[String]]
    ) -> Bool {
        matchers.contains { matcher in
            !matchingProcessIDs(arguments: matcher).isEmpty
        }
    }

    nonisolated private static func matchingProcessIDs(arguments: [String]) -> [pid_t] {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        process.arguments = arguments
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0,
                  let text = String(data: data, encoding: .utf8) else {
                return []
            }
            return text
                .split(whereSeparator: \.isWhitespace)
                .compactMap { pid_t($0) }
        } catch {
            return []
        }
    }
}

@MainActor
final class AgentSessionReconciler {
    typealias ProcessStatusProvider = (AgentSource, [[String]]) -> Bool
    typealias ModificationDateProvider = (String) -> Date?

    private let sessionStore: SessionStore
    private let policiesBySource: [AgentSource: AgentSessionReconciliationPolicy]
    private let processStatusProvider: ProcessStatusProvider
    private let modificationDateProvider: ModificationDateProvider
    private let dateProvider: () -> Date
    private let onChanged: () -> Void
    private var timer: Timer?

    init(
        sessionStore: SessionStore,
        policies: [AgentSessionReconciliationPolicy] = AgentSessionReconciliationPolicy.defaults,
        processStatusProvider: @escaping ProcessStatusProvider = AgentProcessDetector.isRunning,
        modificationDateProvider: @escaping ModificationDateProvider = AgentSessionReconciler.fileModificationDate,
        dateProvider: @escaping () -> Date = Date.init,
        onChanged: @escaping () -> Void = {}
    ) {
        self.sessionStore = sessionStore
        self.policiesBySource = Dictionary(uniqueKeysWithValues: policies.map { ($0.source, $0) })
        self.processStatusProvider = processStatusProvider
        self.modificationDateProvider = modificationDateProvider
        self.dateProvider = dateProvider
        self.onChanged = onChanged
    }

    func start(interval: TimeInterval = 10) {
        stop()
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.reconcileIfNeeded()
            }
        }
        reconcileIfNeeded()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    func reconcileIfNeeded() {
        let activeSessions = sessionStore.activeSessions
        guard !activeSessions.isEmpty else { return }

        let policies = policiesBySource
        let processStatusProvider = processStatusProvider
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let runningSources = Set(policies.values.compactMap { policy in
                processStatusProvider(policy.source, policy.processMatchers) ? policy.source : nil
            })
            DispatchQueue.main.async {
                self?.applyReconciliation(runningSources: runningSources)
            }
        }
    }

    private func applyReconciliation(runningSources: Set<AgentSource>) {
        let activeSessions = sessionStore.activeSessions
        guard !activeSessions.isEmpty else { return }

        let now = dateProvider()
        let idsToEnd = Set(activeSessions.compactMap { session in
            guard runningSources.contains(session.agentSource) else { return session.id }
            return shouldEnd(session, now: now) ? session.id : nil
        })

        let idsToIdle = Set(activeSessions.compactMap { session in
            !idsToEnd.contains(session.id) && missedItsStop(session, now: now) ? session.id : nil
        })

        let ended = sessionStore.endSessions(ids: idsToEnd)
        let idled = sessionStore.idleSessions(ids: idsToIdle)
        if ended || idled {
            onChanged()
        }
    }

    private func missedItsStop(_ session: AgentSession, now: Date) -> Bool {
        guard session.phase == .running,
              let quietAfter = policiesBySource[session.agentSource]?.runningTranscriptQuietAfter,
              let lastEventAt = session.lastEventAt,
              now.timeIntervalSince(lastEventAt) > Self.silenceBeforeTranscriptCheck,
              let transcriptPath = session.transcriptPath,
              let modifiedAt = modificationDateProvider(transcriptPath) else { return false }
        return now.timeIntervalSince(modifiedAt) > quietAfter
    }

    /// Never second-guess a session that spoke in the last two minutes.
    private static let silenceBeforeTranscriptCheck: TimeInterval = 120

    private func shouldEnd(_ session: AgentSession, now: Date) -> Bool {
        let policy = policiesBySource[session.agentSource]
        let staleAfter = policy?.staleAfter ?? 3600
        guard let lastEventAt = session.lastEventAt else { return false }

        let silentFor = now.timeIntervalSince(lastEventAt)
        if session.phase == .running,
           let runningSilenceTimeout = policy?.runningSilenceTimeout,
           silentFor > runningSilenceTimeout {
            return true
        }

        guard silentFor > staleAfter else { return false }

        if let transcriptRecentGrace = policy?.transcriptRecentGrace,
           let transcriptPath = session.transcriptPath,
           let modifiedAt = modificationDateProvider(transcriptPath),
           now.timeIntervalSince(modifiedAt) < transcriptRecentGrace {
            return false
        }

        return true
    }

    nonisolated private static func fileModificationDate(path: String) -> Date? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path) else {
            return nil
        }
        return attrs[.modificationDate] as? Date
    }
}
