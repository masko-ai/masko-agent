import XCTest
@testable import masko

final class ControlSourceTests: XCTestCase {
    func testPreservesArbitrarySourceId() {
        let source = ControlSource("com.acme.calendar")

        XCTAssertEqual(source.rawId, "com.acme.calendar")
        XCTAssertEqual(source.legacyAgentSource, .unknown)
        XCTAssertFalse(source.isCodexAgent)
    }

    func testMapsKnownAgentSourceForLegacyModels() {
        let source = ControlSource("codex-cli")

        XCTAssertEqual(source.rawId, "codex-cli")
        XCTAssertEqual(source.legacyAgentSource, .codex)
        XCTAssertTrue(source.isCodexAgent)
    }

    func testUsesFallbackForMissingSource() {
        let source = ControlSource("  ", fallback: "internal")

        XCTAssertEqual(source.rawId, "internal")
        XCTAssertEqual(source.legacyAgentSource, .unknown)
    }
}
