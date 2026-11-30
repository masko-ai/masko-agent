import XCTest
@testable import masko

/// One install token per running Masko Agent: a token file copied to
/// another Mac or used by another build of the app is not reused there.
final class AgentInstallTokenTests: XCTestCase {
    private let token = "mai_" + String(repeating: "b", count: 43)

    func testTheOwnerOfTheFileGetsItsToken() {
        XCTAssertEqual(AgentInstallToken.token(fromFile: "\(token)\nowner-a\n", owner: "owner-a"), token)
    }

    func testAnotherMacOrAppDoesNotReuseTheToken() {
        XCTAssertNil(AgentInstallToken.token(fromFile: "\(token)\nowner-a\n", owner: "owner-b"))
    }

    func testAFileFromBeforeOwnersIsAdopted() {
        XCTAssertEqual(AgentInstallToken.token(fromFile: "\(token)\n", owner: "owner-a"), token)
    }

    func testAnythingElseIsNoToken() {
        XCTAssertNil(AgentInstallToken.token(fromFile: "not a token\nowner-a", owner: "owner-a"))
    }

    func testTheOwnerIsAHashThatStaysTheSame() {
        XCTAssertEqual(AgentInstallToken.owner.count, 64)
        XCTAssertEqual(AgentInstallToken.owner, AgentInstallToken.owner)
    }

    /// Several calls refused at once: a late refusal of the old token must not
    /// drop the new one an earlier call already got (each drop issued another
    /// install on masko.ai).
    func testALateRefusalOfTheOldTokenKeepsTheNewOne() async {
        let old = "mai_" + String(repeating: "o", count: 43)
        AgentInstallToken.useForTesting(token)
        defer { AgentInstallToken.useForTesting(nil) }
        AgentInstallToken.forget(old)
        let current = await AgentInstallToken.current()
        XCTAssertEqual(current, token)
    }

    func testRefusingTheCurrentTokenDropsIt() {
        AgentInstallToken.useForTesting(token)
        defer { AgentInstallToken.useForTesting(nil) }
        AgentInstallToken.forget(token)
        AgentInstallToken.forget(token)
        // Nothing cached and no file in the test home: dropped.
        XCTAssertFalse(FileManager.default.fileExists(atPath: AgentInstallToken.fileURL.path))
    }
}
