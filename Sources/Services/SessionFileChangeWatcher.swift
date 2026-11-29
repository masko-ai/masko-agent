import AppKit
import CoreServices
import Foundation
import OSLog

enum SessionFileReconciliationReason: String, Equatable, Sendable {
    case startup
    case periodic
    case eventsDropped
    case rootChanged
    case wake
}

enum SessionFileChange: Equatable, Sendable {
    case paths(Set<URL>)
    case reconciliationRequired(SessionFileReconciliationReason)
}

protocol SessionFileChangeWatching: AnyObject {
    var onChange: ((SessionFileChange) -> Void)? { get set }
    func start() throws
    func stop()
}

enum SessionMonitorDiagnostics {
    private static let logger = Logger(subsystem: "com.masko.agent", category: "SessionMonitoring")

    static func log(_ message: String) {
        logger.notice("\(message, privacy: .public)")
    }
}

/// Recursive FSEvents watcher for agent session roots. All stream callbacks,
/// coalescing, and recovery signals run on one private utility queue.
final class SessionFileChangeWatcher: SessionFileChangeWatching, @unchecked Sendable {
    var onChange: ((SessionFileChange) -> Void)? {
        get { withQueueIsolation { changeHandler } }
        set { withQueueIsolation { changeHandler = newValue } }
    }

    private let intendedRoot: URL
    private let latency: CFTimeInterval
    private let reconciliationInterval: TimeInterval
    private let fallbackReconciliationInterval: TimeInterval
    private let queue: DispatchQueue
    private let queueIdentity = DispatchSpecificKey<UInt8>()
    /// Isolated to `queue`. `@unchecked Sendable` exists only because the C
    /// FSEvents context carries this object through an opaque pointer.
    private var changeHandler: ((SessionFileChange) -> Void)?
    private var stream: FSEventStreamRef?
    private var watchedRoot: URL?
    private var periodicTimer: DispatchSourceTimer?
    private var wakeObserver: NSObjectProtocol?
    private var pendingPaths: Set<URL> = []
    private var coalescingWorkItem: DispatchWorkItem?
    private var isStarted = false
    private var generation: UInt64 = 0

    init(
        rootURL: URL,
        latency: CFTimeInterval = 0.3,
        reconciliationInterval: TimeInterval = 60,
        fallbackReconciliationInterval: TimeInterval = 1,
        queueLabel: String? = nil
    ) {
        intendedRoot = Self.normalized(rootURL)
        self.latency = latency
        self.reconciliationInterval = reconciliationInterval
        self.fallbackReconciliationInterval = fallbackReconciliationInterval
        queue = DispatchQueue(
            label: queueLabel ?? "ai.masko.session-files.\(UUID().uuidString)",
            qos: .utility
        )
        queue.setSpecific(key: queueIdentity, value: 1)
    }

    /// Never throws today: when FSEvents cannot watch the root, the watcher
    /// polls instead, asking for a reconciliation scan every
    /// `fallbackReconciliationInterval`. The monitors then keep one pipeline.
    func start() throws {
        var startedGeneration: UInt64?
        withQueueIsolation {
            guard !isStarted else { return }
            isStarted = true
            generation &+= 1
            do {
                try rebuildStream()
                startPeriodicReconciliation(every: reconciliationInterval, leeway: .seconds(5))
            } catch {
                SessionMonitorDiagnostics.log(
                    "FSEvents unavailable for \(intendedRoot.lastPathComponent), polling instead: \(error.localizedDescription)"
                )
                startPeriodicReconciliation(every: fallbackReconciliationInterval, leeway: .milliseconds(100))
            }
            startedGeneration = generation
        }
        installWakeObserver()
        if let startedGeneration {
            queue.async { [weak self] in
                self?.emit(.reconciliationRequired(.startup), generation: startedGeneration)
            }
        }
    }

