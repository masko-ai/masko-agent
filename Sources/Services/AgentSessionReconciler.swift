import Foundation

/// The running processes, read once from the kernel and matched the way
/// `/usr/bin/pgrep` matches them. A matcher is `["-x", pattern]` (the whole
/// base name of `argv[0]`) or `["-f", pattern]` (anywhere in the arguments
/// joined by spaces); patterns are POSIX extended regular expressions.
/// Like pgrep, this process and its ancestors never match. Unlike pgrep,
/// which asks a system service, another user's process is known only by its
/// executable path; the agents all run as the person.
///
/// Performance: one pass over about 800 processes costs about 20 ms and no
/// child process. The reconciler used to start one pgrep per matcher: 18
/// processes and 635 ms every 10 seconds.
struct RunningProcesses {
    struct Entry {
        let pid: pid_t
        let startTime: timeval
        /// Base name of `argv[0]`.
        let name: String
        /// The arguments joined by spaces.
        let commandLine: String
    }

    let entries: [Entry]

    func firstMatch(_ matcher: [String]) -> Entry? {
        guard let (matchesArguments, wholeString, pattern) = Self.parse(matcher) else { return nil }
        var expression = regex_t()
        guard regcomp(&expression, pattern, REG_EXTENDED) == 0 else { return nil }
        defer { regfree(&expression) }
        return entries.first { entry in
            let text = matchesArguments ? entry.commandLine : entry.name
            var match = regmatch_t()
            guard regexec(&expression, text, 1, &match, 0) == 0 else { return false }
            return !wholeString || (match.rm_so == 0 && Int(match.rm_eo) == text.utf8.count)
        }
    }

    /// The matcher shapes the policies use. Anything else never matches.
    static func parse(_ matcher: [String]) -> (matchesArguments: Bool, wholeString: Bool, pattern: String)? {
        guard matcher.count == 2 else { return nil }
        switch matcher[0] {
        case "-x": return (false, true, matcher[1])
        case "-f": return (true, false, matcher[1])
        default: return nil
        }
    }

    static func snapshot() -> RunningProcesses {
        let processes = allProcesses()
        var excluded: Set<pid_t> = []
        let parents = Dictionary(processes.map { ($0.kp_proc.p_pid, $0.kp_eproc.e_ppid) }) { first, _ in first }
        var ancestor = getpid()
        while ancestor > 0, excluded.insert(ancestor).inserted {
            ancestor = parents[ancestor] ?? 0
        }

        var argumentLimit: Int32 = 0
        var limitSize = MemoryLayout<Int32>.size
        var limitQuery = [CTL_KERN, KERN_ARGMAX]
        if sysctl(&limitQuery, 2, &argumentLimit, &limitSize, nil, 0) != 0 || argumentLimit <= 0 {
            argumentLimit = 1_048_576
        }
        let buffer = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: Int(argumentLimit))
        defer { buffer.deallocate() }

        var entries: [Entry] = []
        entries.reserveCapacity(processes.count)
        for var process in processes {
            let pid = process.kp_proc.p_pid
            guard !excluded.contains(pid), process.kp_proc.p_flag & P_SYSTEM == 0 else { continue }
            let shortName = withUnsafeBytes(of: &process.kp_proc.p_comm) { raw in
                String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
            }
            let arguments = arguments(of: pid, buffer: buffer)
            // Another user's process (root daemons) keeps its arguments to
            // itself: its executable path stands in for them.
            let commandLine = arguments?.joined(separator: " ") ?? executablePath(of: pid) ?? shortName
            let program = arguments?.first ?? commandLine
            entries.append(Entry(
                pid: pid,
                startTime: process.kp_proc.p_starttime,
                name: program.split(separator: "/", omittingEmptySubsequences: false).last.map(String.init) ?? program,
                commandLine: commandLine
            ))
        }
        return RunningProcesses(entries: entries)
    }

    /// True while the process that `entry` describes is still running.
    static func isStillRunning(_ entry: Entry) -> Bool {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var query = [CTL_KERN, KERN_PROC, KERN_PROC_PID, entry.pid]
        guard sysctl(&query, 4, &info, &size, nil, 0) == 0, size > 0 else { return false }
        return info.kp_proc.p_pid == entry.pid
            && info.kp_proc.p_stat != SZOMB
            && info.kp_proc.p_starttime.tv_sec == entry.startTime.tv_sec
            && info.kp_proc.p_starttime.tv_usec == entry.startTime.tv_usec
    }

    private static func executablePath(of pid: pid_t) -> String? {
        var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { return nil }
        return String(cString: path)
    }

    private static func allProcesses() -> [kinfo_proc] {
        var query = [CTL_KERN, KERN_PROC, KERN_PROC_ALL]
        // The list can grow between the size call and the read: retry.
        for _ in 0..<4 {
            var size = 0
            guard sysctl(&query, 3, nil, &size, nil, 0) == 0 else { return [] }
            let capacity = size / MemoryLayout<kinfo_proc>.stride + 32
            var list = [kinfo_proc](repeating: kinfo_proc(), count: capacity)
            size = capacity * MemoryLayout<kinfo_proc>.stride
            if sysctl(&query, 3, &list, &size, nil, 0) == 0 {
                return Array(list.prefix(size / MemoryLayout<kinfo_proc>.stride))
            }
            guard errno == ENOMEM else { return [] }
        }
        return []
    }

    /// `argv` of a process from KERN_PROCARGS2: argc, the executable path,
    /// zero padding, then the arguments. Nil when the kernel gives none.
    private static func arguments(of pid: pid_t, buffer: UnsafeMutableBufferPointer<UInt8>) -> [String]? {
        var query = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = buffer.count
        guard sysctl(&query, 3, buffer.baseAddress, &size, nil, 0) == 0,
              size > MemoryLayout<Int32>.size else { return nil }
        let count = Int(UnsafeRawPointer(buffer.baseAddress!).loadUnaligned(as: Int32.self))
        var index = MemoryLayout<Int32>.size
        while index < size, buffer[index] != 0 { index += 1 }
        while index < size, buffer[index] == 0 { index += 1 }
        var arguments: [String] = []
        arguments.reserveCapacity(max(0, min(count, 64)))
        while arguments.count < count, index < size {
            let start = index
            while index < size, buffer[index] != 0 { index += 1 }
            arguments.append(String(decoding: UnsafeBufferPointer(rebasing: buffer[start..<index]), as: UTF8.self))
            index += 1
        }
        return arguments
    }
}

