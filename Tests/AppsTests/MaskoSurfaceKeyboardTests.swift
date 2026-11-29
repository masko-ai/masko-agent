import XCTest
@testable import masko

/// Text input keeps its keys first inside a focused Masko panel; the rest
/// become surface commands.
@MainActor
final class MaskoSurfaceKeyboardTests: XCTestCase {
    func testNativeTextEditingDefersEscapeToTheFocusedEditor() throws {
        let event = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: "\u{1b}",
            charactersIgnoringModifiers: "\u{1b}",
            isARepeat: false,
            keyCode: 53
        ))

        let editor = EscapeHandlingTextView()
        XCTAssertTrue(MaskoSurfaceShortcutResolver.shouldDeferToTextInput(
            event: event,
            firstResponder: editor
        ))
        XCTAssertTrue(editor.didCancel)
    }

    func testFocusedHostTextInputKeepsConfiguredConfirmShortcut() throws {
        // Bindings are read from defaults once, when the manager is built.
        // Tests run against a PID-scoped defaults suite (see UserDefaults.app).
        UserDefaults.app.set(36, forKey: "confirm_keyCode")
        UserDefaults.app.set(Int(CGEventFlags.maskControl.rawValue), forKey: "confirm_modifiers")
        defer {
            UserDefaults.app.removeObject(forKey: "confirm_keyCode")
            UserDefaults.app.removeObject(forKey: "confirm_modifiers")
        }
        let hotkeys = GlobalHotkeyManager()
        hotkeys.setSurfaceCommandRoute(MaskoSurfaceCommandRoute(
            surfaceID: ControlInteractionSurface.interactionSurfaceDefinition.id,
            keyboardPolicy: ControlInteractionSurface.interactionSurfaceDefinition.keyboardPolicy,
            shortcutScope: ControlInteractionSurface.interactionSurfaceDefinition.shortcutScope,
            shortcutPolicy: ControlInteractionSurface.interactionSurfaceDefinition.shortcuts
        ))
        var commands: [MaskoSurfaceCommand] = []
        hotkeys.onSurfaceCommand = { commands.append($0) }
        let event = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [.control],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: "\r",
            charactersIgnoringModifiers: "\r",
            isARepeat: false,
            keyCode: 36
        ))

        XCTAssertFalse(hotkeys.handleLocalKeyDown(event, firstResponder: NSTextView()))
        XCTAssertTrue(commands.isEmpty)
        XCTAssertTrue(hotkeys.handleLocalKeyDown(event, firstResponder: nil))
        XCTAssertEqual(commands, [.confirm])
    }
}

private final class EscapeHandlingTextView: NSTextView {
    private(set) var didCancel = false

    override func cancelOperation(_ sender: Any?) {
        didCancel = true
    }
}
