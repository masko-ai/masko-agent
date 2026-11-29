import Foundation
import Testing
@testable import masko

/// The menu bar app shell: its notices, quit analytics, the menu bar's
/// Show mascot, and the one-time move off the window and setup screens.
@MainActor
@Suite("Desktop app shell")
struct DesktopAppShellTests {
    // MARK: - Notices

    @Test("every sign-in callback failure has its closed reason")
    func authCallbackReasons() {
        let cases: [(AuthService.AuthCallbackFailure, String)] = [
            (.stateMismatch, "state_mismatch"),
            (.exchangeRejected, "exchange_rejected"),
            (.networkUnavailable, "network"),
            (.secureStorageUnavailable, "keychain"),
            (.missingCodeOrState, "missing_code"),
            (.invalidURL, "invalid_url"),
        ]
        for (failure, reason) in cases {
            let notice = DesktopNoticeFailure.authCallback(failure)
            #expect(notice.operation.rawValue == "auth_callback")
            #expect(notice.reason.rawValue == reason)
        }
    }

    @Test("desktop authorization failures map server codes to closed reasons, never the server's message")
    func authorizationReasons() {
        let cases: [(String?, String)] = [
            (nil, "exchange_rejected"),
            ("account_mismatch", "account_mismatch"),
            ("authorization_expired", "expired"),
            ("authorization_not_found", "expired"),
            ("authorization_completed", "completed"),
            ("something_new", "exchange_rejected"),
        ]
        for (code, reason) in cases {
            let notice = DesktopNoticeFailure.desktopAuthorization(serverCode: code)
            #expect(notice.operation.rawValue == "desktop_authorization")
            #expect(notice.reason.rawValue == reason)
            #expect(notice.properties.count == 1)
            #expect(notice.properties["reason"] as? String == reason)
            #expect(notice.errorDescription == "desktop_authorization: \(reason)")
        }
        #expect(DesktopNoticeFailure.Operation.accountSave.rawValue == "account_save")
        #expect(DesktopNoticeFailure.Operation.accountSwitch.rawValue == "account_switch")
    }

    // MARK: - Quit

    @Test("app_will_terminate names its source; anything unnamed is system")
    func terminateEvent() {
        #expect(AppTerminationSource.allCases.map(\.rawValue) == ["menu_bar", "update", "system"])
        let properties = AppTerminationAnalytics.willTerminate(source: .menuBar)
        #expect(properties["action"] as? String == "app_will_terminate")
        #expect(properties["source"] as? String == "menu_bar")
        #expect(properties.count == 2)
        #expect(AppDelegate.terminationSource == .system)
    }

    // MARK: - Menu bar

    @Test("Show mascot is on only while the mascot is on and not snoozed")
    func showMascotState() {
        #expect(MenuBarMascotState.isShown(enabled: true, snoozed: false))
        #expect(!MenuBarMascotState.isShown(enabled: true, snoozed: true))
        #expect(!MenuBarMascotState.isShown(enabled: false, snoozed: false))
        #expect(!MenuBarMascotState.isShown(enabled: false, snoozed: true))
    }

    private func infoPlist() throws -> [String: Any] {
        let plist = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Info.plist")
        let data = try Data(contentsOf: plist)
        return try #require(
            try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        )
    }

    @Test("the menu bar app has no Dock icon")
    func menuBarOnly() throws {
        let info = try infoPlist()
        #expect(info["LSUIElement"] as? Bool == true)
    }

    @Test("Info.plist names Masko Agent, never Masko for Mac")
    func appIdentity() throws {
        let info = try infoPlist()
        #expect(info["CFBundleIdentifier"] as? String == AppIdentity.releaseBundleIdentifier)
        #expect(info["CFBundleIdentifier"] as? String == "com.masko.agent")
        #expect(info["CFBundleName"] as? String == "Masko Agent")
        #expect(info["CFBundleDisplayName"] as? String == "Masko Agent")
        #expect(info["CFBundleExecutable"] as? String == "masko-agent")
        #expect(info["CFBundleShortVersionString"] as? String == "0.1.0")
        #expect(info["CFBundleVersion"] as? String == "1")
        #expect(info["SUFeedURL"] as? String == "https://masko.ai/api/agent/appcast")
        #expect(info["SUPublicEDKey"] as? String == "/BVYK9Q4hZORSn/xfhu4BCCLrug5zEA5WkwXG2lgdiw=")
        let urlTypes = try #require(info["CFBundleURLTypes"] as? [[String: Any]])
        let schemes = urlTypes.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }
        #expect(schemes == [Constants.releaseURLScheme])
        #expect(!schemes.contains("masko"))
    }
}
