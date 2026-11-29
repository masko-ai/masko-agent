import Foundation

/// Multicast lifecycle events for active interactions.
///
/// Store-backed interaction channels emit these when persisted/live state
/// changes. Control-facing surfaces subscribe here so AppStore, overlay, and
/// interaction coordination do not compete for single callback slots.
@MainActor
final class ControlInteractionLifecycleEvents {
    typealias Token = UUID

    private var resolvedHandlers: [Token: (InteractionResolution, ResolutionOutcome) -> Void] = [:]
    private var activeRequestsChangedHandlers: [Token: () -> Void] = [:]
    private var activeRequestCountChangedHandlers: [Token: () -> Void] = [:]
    private var visibleContentChangedHandlers: [Token: () -> Void] = [:]
    private var toastVisibilityChangedHandlers: [Token: () -> Void] = [:]
    private var requestTextInputFocusHandlers: [Token: () -> Void] = [:]

    @discardableResult
    func onResolved(_ handler: @escaping (InteractionResolution, ResolutionOutcome) -> Void) -> Token {
        let token = UUID()
        resolvedHandlers[token] = handler
        return token
    }

    @discardableResult
    func onActiveRequestsChanged(_ handler: @escaping () -> Void) -> Token {
        let token = UUID()
        activeRequestsChangedHandlers[token] = handler
        return token
    }

    @discardableResult
    func onActiveRequestCountChanged(_ handler: @escaping () -> Void) -> Token {
        let token = UUID()
        activeRequestCountChangedHandlers[token] = handler
        return token
    }

    @discardableResult
    func onVisibleContentChanged(_ handler: @escaping () -> Void) -> Token {
        let token = UUID()
        visibleContentChangedHandlers[token] = handler
        return token
    }

    @discardableResult
    func onToastVisibilityChanged(_ handler: @escaping () -> Void) -> Token {
        let token = UUID()
        toastVisibilityChangedHandlers[token] = handler
        return token
    }

    @discardableResult
    func onRequestTextInputFocus(_ handler: @escaping () -> Void) -> Token {
        let token = UUID()
        requestTextInputFocusHandlers[token] = handler
        return token
    }

    func remove(_ token: Token) {
        resolvedHandlers[token] = nil
        activeRequestsChangedHandlers[token] = nil
        activeRequestCountChangedHandlers[token] = nil
        visibleContentChangedHandlers[token] = nil
        toastVisibilityChangedHandlers[token] = nil
        requestTextInputFocusHandlers[token] = nil
    }

    func emitResolved(resolution: InteractionResolution, outcome: ResolutionOutcome) {
        for handler in resolvedHandlers.values {
            handler(resolution, outcome)
        }
    }

    func emitActiveRequestsChanged() {
        for handler in activeRequestsChangedHandlers.values {
            handler()
        }
    }

    func emitActiveRequestCountChanged() {
        for handler in activeRequestCountChangedHandlers.values {
            handler()
        }
    }

    func emitVisibleContentChanged() {
        for handler in visibleContentChangedHandlers.values {
            handler()
        }
    }

    func emitToastVisibilityChanged() {
        for handler in toastVisibilityChangedHandlers.values {
            handler()
        }
    }

    func emitRequestTextInputFocus() {
        for handler in requestTextInputFocusHandlers.values {
            handler()
        }
    }
}
