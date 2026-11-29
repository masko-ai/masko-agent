import AppKit

extension NSAppearance {
    /// The appearance every overlay panel wears. Dark is a role, not a
    /// theme: overlays are Canson dark through the `CansonCeremony` and
    /// `OverlayStyle` tokens, so the panel is pinned dark for white-on-Canson
    /// system colors to resolve. No overlay follows the system appearance.
    static let maskoOverlay = NSAppearance(named: .darkAqua)
}
