import XCTest
@testable import masko

final class IDETerminalFocusTests: XCTestCase {
    func testCursorSessionsUseCursorBundleFallback() {
        XCTAssertEqual(
            IDETerminalFocus.fallbackBundleId(for: .cursor),
            IDETerminalFocus.cursorBundleId
        )
    }

    func testNonCursorSessionsDoNotInventBundleFallback() {
        XCTAssertNil(IDETerminalFocus.fallbackBundleId(for: .claudeCode))
        XCTAssertNil(IDETerminalFocus.fallbackBundleId(for: .codex))
    }
}