    func stop() {
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
        }
        wakeObserver = nil
        withQueueIsolation {
            guard isStarted || stream != nil || periodicTimer != nil else {
                return
            }
            isStarted = false
            generation &+= 1
            coalescingWorkItem?.cancel()
            coalescingWorkItem = nil
            pendingPaths.removeAll()
            periodicTimer?.cancel()
            periodicTimer = nil
            destroyStream()
        }
        withQueueIsolation { changeHandler = nil }
    }

    /// Avoids a self-deadlock if lifecycle cleanup is ever triggered from a
    /// watcher callback while keeping all mutable watcher state on one queue.
    private func withQueueIsolation<T>(_ work: () throws -> T) rethrows -> T {
        if DispatchQueue.getSpecific(key: queueIdentity) != nil {
            return try work()
        }
        return try queue.sync(execute: work)
    }

    private func installWakeObserver() {
        guard wakeObserver == nil else { return }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.queue.async {
                guard self.isStarted else { return }
                self.emit(.reconciliationRequired(.wake), generation: self.generation)
            }
        }
    }

    private func startPeriodicReconciliation(every interval: TimeInterval, leeway: DispatchTimeInterval) {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(
            deadline: .now() + interval,
            repeating: interval,
            leeway: leeway
        )
        timer.setEventHandler { [weak self] in
            guard let self, self.isStarted else { return }
            self.emit(.reconciliationRequired(.periodic), generation: self.generation)
        }
        timer.resume()
        periodicTimer = timer
    }

    private func rebuildStream() throws {
        destroyStream()
        let root = nearestExistingAncestor(of: intendedRoot)
        watchedRoot = root

        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )
        let callback: FSEventStreamCallback = { _, info, count, rawPaths, rawFlags, _ in
            guard let info else { return }
            let watcher = Unmanaged<SessionFileChangeWatcher>.fromOpaque(info).takeUnretainedValue()
            let paths = unsafeBitCast(rawPaths, to: NSArray.self) as? [String] ?? []
            watcher.consume(paths: paths, flags: rawFlags, count: count)
        }
        // NoDefer bounds delivery from the first filesystem change. Without
        // it, writes in one busy transcript can hold the final event from a
        // different transcript, leaving an interrupted session running until
        // reconciliation.
        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagUseCFTypes
                | kFSEventStreamCreateFlagFileEvents
                | kFSEventStreamCreateFlagWatchRoot
                | kFSEventStreamCreateFlagIgnoreSelf
                | kFSEventStreamCreateFlagNoDefer
        )
        guard let created = FSEventStreamCreate(
            nil,
            callback,
            &context,
            [root.path] as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            latency,
            flags
        ) else {
            throw CocoaError(.fileReadUnknown)
        }
        FSEventStreamSetDispatchQueue(created, queue)
        guard FSEventStreamStart(created) else {
            FSEventStreamInvalidate(created)
            FSEventStreamRelease(created)
            throw CocoaError(.fileReadUnknown)
        }
        stream = created
        SessionMonitorDiagnostics.log("watching \(root.lastPathComponent) for \(intendedRoot.lastPathComponent)")
    }

    private func destroyStream() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
        watchedRoot = nil
    }

    private func consume(
        paths: [String],
        flags: UnsafePointer<FSEventStreamEventFlags>,
        count: Int
    ) {
        guard isStarted else { return }
        #if DEBUG
        PerfProbe.track(.sessionWatcherCallback)
        #endif
        var requiresDroppedReconciliation = false
        var requiresRootReconciliation = false
        var changed: Set<URL> = []

        for index in 0..<min(count, paths.count) {
            let eventFlags = flags[index]
            if eventFlags & FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs) != 0
                || eventFlags & FSEventStreamEventFlags(kFSEventStreamEventFlagUserDropped) != 0
                || eventFlags & FSEventStreamEventFlags(kFSEventStreamEventFlagKernelDropped) != 0 {
                requiresDroppedReconciliation = true
            }
            if eventFlags & FSEventStreamEventFlags(kFSEventStreamEventFlagRootChanged) != 0
                || eventFlags & FSEventStreamEventFlags(kFSEventStreamEventFlagEventIdsWrapped) != 0 {
                requiresRootReconciliation = true
            }

            let url = Self.normalized(URL(fileURLWithPath: paths[index]))
            if isRelevant(url) {
                changed.insert(url)
                #if DEBUG
                PerfProbe.track(.sessionChangedFile)
                #endif
            }
        }

        if watchedRoot != intendedRoot,
           FileManager.default.fileExists(atPath: intendedRoot.path) {
            requiresRootReconciliation = true
        }

        if requiresRootReconciliation {
            do {
                try rebuildStream()
            } catch {
                SessionMonitorDiagnostics.log("failed to rebuild watcher root: \(error.localizedDescription)")
            }
            emit(.reconciliationRequired(.rootChanged), generation: generation)
        } else if requiresDroppedReconciliation {
            emit(.reconciliationRequired(.eventsDropped), generation: generation)
        }
        enqueue(changed)
    }

    private func enqueue(_ paths: Set<URL>) {
        guard !paths.isEmpty else { return }
        pendingPaths.formUnion(paths)
        // Bound delivery from the first observed change. A trailing debounce
        // can be postponed forever when any watched transcript is busy,
        // starving terminal events such as Escape in every other session.
        guard coalescingWorkItem == nil else { return }
        let currentGeneration = generation
        let workItem = DispatchWorkItem { [weak self] in
            guard let self, self.isStarted, self.generation == currentGeneration else { return }
            let paths = self.pendingPaths
            self.pendingPaths.removeAll()
            self.coalescingWorkItem = nil
            self.emit(.paths(paths), generation: currentGeneration)
        }
        coalescingWorkItem = workItem
        queue.asyncAfter(deadline: .now() + latency, execute: workItem)
    }

    private func emit(_ change: SessionFileChange, generation: UInt64) {
        guard isStarted, self.generation == generation else { return }
        changeHandler?(change)
    }

    private func isRelevant(_ url: URL) -> Bool {
        Self.contains(intendedRoot, url) || Self.contains(url, intendedRoot)
    }

    private func nearestExistingAncestor(of url: URL) -> URL {
        var candidate = url
        while !FileManager.default.fileExists(atPath: candidate.path) {
            let parent = candidate.deletingLastPathComponent()
            if parent.path == candidate.path { return parent }
            candidate = parent
        }
        return candidate
    }

    private static func normalized(_ url: URL) -> URL {
        url.standardizedFileURL.resolvingSymlinksInPath()
    }

    private static func contains(_ root: URL, _ candidate: URL) -> Bool {
        candidate.path == root.path || candidate.path.hasPrefix(root.path + "/")
    }
}
