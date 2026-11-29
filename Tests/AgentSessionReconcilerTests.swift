import XCTest
@testable import masko

@MainActor
final class AgentSessionReconcilerTests: XCTestCase {
    private var store: SessionStore!
    private var now: Date!
    private var runningSources: Set<AgentSource>!
    private var modificationDates: [String: Date]!
    private var reconciler: AgentSessionReconciler!

    override func setUp() async throws {
        store = SessionStore()
        now = Date()
        runningSources = []
        modificationDates = [:]
        reconciler = AgentSessionReconciler(
            sessionStore: store,
            processStatusProvider: { [weak self] source, _ in
                self?.runningSources.contains(source) ?? false
            },
            modificationDateProvider: { [weak self] path in
                self?.modificationDates[path]
            },
            dateProvider: { [weak self] in
                self?.now ?? Date()
            }
        )
    }

    override func tearDown() async throws {
        reconciler.stop()
        reconciler = nil
        store.stopTimers()
        store = nil
        now = nil
        runningSources = nil
        modificationDates = nil
    }

    func testKeepsRecentCursorSessionWhenCursorProcessExists() async {
        runningSources = [.cursor]
        let sessionId = "cursor-live-\(UUID().uuidString)"
        store.recordSessionEvent(AgentSessionEvent(
            sessionId: sessionId,
            kind: .running,
            projectDir: "/tmp/project",
            projectName: "project",
            source: .cursor,
            occurredAt: now
        ))

        reconciler.reconcileIfNeeded()
        try? await Task.sleep(nanoseconds: 100_000_000)

        let session = store.sessions.first(where: { $0.id == sessionId })
        XCTAssertEqual(session?.status, .active)
        XCTAssertEqual(session?.phase, .running)
    }

    func testEndsStaleCursorSessionWithoutTranscriptWhenCursorProcessExists() async {
        runningSources = [.cursor]
        let sessionId = "cursor-stale-open-app-\(UUID().uuidString)"
        store.recordSessionEvent(AgentSessionEvent(
            sessionId: sessionId,
            kind: .running,
            projectDir: "/tmp/project",
            projectName: "project",
            source: .cursor,
            occurredAt: now.addingTimeInterval(-7200)
        ))

        reconciler.reconcileIfNeeded()
        try? await Task.sleep(nanoseconds: 100_000_000)

        let session = store.sessions.first(where: { $0.id == sessionId })
        XCTAssertEqual(session?.status, .ended)
        XCTAssertEqual(session?.phase, .idle)
    }

    func testEndsSilentRunningCursorSessionWhenCursorProcessExists() async {
        runningSources = [.cursor]
        let sessionId = "cursor-silent-running-\(UUID().uuidString)"
        store.recordSessionEvent(AgentSessionEvent(
            sessionId: sessionId,
            kind: .running,
            projectDir: "/tmp/project",
            projectName: "project",
            source: .cursor,
            occurredAt: now.addingTimeInterval(-60)
        ))

        reconciler.reconcileIfNeeded()
        try? await Task.sleep(nanoseconds: 100_000_000)

        let session = store.sessions.first(where: { $0.id == sessionId })
        XCTAssertEqual(session?.status, .ended)
        XCTAssertEqual(session?.phase, .idle)
    }

    func testEndsSilentRunningCursorSessionEvenWithRecentTranscript() async {
        runningSources = [.cursor]
        let sessionId = "cursor-silent-recent-transcript-\(UUID().uuidString)"
        let transcriptPath = "/tmp/masko-transcript-\(UUID().uuidString).jsonl"
        modificationDates[transcriptPath] = now
        store.recordSessionEvent(AgentSessionEvent(
            sessionId: sessionId,
            kind: .running,
            projectDir: "/tmp/project",
            projectName: "project",
            source: .cursor,
            transcriptPath: transcriptPath,
            occurredAt: now.addingTimeInterval(-60)
        ))

        reconciler.reconcileIfNeeded()
        try? await Task.sleep(nanoseconds: 100_000_000)

        let session = store.sessions.first(where: { $0.id == sessionId })
        XCTAssertEqual(session?.status, .ended)
        XCTAssertEqual(session?.phase, .idle)
    }

