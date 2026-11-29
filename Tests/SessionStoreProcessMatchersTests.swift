import XCTest
@testable import masko

final class SessionStoreProcessMatchersTests: XCTestCase {
    func testAssistantProcessMatchersCoverClaudeAndCodexVariants() {
        let matchers = AgentSessionReconciliationPolicy.defaults.flatMap(\.processMatchers)

        XCTAssertTrue(matchers.contains { $0 == ["-x", "claude"] })
        XCTAssertTrue(matchers.contains { $0 == ["-x", "codex"] })
        XCTAssertTrue(matchers.contains { $0 == ["-x", "Codex"] })
        XCTAssertTrue(matchers.contains { $0 == ["-f", "codex_cli_rs"] })
        XCTAssertTrue(matchers.contains { $0 == ["-f", "Codex.app"] })
        XCTAssertTrue(matchers.contains { $0 == ["-f", "Codex Desktop"] })
        XCTAssertTrue(matchers.contains { $0 == ["-x", "Cursor"] })
    }
}
