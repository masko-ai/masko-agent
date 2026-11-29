import CoreText
import Foundation

/// Registers the bundled Bricolage Grotesque instances for this process.
/// `AppDelegate` calls it at launch, before the overlay and the menu bar
/// draw any text.
enum BundledFonts {
    static let bricolageInstances = [
        "BricolageGrotesque-Regular", "BricolageGrotesque-Medium",
        "BricolageGrotesque-SemiBold", "BricolageGrotesque-Bold",
        "BricolageGrotesque-ExtraBold"
    ]

    /// Performance: five font file registrations, once per process.
    static func registerBundledFonts() {
        _ = registration
    }

    private static let registration: Void = {
        for name in bricolageInstances {
            if let url = Bundle.module.url(forResource: name, withExtension: "ttf", subdirectory: "Fonts") {
                CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
                continue
            }
            if let url = Bundle.main.url(forResource: name, withExtension: "ttf", subdirectory: "Fonts") {
                CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
            }
        }
    }()
}