    func testKeepsStaleClaudeSessionWhenTranscriptWasRecentlyModified() async {
        runningSources = [.claudeCode]
        let sessionId = "claude-recent-transcript-\(UUID().uuidString)"
        let transcriptPath = "/tmp/masko-transcript-\(UUID().uuidString).jsonl"
        modificationDates[transcriptPath] = now
        store.recordSessionEvent(AgentSessionEvent(
            sessionId: sessionId,
            kind: .running,
            projectDir: "/tmp/project",
            projectName: "project",
            source: .claudeCode,
            transcriptPath: transcriptPath,
            occurredAt: now.addingTimeInterval(-7200)
        ))

        reconciler.reconcileIfNeeded()
        try? await Task.sleep(nanoseconds: 100_000_000)

        let session = store.sessions.first(where: { $0.id == sessionId })
        XCTAssertEqual(session?.status, .active)
        XCTAssertEqual(session?.phase, .running)
    }

    func testEndsClaudeSessionWhenOnlyCursorProcessExists() async {
        runningSources = [.cursor]
        let sessionId = "claude-dead-with-cursor-open-\(UUID().uuidString)"
        store.recordSessionEvent(AgentSessionEvent(
            sessionId: sessionId,
            kind: .running,
            projectDir: "/tmp/project",
            projectName: "project",
            source: .claudeCode,
            occurredAt: now
        ))

        reconciler.reconcileIfNeeded()
        try? await Task.sleep(nanoseconds: 100_000_000)

        let session = store.sessions.first(where: { $0.id == sessionId })
        XCTAssertEqual(session?.status, .ended)
        XCTAssertEqual(session?.phase, .idle)
    }

    func testEndsAllActiveSessionsWhenNoAssistantProcessExists() async {
        runningSources = []
        let sessionId = "cursor-stale-\(UUID().uuidString)"
        store.recordSessionEvent(AgentSessionEvent(
            sessionId: sessionId,
            kind: .running,
            projectDir: "/tmp/project",
            projectName: "project",
            source: .cursor,
            occurredAt: now
        ))

        reconciler.reconcileIfNeeded()
        try? await Task.sleep(nanoseconds: 100_000_000)

        let session = store.sessions.first(where: { $0.id == sessionId })
        XCTAssertEqual(session?.status, .ended)
        XCTAssertEqual(session?.phase, .idle)
    }

    private func runningClaudeSession(lastEvent: TimeInterval, transcriptQuiet: TimeInterval) -> String {
        runningSources = [.claudeCode]
        let sessionId = "claude-\(UUID().uuidString)"
        let transcript = "/tmp/\(sessionId).jsonl"
        store.recordSessionEvent(AgentSessionEvent(
            sessionId: sessionId, kind: .running, projectName: "project", source: .claudeCode,
            transcriptPath: transcript, occurredAt: now.addingTimeInterval(-lastEvent)
        ))
        modificationDates[transcript] = now.addingTimeInterval(-transcriptQuiet)
        return sessionId
    }

    func testARunningSessionThatMissedItsStopTurnsIdle() async {
        let sessionId = runningClaudeSession(lastEvent: 900, transcriptQuiet: 900)
        reconciler.reconcileIfNeeded()
        try? await Task.sleep(nanoseconds: 100_000_000)
        let session = store.sessions.first(where: { $0.id == sessionId })
        XCTAssertEqual(session?.status, .active)
        XCTAssertEqual(session?.phase, .idle)
    }

    func testALongToolKeepsItsSessionRunning() async {
        // Quiet hooks, but the transcript moved recently: still working.
        let quietHooks = runningClaudeSession(lastEvent: 900, transcriptQuiet: 60)
        // Recent event: never second-guessed.
        let recent = runningClaudeSession(lastEvent: 30, transcriptQuiet: 900)
        reconciler.reconcileIfNeeded()
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(store.sessions.first(where: { $0.id == quietHooks })?.phase, .running)
        XCTAssertEqual(store.sessions.first(where: { $0.id == recent })?.phase, .running)
    }
}
