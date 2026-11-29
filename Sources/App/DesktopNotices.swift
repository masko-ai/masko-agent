import AppKit

/// How the menu bar app tells the person something or asks them one
/// question, with no Masko window: a standard macOS alert in front of the
/// other apps. A protocol so tests can record what would show.
@MainActor
protocol DesktopNoticePresenting: AnyObject {
    /// One notice with an OK button.
    func show(title: String, message: String)
    /// "Switch Masko account?": true when the person picks the browser's
    /// account, false when they keep the current one.
    func confirmAccountSwitch(currentAccount: String, browserAccount: String) -> Bool
}

/// The live presenter. Performance: nothing until a notice shows; each
/// notice is one alert, at most a few per sign-in or "Add to Mac" link.
@MainActor
final class DesktopAlertPresenter: DesktopNoticePresenting {
    func show(title: String, message: String) {
        let alert = makeAlert(title: title, message: message)
        alert.addButton(withTitle: "OK")
        run(alert)
    }

    func confirmAccountSwitch(currentAccount: String, browserAccount: String) -> Bool {
        let alert = makeAlert(
            title: "Switch Masko account?",
            message: """
            Your browser is signed in as a different account. Choose whether this Mac should switch to it.

            On this Mac: \(currentAccount)
            In your browser: \(browserAccount)
            """
        )
        alert.addButton(withTitle: "Switch account")
        alert.addButton(withTitle: "Keep current")
        return run(alert) == .alertFirstButtonReturn
    }

    private func makeAlert(title: String, message: String) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .informational
        if let url = Bundle.module.url(forResource: "app-icon", withExtension: "png", subdirectory: "Images"),
           let icon = NSImage(contentsOf: url) {
            alert.icon = icon
        }
        return alert
    }

    /// A menu bar app is never the active app on its own: it comes to the
    /// front so the alert shows over the app the person is using.
    @discardableResult
    private func run(_ alert: NSAlert) -> NSApplication.ModalResponse {
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal()
    }
}
