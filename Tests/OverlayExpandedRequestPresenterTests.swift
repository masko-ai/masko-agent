import AppKit
import SwiftUI
import XCTest
@testable import masko

@MainActor
final class OverlayExpandedRequestPresenterTests: XCTestCase {
    func testPresentCreatesConfiguredPanelAndDelegatesWindow() {
        let factory = ExpandedRequestPanelFactorySpy()
        let presenter = OverlayExpandedRequestPresenter(makePanel: factory.makePanel)
        var delegatedPanels: [NSPanel] = []
        let delegatePanel = NSPanel(contentRect: .zero, styleMask: [], backing: .buffered, defer: false)
        factory.nextNSPanel = delegatePanel

        presenter.present(
            content: AnyView(EmptyView()),
            visibleFrame: NSRect(x: 0, y: 0, width: 800, height: 600),
            delegateWindow: { delegatedPanels.append($0) }
        )

        let panel = factory.created[0]
        XCTAssertEqual(panel.frame, NSRect(x: 120, y: 75, width: 560, height: 450))
        XCTAssertTrue(panel.isMovableByWindowBackground)
        XCTAssertTrue(panel.appearance === NSAppearance.maskoOverlay)
        XCTAssertEqual(panel.contentSetCount, 1)
        XCTAssertEqual(panel.orderFrontCount, 0)
        XCTAssertTrue(presenter.isPresented)
        XCTAssertTrue(presenter.nsPanel === delegatePanel)
        XCTAssertEqual(delegatedPanels, [delegatePanel])
    }

    func testDismissClosesAndClearsPanel() {
        let factory = ExpandedRequestPanelFactorySpy()
        let presenter = OverlayExpandedRequestPresenter(makePanel: factory.makePanel)

        presenter.present(content: AnyView(EmptyView()), visibleFrame: .zero, delegateWindow: { _ in })
        presenter.dismiss()
        presenter.dismiss()

        XCTAssertEqual(factory.created[0].closeCount, 1)
        XCTAssertFalse(presenter.isPresented)
        XCTAssertNil(presenter.nsPanel)
    }

    func testPresentCapsExpandedFrameSize() {
        let factory = ExpandedRequestPanelFactorySpy()
        let presenter = OverlayExpandedRequestPresenter(makePanel: factory.makePanel)

        presenter.present(
            content: AnyView(EmptyView()),
            visibleFrame: NSRect(x: 100, y: 200, width: 2000, height: 1600),
            delegateWindow: { _ in }
        )

        XCTAssertEqual(factory.created[0].frame, NSRect(x: 700, y: 700, width: 800, height: 600))
    }

    func testVisibilityVerdictDoesNotEndPresentationLifecycle() {
        let factory = ExpandedRequestPanelFactorySpy()
        let presenter = OverlayExpandedRequestPresenter(makePanel: factory.makePanel)

        presenter.present(content: AnyView(EmptyView()), visibleFrame: .zero, delegateWindow: { _ in })
        presenter.setVisible(true)
        presenter.setVisible(true)
        presenter.setVisible(false)

        let panel = factory.created[0]
        XCTAssertEqual(panel.orderOutCount, 1)
        XCTAssertEqual(panel.orderFrontCount, 1)
        XCTAssertEqual(panel.closeCount, 0)
        XCTAssertTrue(presenter.isPresented)
    }
}

@MainActor
private final class ExpandedRequestPanelFactorySpy {
    var created: [ExpandedRequestPanelSpy] = []
    var nextNSPanel: NSPanel?

    func makePanel(_ frame: NSRect) -> any OverlayExpandedRequestPanelPresenting {
        let panel = ExpandedRequestPanelSpy(frame: frame, nsPanel: nextNSPanel)
        created.append(panel)
        nextNSPanel = nil
        return panel
    }
}

@MainActor
private final class ExpandedRequestPanelSpy: OverlayExpandedRequestPanelPresenting {
    var isMovableByWindowBackground = false
    var appearance: NSAppearance?
    let frame: NSRect
    let nsPanel: NSPanel?
    private(set) var contentSetCount = 0
    private(set) var orderFrontCount = 0
    private(set) var orderOutCount = 0
    private(set) var closeCount = 0

    init(frame: NSRect, nsPanel: NSPanel?) {
        self.frame = frame
        self.nsPanel = nsPanel
    }

    func setContent(_ content: AnyView) {
        contentSetCount += 1
    }

    func orderFrontRegardless() {
        orderFrontCount += 1
    }

    func orderOut(_ sender: Any?) {
        orderOutCount += 1
    }

    func close() {
        closeCount += 1
    }
}
