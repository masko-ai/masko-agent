import AppKit
import SwiftUI

/// How a mascot's speech bubble looks: the bubble of `say` and of a line
/// said while an animation plays. An agent sets it with the
/// `set_bubble_style` tool; it is kept per mascot on this Mac, so each
/// mascot keeps its own bubble. Question and permission cards keep
/// Masko's dark style: they ask for real answers and approvals.
struct SpeechBubbleStyle: Codable, Equatable, Sendable {
    enum Theme: String, Codable, CaseIterable, Sendable { case dark, light }
    enum Corners: String, Codable, CaseIterable, Sendable { case square, rounded, round, pill }
    enum Font: String, Codable, CaseIterable, Sendable { case standard, rounded, serif, mono }

    var theme: Theme = .dark
    /// Hex colours; nil keeps the theme's.
    var background: String?
    var text: String?
    var border: String?
    var borderWidth: Double?
    var corners: Corners = .rounded
    var tail = true
    var font: Font = .standard

    enum CodingKeys: String, CodingKey {
        case theme, background, text, border, corners, tail, font
        case borderWidth = "border_width"
    }

    static let masko = SpeechBubbleStyle()
    static let borderWidthRange: ClosedRange<Double> = 0...4
    /// Text below this contrast against its background is refused.
    static let minimumContrast = 3.0

    var backgroundColor: NSColor {
        background.flatMap(NSColor.init(hex:)) ?? (theme == .dark ? NSColor(hex: "#0b0b0b")! : .white)
    }

    var textColor: NSColor {
        text.flatMap(NSColor.init(hex:)) ?? (theme == .dark ? .white : NSColor(hex: "#1a1a1a")!)
    }

    var borderColor: NSColor {
        border.flatMap(NSColor.init(hex:))
            ?? (theme == .dark ? NSColor.white.withAlphaComponent(0.10) : NSColor.black.withAlphaComponent(0.12))
    }

    var resolvedBorderWidth: CGFloat {
        CGFloat(min(Self.borderWidthRange.upperBound, max(0, borderWidth ?? 1)))
    }

    /// Corner radius; `pill` is clamped to half the bubble's height by the shape.
    var cornerRadius: CGFloat {
        switch corners {
        case .square: 2
        case .rounded: Constants.cornerRadius
        case .round: 16
        case .pill: 999
        }
    }

    func swiftUIFont(size: CGFloat = 14) -> SwiftUI.Font {
        switch font {
        case .standard: MaskoType.label
        case .rounded: .system(size: size, weight: .semibold, design: .rounded)
        case .serif: .system(size: size, weight: .semibold, design: .serif)
        case .mono: .system(size: size - 1, weight: .medium, design: .monospaced)
        }
    }

    /// WCAG contrast ratio of the text against the background, 1 to 21.
    var contrast: Double {
        Self.contrast(textColor, backgroundColor)
    }

