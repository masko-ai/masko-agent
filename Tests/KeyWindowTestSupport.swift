import AppKit
import XCTest
@testable import masko

extension XCTestCase {
    /// AppKit only gives key status to windows of an app that can become
    /// active. A test process started from a shell with no GUI app around
    /// it (an agent shell, a CI runner) never holds a key window, so tests
    /// that assert key status probe once and skip there instead of failing
    /// for a reason outside the code under test.
    @MainActor
    func skipUnlessKeyWindowsWork() throws {
        let probe = OverlayPanel(contentRect: NSRect(x: 0, y: 0, width: 10, height: 10))
        probe.allowsKeyboardFocus = true
        defer { probe.close() }
        probe.makeKeyAndOrderFront(nil)
        try XCTSkipUnless(
            probe.isKeyWindow,
            "This test process cannot hold a key window (no active GUI app)"
        )
    }
}
