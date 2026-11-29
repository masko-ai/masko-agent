import AppKit
import XCTest
@testable import masko

@MainActor
final class OverlayPanelGrabPresentationTests: XCTestCase {
    func testGrabResizesPlayerAroundPointerAndRestoresLogicalFrameAfterDrag() {
        let panel = OverlayPanel(contentRect: NSRect(x: 100, y: 200, width: 150, height: 150))
        let grabPoint = NSPoint(x: 145, y: 290)

        panel.setGrabPresentationActive(true, cursorScreenPoint: grabPoint)

        XCTAssertEqual(panel.frame.width, 162, accuracy: 0.0001)
        XCTAssertEqual(panel.frame.height, 162, accuracy: 0.0001)
        XCTAssertEqual(panel.frame.minX, 96.4, accuracy: 1)
        XCTAssertEqual(panel.frame.minY, 192.8, accuracy: 1)

        panel.setFrameOrigin(NSPoint(x: panel.frame.minX + 80, y: panel.frame.minY + 30))
        panel.setGrabPresentationActive(
            false,
            cursorScreenPoint: NSPoint(x: grabPoint.x + 80, y: grabPoint.y + 30)
        )

        XCTAssertEqual(panel.frame, NSRect(x: 180, y: 230, width: 150, height: 150))
    }

    func testGrabResizeDoesNotMoveAttachedSurfacePanels() {
        let panel = OverlayPanel(contentRect: NSRect(x: 100, y: 200, width: 150, height: 150))
        let child = OverlayPanel(contentRect: NSRect(x: 280, y: 260, width: 100, height: 100))
        panel.addChildWindow(child, ordered: .above)
        let originalChildFrame = child.frame

        panel.setGrabPresentationActive(true, cursorScreenPoint: NSPoint(x: 175, y: 275))

        XCTAssertEqual(child.frame, originalChildFrame)
    }
}
