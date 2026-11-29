import AppKit
import Foundation

/// Text input wins over surface shortcuts inside a focused Masko panel.
enum MaskoSurfaceShortcutResolver {
    @MainActor
    static func shouldDeferToTextInput(
        event: NSEvent,
        firstResponder: NSResponder?
    ) -> Bool {
        let state = textInputState(firstResponder: firstResponder)
        if state.isComposing { return true }
        if state.isEditing, event.keyCode == 53 {
            // AppKit has no DOM-style `defaultPrevented` bit. Offer Escape to
            // the actual editor through the responder command path first; only
            // an editor that declines cancelOperation lets the surface resolve
            // its semantic exit.
            return firstResponder?.tryToPerform(
                #selector(NSResponder.cancelOperation(_:)),
                with: nil
            ) == true
        }
        // Return, arrows, numbers, and other bindings remain native editing input.
        return state.isEditing
    }

    @MainActor
    private static func textInputState(
        firstResponder: NSResponder?
    ) -> (isEditing: Bool, isComposing: Bool) {
        let textView = firstResponder as? NSTextView
        return (
            textView != nil || firstResponder is NSTextField || firstResponder is NSSearchField,
            textView?.hasMarkedText() ?? false
        )
    }
}
