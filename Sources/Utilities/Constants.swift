import SwiftUI
import AppKit

enum Constants {
    private static let serverPortKey = "serverPort"
    private static let maskoBaseURLOverrideKey = "MASKO_AGENT_BASE_URL"

    // Web links (opened in browser)
    #if DEBUG
    static var maskoBaseURL: String {
        resolvedMaskoBaseURL(environment: ProcessInfo.processInfo.environment)
    }
    #else
    static let maskoBaseURL = "https://masko.ai"
    #endif

    /// Where public releases are read, in every build. A public release is
    /// the same for everyone and the mascots made with mcp.masko.ai (Ko
    /// first) are released in production, so a dev build that talks to a
    /// local server still reads them from masko.ai. Nothing private is sent.
    static let publicReleaseBaseURL = "https://masko.ai"

    /// Where Masko Agent gets its install token and downloads mascots with it
    /// (`/api/agent/...`). masko.ai in every build, so the dev app keeps
    /// playing the production mascots; `MASKO_AGENT_BASE_URL` points a dev
    /// build at a local server to test those routes.
    #if DEBUG
    static var agentServiceBaseURL: String {
        let override = ProcessInfo.processInfo.environment[maskoBaseURLOverrideKey]?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let override, !override.isEmpty, let url = URL(string: override),
              ["http", "https"].contains(url.scheme?.lowercased()) else { return publicReleaseBaseURL }
        return override.hasSuffix("/") ? String(override.dropLast()) : override
    }
    #else
    static let agentServiceBaseURL = "https://masko.ai"
    #endif

    // Not `masko` / `masko-dev`: those open Masko for Mac.
    static let releaseURLScheme = "masko-agent"
    static let developmentURLScheme = "masko-agent-dev"
    /// Both schemes this app registers and accepts.
    static let acceptedURLSchemes: Set<String> = [releaseURLScheme, developmentURLScheme]

    #if DEBUG
    static let maskoURLScheme = developmentURLScheme
    #else
    static let maskoURLScheme = releaseURLScheme
    #endif

    // PostHog (public, write-only ingestion key). Project 397954, the SAME
    // project the masko.ai web app captures to, so desktop and web events
    // share one person graph. Desktop events from builds before v0.27.2
    // went to the legacy project 277532.
    static let posthogApiKey = "phc_mKJawpfhVqLZQZuUBMayXwYEgN6Wzr52H7RRbjTyuDM2"
    static let posthogHost = "https://us.i.posthog.com"

    #if DEBUG
    static let defaultDebugMaskoBaseURL = "http://localhost:3000"

    static func resolvedMaskoBaseURL(environment: [String: String]) -> String {
        guard let override = environment[maskoBaseURLOverrideKey]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !override.isEmpty,
              let url = URL(string: override),
              ["http", "https"].contains(url.scheme?.lowercased()) else {
            return defaultDebugMaskoBaseURL
        }
        return override.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }
    #endif

    // Local hook server. Masko for Mac starts at 45832 and moves up to the
    // next free port (at most 10), so Masko Agent starts a thousand ports
    // higher and the two ranges never meet. The port actually used is
    // written to `~/.masko-agent/port`; hooks and plugins read it there.
    static let defaultServerPort: UInt16 = 46832
    static var serverPort: UInt16 {
        let stored = UserDefaults.app.integer(forKey: serverPortKey)
        return stored > 0 ? UInt16(clamping: stored) : defaultServerPort
    }
    static func setServerPort(_ port: UInt16) {
        UserDefaults.app.set(Int(port), forKey: serverPortKey)
    }

    // MARK: - Masko Brand Tokens
    //
    // Source of truth: masko-core/styles/main.css (@theme) and
    // masko-core/documentation/brand/README.md.
    //
    // DARK IS A ROLE, NOT A THEME. Masko has no window: every surface is
    // an overlay next to the mascot (toasts, permission and question cards,
    // speech bubble, stats pill, quick actions, session switcher) and wears
    // Canson dark (#0b0b0b) through the `CansonCeremony` group below and the
    // `OverlayStyle` table. Overlay panels pin `.darkAqua` via
    // `NSAppearance.maskoOverlay`, never the user's system appearance. Overlays carry
    // NO drop shadows.
    //
    // Token map (web CSS var -> desktop token):
    //   --color-masko-text      #1a1a1a -> textPrimary (Sumi)
    //   --color-masko-primary   #f95d02 -> orangePrimary (Daidai)
    //   primary hover (Shu)     #ec3023 -> orangeHover
    //   chunky button shadow    #b74308 -> orangeShadow
    //   --color-masko-beni      #c2362a -> destructiveRed
    //
    // USAGE GUIDE:
    //   Text:                textPrimary
    //   Brand (fixed):       orangePrimary, orangeHover, orangeShadow, destructiveRed
    //   Status:              successGreen, warningYellow, infoTeal
    //   Ceremony (dark):     CansonCeremony.*, every overlay
    //   Motion:              Motion.*: durations, curves, Reduce Motion gate
    //
    // When adding a new view, NEVER use Color.white, Color(red:...), or
    // hardcoded hex. Always pick from the tokens above.

    private static func rgb(_ hex: UInt32, _ alpha: Double = 1) -> Color {
        Color(
            .sRGB,
            red: Double((hex >> 16) & 0xff) / 255,
            green: Double((hex >> 8) & 0xff) / 255,
            blue: Double(hex & 0xff) / 255,
            opacity: alpha
        )
    }

