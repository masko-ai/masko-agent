import XCTest
@testable import masko

@MainActor
final class MascotPermissionInputCoordinatorTests: XCTestCase {
    func testReplaceHandlersRegistersPendingAndFocusHandlers() {
        let surface = PermissionInputSurfaceSpy()
        let coordinator = MascotPermissionInputCoordinator(surface: surface)
        var pendingCount = 0
        var focusCount = 0

        coordinator.replaceHandlers(
            onActiveRequestsChanged: { pendingCount += 1 },
            onRequestTextInputFocus: { focusCount += 1 }
        )

        surface.pendingHandlers.values.forEach { $0() }
        surface.focusHandlers.values.forEach { $0() }

        XCTAssertEqual(pendingCount, 1)
        XCTAssertEqual(focusCount, 1)
        XCTAssertEqual(surface.pendingHandlers.count, 1)
        XCTAssertEqual(surface.focusHandlers.count, 1)
    }

    func testReplaceHandlersRemovesPreviousHandlers() {
        let surface = PermissionInputSurfaceSpy()
        let coordinator = MascotPermissionInputCoordinator(surface: surface)

        coordinator.replaceHandlers(onActiveRequestsChanged: {}, onRequestTextInputFocus: {})
        let firstTokens = Set(surface.pendingHandlers.keys).union(surface.focusHandlers.keys)

        coordinator.replaceHandlers(onActiveRequestsChanged: {}, onRequestTextInputFocus: {})

        XCTAssertEqual(surface.removedTokens, firstTokens)
        XCTAssertEqual(surface.pendingHandlers.count, 1)
        XCTAssertEqual(surface.focusHandlers.count, 1)
    }

    func testRemoveHandlersClearsTokensAndIsIdempotent() {
        let surface = PermissionInputSurfaceSpy()
        let coordinator = MascotPermissionInputCoordinator(surface: surface)
        coordinator.replaceHandlers(onActiveRequestsChanged: {}, onRequestTextInputFocus: {})

        coordinator.removeHandlers()
        coordinator.removeHandlers()

        XCTAssertEqual(surface.pendingHandlers.count, 0)
        XCTAssertEqual(surface.focusHandlers.count, 0)
        XCTAssertEqual(surface.removedTokens.count, 2)
    }
}

@MainActor
private final class PermissionInputSurfaceSpy: MascotPermissionInputSurface {
    var pendingHandlers: [ControlInteractionLifecycleEvents.Token: () -> Void] = [:]
    var focusHandlers: [ControlInteractionLifecycleEvents.Token: () -> Void] = [:]
    var removedTokens: Set<ControlInteractionLifecycleEvents.Token> = []

    func onActiveRequestsChanged(_ handler: @escaping () -> Void) -> ControlInteractionLifecycleEvents.Token {
        let token = UUID()
        pendingHandlers[token] = handler
        return token
    }

    func onRequestTextInputFocus(_ handler: @escaping () -> Void) -> ControlInteractionLifecycleEvents.Token {
        let token = UUID()
        focusHandlers[token] = handler
        return token
    }

    func removeLifecycleHandler(_ token: ControlInteractionLifecycleEvents.Token) {
        pendingHandlers[token] = nil
        focusHandlers[token] = nil
        removedTokens.insert(token)
    }
}
