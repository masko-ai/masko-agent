import Foundation

/// Immutable shortcut bindings consumed by both AppKit and CGEvent input.
struct MaskoSurfaceShortcutConfiguration: Sendable {
    let cardShortcutsEnabled: Bool
    let shiftModifier: UInt64
    let digitModifiers: UInt64
    let focusKeyCode: Int64
    let focusModifiers: UInt64
    let confirmKeyCode: Int64
    let confirmModifiers: UInt64
    let dismissKeyCode: Int64
    let dismissModifiers: UInt64
    let expandKeyCode: Int64
    let expandModifiers: UInt64
    let collapseKeyCode: Int64
    let collapseModifiers: UInt64
}

/// Commands and keyboard mechanics declared by one rendered surface. The
/// mapper reads capabilities only; it never identifies the owning feature.
struct MaskoSurfaceShortcutPolicy: OptionSet, Equatable, Sendable {
    let rawValue: UInt32

    init(rawValue: UInt32) {
        self.rawValue = rawValue
    }

    static let next = Self(rawValue: 1 << 0)
    static let previous = Self(rawValue: 1 << 1)
    static let confirm = Self(rawValue: 1 << 2)
    static let exit = Self(rawValue: 1 << 3)
    static let select = Self(rawValue: 1 << 4)
    static let focus = Self(rawValue: 1 << 5)
    static let expand = Self(rawValue: 1 << 6)
    static let collapse = Self(rawValue: 1 << 7)

    static let unmodifiedNavigation = Self(rawValue: 1 << 8)
    static let unmodifiedConfirm = Self(rawValue: 1 << 9)
    static let unmodifiedExit = Self(rawValue: 1 << 10)
    static let confirmOnDoubleTap = Self(rawValue: 1 << 11)
    static let activationDelay = Self(rawValue: 1 << 12)
    static let configuredShortcuts = Self(rawValue: 1 << 13)
}

/// Converts one normalized key press into host surface meaning. Input-source
/// mechanics remain outside this type, so focused and global paths cannot drift.
enum MaskoSurfaceShortcutMapper {
    static func command(
        keyCode: Int64,
        modifiers: UInt64,
        policy: MaskoSurfaceShortcutPolicy,
        configuration: MaskoSurfaceShortcutConfiguration
    ) -> MaskoSurfaceCommand? {
        guard !policy.isEmpty else { return nil }
        if policy.contains(.unmodifiedNavigation),
           let navigation = navigationCommand(
               keyCode: keyCode,
               modifiers: modifiers,
               policy: policy,
               shiftModifier: configuration.shiftModifier
           ) {
            return navigation
        }
        if modifiers == 0 {
            if policy.contains([.confirm, .unmodifiedConfirm]), keyCode == 36 || keyCode == 76 {
                return .confirm
            }
            if policy.contains([.exit, .unmodifiedExit]), keyCode == 53 {
                return .exit
            }
        }
        guard policy.contains(.configuredShortcuts),
              configuration.cardShortcutsEnabled else { return nil }
        return configuredCommand(
            keyCode: keyCode,
            modifiers: modifiers,
            policy: policy,
            configuration: configuration
        )
    }

    private static func navigationCommand(
        keyCode: Int64,
        modifiers: UInt64,
        policy: MaskoSurfaceShortcutPolicy,
        shiftModifier: UInt64
    ) -> MaskoSurfaceCommand? {
        if policy.contains(.next), keyCode == 124 || keyCode == 125 { return .next }
        if policy.contains(.previous), keyCode == 123 || keyCode == 126 { return .previous }
        if keyCode == 48 {
            if modifiers & shiftModifier != 0, policy.contains(.previous) { return .previous }
            if modifiers & shiftModifier == 0, policy.contains(.next) { return .next }
        }
        return nil
    }

    private static func configuredCommand(
        keyCode: Int64,
        modifiers: UInt64,
        policy: MaskoSurfaceShortcutPolicy,
        configuration: MaskoSurfaceShortcutConfiguration
    ) -> MaskoSurfaceCommand? {
        if policy.contains(.select),
           modifiers == configuration.digitModifiers,
           let digit = digit(for: keyCode) {
            return .select(digit - 1)
        }
        if policy.contains(.focus),
           keyCode == configuration.focusKeyCode,
           modifiers == configuration.focusModifiers {
            return .focus
        }
        if policy.contains(.confirm),
           keyCode == configuration.confirmKeyCode,
           modifiers == configuration.confirmModifiers {
            return .confirm
        }
        if policy.contains(.exit),
           keyCode == configuration.dismissKeyCode,
           modifiers == configuration.dismissModifiers {
            return .exit
        }
        if policy.contains(.expand),
           keyCode == configuration.expandKeyCode,
           modifiers == configuration.expandModifiers {
            return .expand
        }
        if policy.contains(.collapse),
           keyCode == configuration.collapseKeyCode,
           modifiers == configuration.collapseModifiers {
            return .collapse
        }
        return nil
    }

    private static func digit(for keyCode: Int64) -> Int? {
        [
            18: 1, 19: 2, 20: 3, 21: 4, 23: 5,
            22: 6, 26: 7, 28: 8, 25: 9
        ][keyCode]
    }

}
