import XCTest
@testable import masko

/// The heartbeat calls masko.ai every minute only while a remote agent is
/// paired or a pairing code is out; otherwise once at launch and once a day.
final class HeartbeatScheduleTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func ping(_ secondsAgo: TimeInterval, succeeded: Bool = true) -> HeartbeatSchedule.Ping {
        HeartbeatSchedule.Ping(at: now.addingTimeInterval(-secondsAgo), succeeded: succeeded)
    }

    private func delay(paired: Int = 0, pairingFor remaining: TimeInterval? = nil, last: HeartbeatSchedule.Ping?) -> TimeInterval {
        HeartbeatSchedule.nextDelay(
            pairedAgents: paired,
            pairingUntil: remaining.map { now.addingTimeInterval($0) },
            lastPing: last,
            now: now
        )
    }

    func testTheFirstHeartbeatGoesAtLaunch() {
        XCTAssertEqual(delay(last: nil), 0)
        XCTAssertEqual(delay(paired: 2, last: nil), 0)
    }

    func testWithNoPairedAgentTheNextHeartbeatIsADayLater() {
        XCTAssertEqual(delay(last: ping(0)), 24 * 60 * 60)
        XCTAssertEqual(delay(last: ping(60 * 60)), 23 * 60 * 60)
        XCTAssertEqual(delay(last: ping(25 * 60 * 60)), 0)
    }

    func testAPairedAgentKeepsTheMinuteHeartbeat() {
        XCTAssertEqual(delay(paired: 1, last: ping(0)), 60)
        XCTAssertEqual(delay(paired: 1, last: ping(45)), 15)
        XCTAssertEqual(delay(paired: 3, last: ping(90)), 0)
    }

    func testAPairingCodeMakesTheNextHeartbeatDueAtOnceAndThenEveryMinute() {
        // The daily ping was hours ago: a fresh code makes it due now.
        XCTAssertEqual(delay(pairingFor: 10 * 60, last: ping(3 * 60 * 60)), 0)
        XCTAssertEqual(delay(pairingFor: 9 * 60, last: ping(0)), 60)
        XCTAssertTrue(HeartbeatSchedule.isActive(pairedAgents: 0, pairingUntil: now.addingTimeInterval(1), now: now))
    }

    func testAnExpiredCodeWithNothingPairedFallsBackToDaily() {
        XCTAssertEqual(delay(pairingFor: -1, last: ping(30)), 24 * 60 * 60 - 30)
        XCTAssertFalse(HeartbeatSchedule.isActive(pairedAgents: 0, pairingUntil: now.addingTimeInterval(-1), now: now))
        XCTAssertFalse(HeartbeatSchedule.isActive(pairedAgents: 0, pairingUntil: nil, now: now))
    }

    func testAFailedDailyPingIsRetriedLaterNotInALoop() {
        XCTAssertEqual(delay(last: ping(0, succeeded: false)), 15 * 60)
        XCTAssertEqual(delay(paired: 1, last: ping(0, succeeded: false)), 60)
    }

    func testTheIdleCadenceNeverGoesBelowOnceADay() {
        for secondsAgo in stride(from: 0.0, through: 24 * 60 * 60, by: 977) {
            let next = delay(last: ping(secondsAgo))
            XCTAssertEqual(secondsAgo + next, 24 * 60 * 60, accuracy: 0.001)
        }
    }
}
