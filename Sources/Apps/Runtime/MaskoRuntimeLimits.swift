import Foundation

/// Shared vocabulary and identifier rules for requests that reach the app
/// runtime from outside, such as the local HTTP routes.
enum MaskoRuntimeLimits {
    /// Behavior families an app may request. Host
    /// reflexes (pointer hover, held contact, held shake, falling) are left
    /// out on purpose. `interact` is a legacy name that resolves to attention.
    static let behaviorFamilies: [String] = [
        "rest", "attention", "working", "focus", "celebrate", "error", "waiting", "interact", "ambient", "rhythm"
    ]

    static let maxIdentifierLength = 64
    private static let identifierPattern = "^[a-zA-Z0-9._:-]+$"
    // Reserved so outside callers cannot pose as host-owned ids.
    private static let identifierForbiddenPrefix = "__masko"

    /// Whether `value` is a safe app or input identifier: short, plain
    /// characters, and outside the host's reserved namespace.
    static func isValidSharedIdentifier(
        _ value: String,
        maxLength: Int = maxIdentifierLength
    ) -> Bool {
        !value.isEmpty
            && value.count <= maxLength
            && !value.hasPrefix(identifierForbiddenPrefix)
            && value.range(of: identifierPattern, options: .regularExpression) != nil
    }
}
