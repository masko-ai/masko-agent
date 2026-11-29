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
}
