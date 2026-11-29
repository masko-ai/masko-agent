import XCTest
@testable import masko

@MainActor
final class TerminalFallbackTransportTests: XCTestCase {
    func testDecisionTriggersInjectedOpenTerminalHandler() async {
        var openCount = 0
        let transport = TerminalFallbackTransport(
            event: AgentEvent(hookEventName: "PermissionRequest"),
            openTerminalHandler: {
                openCount += 1
            }
        )

        transport.sendDecision(.allow)
        await Task.yield()
        await Task.yield()

        XCTAssertEqual(openCount, 1)
    }

    func testUpdatedInputTriggersInjectedOpenTerminalHandler() async {
        var openCount = 0
        let transport = TerminalFallbackTransport(
            event: AgentEvent(hookEventName: "PermissionRequest"),
            openTerminalHandler: {
                openCount += 1
            }
        )

        transport.sendAllowWithUpdatedInput(["command": "npm test"])
        await Task.yield()
        await Task.yield()

        XCTAssertEqual(openCount, 1)
    }

    func testTransportExpiresAfterFallbackLifetime() {
        var current = Date()
        let transport = TerminalFallbackTransport(
            event: AgentEvent(hookEventName: "PermissionRequest"),
            maxLifetime: 10,
            now: { current }
        )

        XCTAssertTrue(transport.isAlive)

        current = current.addingTimeInterval(11)

        XCTAssertFalse(transport.isAlive)
    }
}
