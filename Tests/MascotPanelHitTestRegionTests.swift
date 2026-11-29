import AppKit
import XCTest
@testable import masko

@MainActor
final class MascotPanelHitTestRegionTests: XCTestCase {
    func testInvalidRegionFallsBackToFullPanel() {
        let region = MascotPanelHitTestRegion(
            insets: NormalizedMaskInsets(top: 30.0 / 160, bottom: 20.0 / 160, left: 10.0 / 160, right: 40.0 / 160),
            isValid: false
        )
        let size = CGSize(width: 160, height: 160)

        XCTAssertTrue(region.contains(CGPoint(x: 0, y: 0), in: size))
        XCTAssertTrue(region.contains(CGPoint(x: 159, y: 159), in: size))
    }

    func testValidRegionUsesVisibleBoundingRectangle() {
        let region = MascotPanelHitTestRegion(
            insets: NormalizedMaskInsets(top: 30.0 / 160, bottom: 20.0 / 160, left: 10.0 / 160, right: 40.0 / 160),
            isValid: true
        )
        let size = CGSize(width: 160, height: 160)

        XCTAssertFalse(region.contains(CGPoint(x: 9, y: 80), in: size))
        XCTAssertFalse(region.contains(CGPoint(x: 121, y: 80), in: size))
        XCTAssertFalse(region.contains(CGPoint(x: 80, y: 19), in: size))
        XCTAssertFalse(region.contains(CGPoint(x: 80, y: 131), in: size))
        XCTAssertTrue(region.contains(CGPoint(x: 10, y: 20), in: size))
        XCTAssertTrue(region.contains(CGPoint(x: 120, y: 130), in: size))
        XCTAssertTrue(region.contains(CGPoint(x: 80, y: 80), in: size))
    }

    func testRegionScalesWithPanelSize() {
        // The same fractions must produce a correct region at every panel
        // size: pixel insets frozen at one size are how the clickable area
        // once collapsed to ~8% of the panel after a resize.
        let region = MascotPanelHitTestRegion(
            insets: NormalizedMaskInsets(top: 0.1, bottom: 0.1, left: 0.25, right: 0.25),
            isValid: true
        )

        let small = CGSize(width: 200, height: 200)
        XCTAssertFalse(region.contains(CGPoint(x: 49, y: 100), in: small))
        XCTAssertTrue(region.contains(CGPoint(x: 100, y: 100), in: small))

        let large = CGSize(width: 500, height: 500)
        XCTAssertFalse(region.contains(CGPoint(x: 124, y: 250), in: large))
        XCTAssertTrue(region.contains(CGPoint(x: 250, y: 250), in: large))
    }

    func testSliverRegionIsTreatedAsInvalid() {
        // A mask leaving only a sliver interactive falls back to the fully
        // clickable panel instead of an invisible strip the user can't find.
        // (Width fraction here is ~11.5% - the June resize-desync incident.)
        let region = MascotPanelHitTestRegion(
            insets: NormalizedMaskInsets(top: 0.15, bottom: 0.175, left: 0.675, right: 0.21),
            isValid: true
        )

        XCTAssertFalse(region.isValid)
        XCTAssertTrue(region.contains(CGPoint(x: 5, y: 5), in: CGSize(width: 200, height: 200)))
    }

    func testSlimButTallMascotMaskStaysValid() {
        // A legitimately slim mascot (20% wide, 70% tall) must keep its real
        // mask: the sliver floor is per-dimension, not per-area.
        let region = MascotPanelHitTestRegion(
            insets: NormalizedMaskInsets(top: 0.15, bottom: 0.15, left: 0.4, right: 0.4),
            isValid: true
        )

        XCTAssertTrue(region.isValid)
        XCTAssertFalse(region.contains(CGPoint(x: 10, y: 100), in: CGSize(width: 200, height: 200)))
        XCTAssertTrue(region.contains(CGPoint(x: 100, y: 100), in: CGSize(width: 200, height: 200)))
    }

    func testDegenerateValidRegionFallsBackToFullPanel() {
        let region = MascotPanelHitTestRegion(
            insets: NormalizedMaskInsets(top: 80.0 / 160, bottom: 90.0 / 160, left: 10.0 / 160, right: 10.0 / 160),
            isValid: true
        )

        XCTAssertTrue(region.contains(CGPoint(x: 5, y: 5), in: CGSize(width: 160, height: 160)))
    }