    static func contrast(_ a: NSColor, _ b: NSColor) -> Double {
        let la = luminance(a), lb = luminance(b)
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    private static func luminance(_ color: NSColor) -> Double {
        guard let rgb = color.usingColorSpace(.sRGB) else { return 0 }
        func channel(_ value: CGFloat) -> Double {
            let v = Double(value)
            return v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(rgb.redComponent) + 0.7152 * channel(rgb.greenComponent) + 0.0722 * channel(rgb.blueComponent)
    }

    /// The style an agent asked for: `arguments` change `base`. A failure
    /// names the wrong field. Pure.
    static func applying(_ arguments: [String: Any], to base: SpeechBubbleStyle) -> Result<SpeechBubbleStyle, StyleError> {
        var style = base
        if let raw = arguments["theme"] {
            guard let value = (raw as? String).flatMap({ Theme(rawValue: $0.lowercased()) }) else {
                return .failure(StyleError("theme is dark or light."))
            }
            style.theme = value
        }
        for (key, path) in [("background", \SpeechBubbleStyle.background), ("text", \.text), ("border", \.border)] {
            guard let raw = arguments[key] else { continue }
            guard let hex = raw as? String else { return .failure(StyleError("\(key) is a hex colour such as #F4E3C3.")) }
            if hex.isEmpty || hex.lowercased() == "default" {
                style[keyPath: path] = nil
            } else if NSColor(hex: hex) != nil {
                style[keyPath: path] = hex.hasPrefix("#") ? hex : "#" + hex
            } else {
                return .failure(StyleError("\(key) is a hex colour such as #F4E3C3."))
            }
        }
        if let raw = arguments["border_width"] {
            guard let width = (raw as? NSNumber)?.doubleValue, borderWidthRange.contains(width) else {
                return .failure(StyleError("border_width is 0 to 4."))
            }
            style.borderWidth = width
        }
        if let raw = arguments["corners"] {
            guard let value = (raw as? String).flatMap({ Corners(rawValue: $0.lowercased()) }) else {
                return .failure(StyleError("corners is square, rounded, round or pill."))
            }
            style.corners = value
        }
        if let raw = arguments["tail"] {
            guard let value = raw as? Bool else { return .failure(StyleError("tail is true or false.")) }
            style.tail = value
        }
        if let raw = arguments["font"] {
            guard let value = (raw as? String).flatMap({ Font(rawValue: $0.lowercased()) }) else {
                return .failure(StyleError("font is standard, rounded, serif or mono."))
            }
            style.font = value
        }
        guard style.contrast >= minimumContrast else {
            return .failure(StyleError(String(
                format: "The text would be hard to read: contrast %.1f against the background, at least %.0f needed. Pick a darker or lighter text colour.",
                style.contrast, minimumContrast
            )))
        }
        return .success(style)
    }

    struct StyleError: Error, Equatable {
        let message: String
        init(_ message: String) { self.message = message }
    }
}

/// The speech bubble style of each mascot on this Mac, and the one on the desk.
@Observable
@MainActor
final class SpeechBubbleStyleStore {
    static let shared = SpeechBubbleStyleStore()
    static let defaultsKey = "speechBubbleStyles"

    private(set) var styles: [String: SpeechBubbleStyle]
    /// The mascot on the desk; AppStore keeps it current.
    var activeMascotId: String?
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .app) {
        self.defaults = defaults
        styles = defaults.data(forKey: Self.defaultsKey)
            .flatMap { try? JSONDecoder().decode([String: SpeechBubbleStyle].self, from: $0) } ?? [:]
    }

    /// The bubble of the mascot on the desk.
    var current: SpeechBubbleStyle {
        activeMascotId.flatMap { styles[$0] } ?? .masko
    }

    func style(for mascotId: String) -> SpeechBubbleStyle {
        styles[mascotId] ?? .masko
    }

    /// Nil goes back to Masko's bubble.
    func set(_ style: SpeechBubbleStyle?, for mascotId: String) {
        styles[mascotId] = style == .masko ? nil : style
        if let data = try? JSONEncoder().encode(styles) {
            defaults.set(data, forKey: Self.defaultsKey)
        }
    }
}

extension NSColor {
    /// `#RGB`, `#RRGGBB` or `#RRGGBBAA`, with or without the `#`.
    convenience init?(hex: String) {
        var value = hex.trimmingCharacters(in: .whitespaces)
        if value.hasPrefix("#") { value.removeFirst() }
        if value.count == 3 { value = value.map { "\($0)\($0)" }.joined() }
        guard value.count == 6 || value.count == 8,
              value.allSatisfy(\.isHexDigit),
              let number = UInt64(value, radix: 16) else { return nil }
        let hasAlpha = value.count == 8
        let r = CGFloat((number >> (hasAlpha ? 24 : 16)) & 0xff) / 255
        let g = CGFloat((number >> (hasAlpha ? 16 : 8)) & 0xff) / 255
        let b = CGFloat((number >> (hasAlpha ? 8 : 0)) & 0xff) / 255
        let a = hasAlpha ? CGFloat(number & 0xff) / 255 : 1
        self.init(srgbRed: r, green: g, blue: b, alpha: a)
    }
}
