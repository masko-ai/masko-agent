import XCTest
@testable import masko

/// The sessions open in Masko for Mac when it hands the Mac over stay listed
/// in Masko Agent (`SessionStore.adoptOpenSessions`).
@MainActor
final class OpenSessionsCarryTests: XCTestCase {
    private func session(_ id: String, status: AgentSession.Status = .active, phase: AgentSession.Phase = .idle,
                         lastEventAt: Date = Date()) -> AgentSession {
        AgentSession(
            id: id, projectDir: "/tmp/\(id)", projectName: id, status: status, phase: phase,
            eventCount: 5, startedAt: lastEventAt.addingTimeInterval(-600), lastEventAt: lastEventAt,
            activeSubagentCount: phase == .running ? 2 : 0, terminalPid: 940
        )
    }

    func testOpenSessionsAreListedIdle() {
        let store = SessionStore()
        let before = store.activeSessions.count

        let added = store.adoptOpenSessions([
            session("carry-\(UUID())", phase: .running),
            session("carry-\(UUID())"),
            session("carry-\(UUID())", status: .ended),
        ])

        XCTAssertEqual(added, 2, "an ended session is not open")
        XCTAssertEqual(store.activeSessions.count, before + 2)
        let carried = store.activeSessions.prefix(2)
        XCTAssertTrue(carried.allSatisfy { $0.phase == .idle && $0.activeSubagentCount == 0 },
                      "no turn is known to run: they come in idle, as after a restart")
        XCTAssertTrue(carried.allSatisfy { $0.terminalPid == 940 }, "the terminal to jump to is kept")
        store.endSessions(ids: Set(carried.map(\.id)))
    }

    func testASessionAlreadyKnownIsNotAddedTwice() {
        let store = SessionStore()
        let open = session("carry-\(UUID())")

        XCTAssertEqual(store.adoptOpenSessions([open, open]), 1)
        XCTAssertEqual(store.adoptOpenSessions([open]), 0)
        store.endSessions(ids: [open.id])
    }

    func testACarriedSessionLongSilentIsEndedLikeAnyOther() {
        let store = SessionStore()
        let now = Date()
        let fresh = session("carry-\(UUID())", lastEventAt: now.addingTimeInterval(-60))
        let stale = session("carry-\(UUID())", lastEventAt: now.addingTimeInterval(-3 * 3600))
        store.adoptOpenSessions([fresh, stale])
        let reconciler = AgentSessionReconciler(
            sessionStore: store,
            processStatusProvider: { _, _ in true },
            modificationDateProvider: { _ in nil },
            dateProvider: { now }
        )

        reconciler.reconcileIfNeeded()
        let done = expectation(description: "reconciled")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { done.fulfill() }
        wait(for: [done], timeout: 3)

        let active = Set(store.activeSessions.map(\.id))
        XCTAssertTrue(active.contains(fresh.id))
        XCTAssertFalse(active.contains(stale.id), "silent for hours: ended by the usual rule")
        store.endSessions(ids: [fresh.id])
    }
}