    func testOverlayPanelUsesMascotHitTestRegionWhenInstalled() {
        let panel = OverlayPanel(contentRect: NSRect(x: 0, y: 0, width: 160, height: 160))
        defer { panel.close() }

        panel.updateMascotHitTestRegion(
            MascotPanelHitTestRegion(
                insets: NormalizedMaskInsets(top: 30.0 / 160, bottom: 20.0 / 160, left: 10.0 / 160, right: 40.0 / 160),
                isValid: true
            )
        )

        XCTAssertFalse(panel.containsInteractiveMascotPoint(CGPoint(x: 9, y: 80)))
        XCTAssertTrue(panel.containsInteractiveMascotPoint(CGPoint(x: 80, y: 80)))
    }

    func testDynamicPoseMaskDoesNotMutateStablePlacementAnchor() {
        let panel = OverlayPanel(contentRect: NSRect(x: 100, y: 200, width: 200, height: 200))
        defer { panel.close() }
        var placementChangeCount = 0
        panel.onMascotPlacementFrameChanged = { placementChangeCount += 1 }
        let anchor = MascotPanelHitTestRegion(
            insets: NormalizedMaskInsets(top: 0.25, bottom: 0.10, left: 0.20, right: 0.10),
            isValid: true
        )
        panel.updateMascotPlacementAnchor(anchor)
        let stableFrame = panel.mascotPlacementScreenFrame

        panel.updateMascotHitTestRegion(MascotPanelHitTestRegion(
            insets: NormalizedMaskInsets(top: 0.05, bottom: 0.30, left: 0.05, right: 0.35),
            isValid: true
        ))

        XCTAssertEqual(panel.mascotPlacementScreenFrame, stableFrame)
        XCTAssertEqual(placementChangeCount, 1)
        XCTAssertFalse(panel.containsInteractiveMascotPoint(NSPoint(x: 160, y: 100)))
    }

    func testLateMaskFromReplacedRuntimeIsIgnored() {
        let panel = OverlayPanel(contentRect: NSRect(x: 0, y: 0, width: 200, height: 200))
        defer { panel.close() }
        let oldRuntime = UUID()
        let currentRuntime = UUID()
        panel.beginMascotRuntime(oldRuntime)
        panel.beginMascotRuntime(currentRuntime)
        panel.updateMascotPlacementAnchor(
            MascotPanelHitTestRegion(
                insets: NormalizedMaskInsets(top: 0.10, bottom: 0.10, left: 0.10, right: 0.10),
                isValid: true
            ),
            runtimeID: currentRuntime
        )
        let currentFrame = panel.mascotPlacementScreenFrame

        panel.updateMascotPlacementAnchor(
            MascotPanelHitTestRegion(
                insets: NormalizedMaskInsets(top: 0.40, bottom: 0.10, left: 0.30, right: 0.10),
                isValid: true
            ),
            runtimeID: oldRuntime
        )

        XCTAssertEqual(panel.mascotPlacementScreenFrame, currentFrame)
    }

    func testOverlayPanelStartsMascotDragOnTheMascot() throws {
        let panel = OverlayPanel(contentRect: NSRect(x: 0, y: 0, width: 160, height: 160))
        panel.contentView = NSView(frame: NSRect(origin: .zero, size: panel.frame.size))
        panel.orderFrontRegardless()
        defer { panel.close() }

        var dragBeganCount = 0
        var dragEndedCount = 0
        panel.onDragBegan = { dragBeganCount += 1 }
        panel.onDragEnded = { _ in dragEndedCount += 1 }

        panel.sendEvent(try mouseEvent(.leftMouseDown, at: NSPoint(x: 80, y: 80), panel: panel))
        panel.sendEvent(try mouseEvent(.leftMouseUp, at: NSPoint(x: 80, y: 80), panel: panel))

        XCTAssertEqual(dragBeganCount, 1)
        XCTAssertEqual(dragEndedCount, 1)
    }

    private func mouseEvent(
        _ type: NSEvent.EventType,
        at location: NSPoint,
        panel: OverlayPanel
    ) throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(
            with: type,
            location: location,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: panel.windowNumber,
            context: nil,
            eventNumber: 1,
            clickCount: 1,
            pressure: type == .leftMouseDown ? 1 : 0
        ))
    }
}