enum AgentProcessDetector {
    nonisolated static func isRunning(
        source: AgentSource,
        matchers: [[String]]
    ) -> Bool {
        let processes = RunningProcesses.snapshot()
        return matchers.contains { processes.firstMatch($0) != nil }
    }
}

/// Answers "which of these agents' programs are running?" for the
/// reconciler, every 10 seconds, for as long as a session is active.
///
/// Performance: it remembers the process that matched last time. While that
/// process lives, an agent costs one sysctl; the process list is read again
/// only when it is gone, and once for all the agents of one pass.
final class AgentProcessWatch {
    private let lock = NSLock()
    private var lastMatch: [AgentSource: RunningProcesses.Entry] = [:]

    func runningSources(among policies: [AgentSessionReconciliationPolicy]) -> Set<AgentSource> {
        lock.lock()
        defer { lock.unlock() }
        var processes: RunningProcesses?
        var running: Set<AgentSource> = []
        for policy in policies {
            if let known = lastMatch[policy.source], RunningProcesses.isStillRunning(known) {
                running.insert(policy.source)
                continue
            }
            let current = processes ?? RunningProcesses.snapshot()
            processes = current
            lastMatch[policy.source] = policy.processMatchers.lazy.compactMap(current.firstMatch).first
            if lastMatch[policy.source] != nil {
                running.insert(policy.source)
            }
        }
        return running
    }
}

@MainActor
final class AgentSessionReconciler {
    typealias ProcessStatusProvider = (AgentSource, [[String]]) -> Bool
    typealias ModificationDateProvider = (String) -> Date?

    private let sessionStore: SessionStore
    private let policiesBySource: [AgentSource: AgentSessionReconciliationPolicy]
    /// Tests answer for the process list. Nil reads the real one.
    private let processStatusProvider: ProcessStatusProvider?
    private let processWatch = AgentProcessWatch()
    private let modificationDateProvider: ModificationDateProvider
    private let dateProvider: () -> Date
    private let onChanged: () -> Void
    private var timer: Timer?

    init(
        sessionStore: SessionStore,
        policies: [AgentSessionReconciliationPolicy] = AgentSessionReconciliationPolicy.defaults,
        processStatusProvider: ProcessStatusProvider? = nil,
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

        // Only the agents that have a session are looked for.
        let checkedSources = Set(activeSessions.map(\.agentSource))
        let policies = policiesBySource.values.filter { checkedSources.contains($0.source) }
        let processStatusProvider = processStatusProvider
        let processWatch = processWatch
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let runningSources: Set<AgentSource>
            if let processStatusProvider {
                runningSources = Set(policies.compactMap { policy in
                    processStatusProvider(policy.source, policy.processMatchers) ? policy.source : nil
                })
            } else {
                runningSources = processWatch.runningSources(among: policies)
            }
            DispatchQueue.main.async {
                self?.applyReconciliation(runningSources: runningSources, checkedSources: checkedSources)
            }
        }
    }

    private func applyReconciliation(runningSources: Set<AgentSource>, checkedSources: Set<AgentSource>) {
        let activeSessions = sessionStore.activeSessions
        guard !activeSessions.isEmpty else { return }

        let now = dateProvider()
        let idsToEnd = Set(activeSessions.compactMap { session in
            // A source whose first session arrived during the check was not
            // looked for: the next pass decides. A source without a policy
            // has no process to look for, so only staleness ends it
            // (invariant I07).
            if checkedSources.contains(session.agentSource),
               let policy = policiesBySource[session.agentSource],
               !runningSources.contains(session.agentSource),
               Self.endsWithoutLocalProcess(session, policy: policy, now: now) {
                return session.id
            }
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

    /// A missing local process ends a session at once, except for an agent
    /// that may run elsewhere and spoke within its grace (invariant I07).
    static func endsWithoutLocalProcess(_ session: AgentSession, policy: AgentSessionReconciliationPolicy, now: Date) -> Bool {
        guard let grace = policy.noLocalProcessGrace else { return true }
        guard let lastEventAt = session.lastEventAt else { return true }
        return now.timeIntervalSince(lastEventAt) > grace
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
