import XCTest
@testable import masko

@MainActor
final class ControlSessionSurfaceTests: XCTestCase {
    func testActiveSessionsLeaveEndedSessionsOut() {
        let reader = SurfaceSessionReader()
        reader.sessions = [
            AgentSession(
                id: "active",
                projectDir: "/projects/active",
                projectName: "Active",
                status: .active,
                eventCount: 7,
                startedAt: Date(),
                lastEventAt: Date()
            ),
            AgentSession(
                id: "ended",
                projectDir: "/projects/ended",
                projectName: "Ended",
                status: .ended,
                eventCount: 3,
                startedAt: Date(),
                lastEventAt: Date()
            )
        ]
        let surface = ControlSessionSurface(sessionReader: reader)

        XCTAssertEqual(surface.activeSessions.map(\.id), ["active"])
    }

    func testActiveSessionSwitcherItemsExposeOnlySwitcherReadModel() {
        let reader = SurfaceSessionReader()
        let timestamp = Date(timeIntervalSince1970: 10)
        reader.sessions = [
            AgentSession(
                id: "with-name",
                projectDir: "/projects/name",
                projectName: "Named Project",
                status: .active,
                phase: .running,
                eventCount: 2,
                startedAt: Date(timeIntervalSince1970: 1),
                lastEventAt: timestamp
            ),
            AgentSession(
                id: "with-dir",
                projectDir: "/projects/dir-label",
                projectName: nil,
                status: .active,
                phase: .idle,
                eventCount: 1,
                startedAt: Date(timeIntervalSince1970: 2),
                lastEventAt: nil
            ),
        ]
        let surface = ControlSessionSurface(sessionReader: reader)

        XCTAssertEqual(surface.activeSessionSwitcherItems, [
            SessionSwitcherStore.Item(
                id: "with-name",
                projectLabel: "Named Project",
                phase: .running,
                startedAt: Date(timeIntervalSince1970: 1),
                lastEventAt: timestamp
            ),
            SessionSwitcherStore.Item(
                id: "with-dir",
                projectLabel: "dir-label",
                phase: .idle,
                startedAt: Date(timeIntervalSince1970: 2),
                lastEventAt: nil
            )
        ])
    }
}

@MainActor
private final class SurfaceSessionReader: ControlSessionReading {
    var sessions: [AgentSession] = []

    var activeSessions: [AgentSession] {
        sessions.filter { $0.status == .active }
    }

    var runningSessions: [AgentSession] {
        activeSessions.filter { $0.phase == .running }
    }

    var totalActiveSubagents: Int {
        activeSessions.reduce(0) { $0 + $1.activeSubagentCount }
    }

    var totalCompactCount: Int {
        activeSessions.filter { $0.phase == .compacting }.count
    }
}