    // MARK: - Brand Colors (fixed)

    static let orangePrimary = rgb(0xf95d02)      // Daidai — the only accent
    static let orangeHover = rgb(0xec3023)        // Shu — hover deepens, never lightens
    static let orangeShadow = rgb(0xb74308)       // chunky button press shadow
    static let maskoPink = rgb(0xc94b8c)          // the mascot's own voice: breaks, second phases, asides
    static let destructiveRed = rgb(0xc2362a)     // Beni

    // MARK: - Status Colors

    static let successGreen = rgb(0x62c83e)       // Wakakusa — dots, fills
    static let warningYellow = rgb(0xffb01f)      // Yamabuki — dots, fills
    static let infoTeal = rgb(0x0fb5b5)           // Asagi

    // MARK: - Text

    static let textPrimary = rgb(0x1a1a1a)        // Sumi — headings, labels, primary content

    // MARK: - Typography
    //
    // One typeface everywhere: Bricolage Grotesque (brand rule).
    // PostScript instance names are used directly because SwiftUI's
    // `.custom(_:).weight()` does not reliably select weights on
    // registered font families.

    private static func bricolage(_ weight: Font.Weight) -> String {
        switch weight {
        case .heavy, .black: "BricolageGrotesque-ExtraBold"
        case .bold: "BricolageGrotesque-Bold"
        case .semibold: "BricolageGrotesque-SemiBold"
        case .medium: "BricolageGrotesque-Medium"
        default: "BricolageGrotesque-Regular"
        }
    }

    /// Headings, buttons, display text — Bricolage Grotesque 600–700.
    static func heading(size: CGFloat, weight: Font.Weight = .semibold) -> Font {
        .custom(bricolage(weight), size: size)
    }

    /// Body text, labels, metadata — Bricolage Grotesque 400–500.
    static func body(size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .custom(bricolage(weight), size: size)
    }

    /// +0.15em letter-spacing in points for a given font size.
    static func eyebrowTracking(for size: CGFloat = 13) -> CGFloat { size * 0.15 }

    /// Negative display tracking (-0.025em…-0.04em) in points for heading sizes.
    static func headingTracking(for size: CGFloat) -> CGFloat {
        size >= 32 ? size * -0.035 : size * -0.02
    }

    // MARK: - Layout

    static let cornerRadius: CGFloat = 8              // cards, panels, surfaces
    static let cornerRadiusSmall: CGFloat = 4         // buttons, inputs, keycaps
    static let cornerRadiusHeroButton: CGFloat = 12   // chunky hero CTAs only
    static let cornerRadiusMarketplaceCard: CGFloat = 16 // character cards (web CharacterCard: rounded-[16px]); section cards stay 8
}

// MARK: - Canson Ceremony Tokens
//
// The deliberate dark surface worn by every desktop overlay (toasts,
// permission/question cards, speech bubble, stats pill, quick actions,
// session switcher). Panels using this group force `.darkAqua` via
// `NSAppearance.maskoOverlay`, never the system appearance.
enum CansonCeremony {
    static let panel = Color(.sRGB, red: 11/255, green: 11/255, blue: 11/255, opacity: 1)      // #0b0b0b Canson
    static let border = Color.white.opacity(0.10)
    static let textPrimary = Color.white
    static let textMuted = Color.white.opacity(0.72)
    static let textFinePrint = Color.white.opacity(0.45)
    static let accent = Constants.orangePrimary       // Daidai reads identically on Canson
}

// MARK: - Semantic Visual Roles
//
// Product views consume these roles instead of selecting measurements at the
// call site. The raw font helpers and brand colors above remain the rendering
// layer. Keeping the semantic vocabulary small makes adjacent surfaces feel
// related without forcing hero, browse, form, and overlay pages into one
// layout.

enum MaskoType {
    static let section = Constants.heading(size: 18, weight: .semibold)
    static let label = Constants.heading(size: 14, weight: .semibold)
    static let body = Constants.body(size: 13)
    static let caption = Constants.body(size: 12)
    static let metadata = Constants.body(size: 11, weight: .medium)
}

enum MaskoRadius {
    static let control = Constants.cornerRadiusSmall
    static let surface = Constants.cornerRadius
}

// MARK: - Motion Tokens
//
// Brand durations and curves (web --motion-* / --ease-*). Tier discipline:
// tier 1 feedback (fast/base) everywhere, ONE signature transition per
// surface (base/medium, overshoot allowed), ceremony reveals (medium/slow)
// only on once-per-session moments. Utility paths (tab switches, list
// reflows) stay instant. All helpers return `nil` under Reduce Motion —
// pass the result straight to `.animation(_:value:)` or `withAnimation`.
enum Motion {
    static let fast: Double = 0.08
    static let base: Double = 0.20
    static let medium: Double = 0.32
    static let slow: Double = 0.60
    static let glacial: Double = 1.20

    static var reduceMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    /// Primary smooth ease — cubic-bezier(0.65, 0.05, 0.36, 1).
    static func standard(_ duration: Double = base) -> Animation? {
        reduceMotion ? nil : .timingCurve(0.65, 0.05, 0.36, 1, duration: duration)
    }
}
