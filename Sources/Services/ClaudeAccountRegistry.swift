import Foundation
import SwiftUI

/// Registered Claude Code config directories ("accounts"), read-only.
///
/// The editing UI went away with the app window. Extra accounts users saved
/// before then (UserDefaults `claude.extraAccounts` and the default account's
/// label and color overrides) are still read so their hooks and transcripts
/// keep working.
///
/// Claude Code relocates its whole config dir via `CLAUDE_CONFIG_DIR`
/// (settings.json, projects/, plans/). Users who run several Claude
/// accounts side by side point each terminal at a different dir
/// (`CLAUDE_CONFIG_DIR=~/claude-work claude`). Masko only sees an account
/// once its hooks are installed into `<configDir>/settings.json` and its
/// `<configDir>/projects` transcripts are tailed - both driven by this
/// registry.
///
/// The default `~/.claude` account is implicit and cannot be removed;
/// only extra accounts are persisted. Attribution is derived from a
/// session's transcript path (`<configDir>/projects/<cwd>/<id>.jsonl`),
/// so no event or session schema carries an account id.
enum ClaudeAccountRegistry {

    struct Account: Identifiable, Codable, Equatable {
        let id: String
        var label: String
        var configDir: String
        var colorName: String
    }

    /// Display identity for a session/prompt. Only produced when 2+
    /// accounts are configured - with a single account a badge is noise.
    /// Codable so it can ride inside notification payloads.
    struct Badge: Equatable, Codable {
        let label: String
        let colorName: String
    }

    /// Test seam - production always uses the app domain.
    static var userDefaults: UserDefaults = .app

    private static let storageKey = "claude.extraAccounts"
    private static let defaultLabelKey = "claude.defaultAccountLabel"
    private static let defaultColorKey = "claude.defaultAccountColor"

    static var defaultConfigDir: String { NSHomeDirectory() + "/.claude" }

    /// The implicit `~/.claude` account, with any saved label and color
    /// overrides.
    static var defaultAccount: Account {
        Account(
            id: "default",
            label: userDefaults.string(forKey: defaultLabelKey) ?? "Default",
            configDir: defaultConfigDir,
            colorName: userDefaults.string(forKey: defaultColorKey) ?? "daidai"
        )
    }

    static var extraAccounts: [Account] {
        guard let data = userDefaults.data(forKey: storageKey),
              let accounts = try? JSONDecoder().decode([Account].self, from: data) else {
            return []
        }
        return accounts
    }

    static var allAccounts: [Account] { [defaultAccount] + extraAccounts }

    static var hasMultipleAccounts: Bool { !extraAccounts.isEmpty }

    /// The account owning a transcript path like `<configDir>/projects/...`.
    /// Also matches settings/plans paths under the same dir.
    static func account(forTranscriptPath path: String?) -> Account? {
        guard let path, !path.isEmpty else { return nil }
        // Extras first, so a dir nested under home can never lose to the
        // default; the default dir is checked last.
        for account in extraAccounts where path.hasPrefix(normalized(account.configDir) + "/") {
            return account
        }
        if path.hasPrefix(normalized(defaultConfigDir) + "/") {
            return defaultAccount
        }
        return nil
    }

    /// Badge for switcher rows and permission cards. Nil with a single
    /// account, or when the path resolves to no registered account.
    static func badge(forTranscriptPath path: String?) -> Badge? {
        guard hasMultipleAccounts, let account = account(forTranscriptPath: path) else {
            return nil
        }
        return Badge(label: account.label, colorName: account.colorName)
    }

    private static let adoptedKey = "claude.accountsFromMaskoForMac"

    /// Takes over the Claude accounts the person registered in Masko for
    /// Mac, once, after that app handed this Mac over. Masko Agent has no
    /// screen to register an account, so without this only `~/.claude` is
    /// followed and the sessions of every other account go unseen.
    /// Accounts already saved here win. Returns how many were taken over.
    /// Performance: one small file read per launch until Masko for Mac has
    /// handed over; nothing after.
    @discardableResult
    static func adoptFromMaskoForMac(library: MaskoForMacLibrary = .onThisMac) -> Int {
        guard !userDefaults.bool(forKey: adoptedKey), library.readHandover() != nil else { return 0 }
        userDefaults.set(true, forKey: adoptedKey)
        guard let theirs = library.settings else { return 0 }
        for key in [defaultLabelKey, defaultColorKey] where userDefaults.object(forKey: key) == nil {
            if let value = theirs.string(forKey: key) {
                userDefaults.set(value, forKey: key)
            }
        }
        guard userDefaults.object(forKey: storageKey) == nil,
              let data = theirs.data(forKey: storageKey),
              let accounts = try? JSONDecoder().decode([Account].self, from: data),
              !accounts.isEmpty else { return 0 }
        userDefaults.set(data, forKey: storageKey)
        return accounts.count
    }

    /// Brand-book tokens only (see Constants color rule): Daidai plus the
    /// status/accent inks already defined for the palette hues.
    static func color(named name: String) -> Color {
        switch name {
        case "asagi": return Constants.infoTeal
        case "yamabuki": return Constants.warningYellow
        case "shu": return Constants.orangeHover
        case "beni": return Constants.destructiveRed
        default: return Constants.orangePrimary
        }
    }

    /// Tilde-expanded, trailing-slash-stripped, symlink-resolved (so
    /// `/var/...` and `/private/var/...` spellings of the same dir compare
    /// equal). Only applied to config dirs, never to transcript paths.
    private static func normalized(_ path: String) -> String {
        var dir = (path as NSString).expandingTildeInPath
        while dir.count > 1 && dir.hasSuffix("/") { dir.removeLast() }
        return URL(fileURLWithPath: dir).resolvingSymlinksInPath().path
    }
}
