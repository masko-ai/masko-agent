import XCTest
@testable import masko

final class ConstantsEnvironmentTests: XCTestCase {
    func testDebugBaseURLDefaultsToLocalhost() {
        #if DEBUG
        XCTAssertEqual(Constants.resolvedMaskoBaseURL(environment: [:]), "http://localhost:3000")
        #endif
    }

    func testDebugBaseURLCanPointToProd() {
        #if DEBUG
        XCTAssertEqual(
            Constants.resolvedMaskoBaseURL(environment: ["MASKO_AGENT_BASE_URL": "https://masko.ai"]),
            "https://masko.ai"
        )
        #endif
    }

    func testDebugBaseURLRejectsInvalidOverride() {
        #if DEBUG
        XCTAssertEqual(
            Constants.resolvedMaskoBaseURL(environment: ["MASKO_AGENT_BASE_URL": "file:///tmp/masko"]),
            "http://localhost:3000"
        )
        #endif
    }

    func testDebugBaseURLTrimsTrailingSlash() {
        #if DEBUG
        XCTAssertEqual(
            Constants.resolvedMaskoBaseURL(environment: ["MASKO_AGENT_BASE_URL": "https://masko.ai/"]),
            "https://masko.ai"
        )
        #endif
    }
}
