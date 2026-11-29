import Foundation
import ServiceManagement
import Testing
@testable import masko

/// The menu bar's Mute and Open at login.
@MainActor
@Suite("Menu bar controls")
struct MenuBarControlsTests {
    private final class FakeLoginItems: LoginItemService {
        var status: SMAppService.Status = .notRegistered
        var statusAfterRegister: SMAppService.Status = .enabled
        var events: [String] = []

        func register() throws {
            events.append("register")
            status = statusAfterRegister
        }

        func unregister() throws {
            events.append("unregister")
            status = .notRegistered
        }

        func openLoginItemsSettings() { events.append("settings") }
    }

    @Test("Open at login registers and unregisters Masko as a login item")
    func loginItemToggles() {
        let fake = FakeLoginItems()
        let controller = LoginItemController(service: fake)
        #expect(!controller.isEnabled)

        controller.setEnabled(true)
        #expect(controller.isEnabled)
        controller.setEnabled(false)
        #expect(!controller.isEnabled)
        #expect(fake.events == ["register", "unregister"])
    }

    @Test("a login item waiting for approval opens Login Items and stays off")
    func loginItemNeedsApproval() {
        let fake = FakeLoginItems()
        fake.statusAfterRegister = .requiresApproval
        let controller = LoginItemController(service: fake)

        controller.setEnabled(true)

        #expect(fake.events == ["register", "settings"])
        #expect(!controller.isEnabled)
    }

    @Test("a change made in System Settings shows on refresh")
    func loginItemRefresh() {
        let fake = FakeLoginItems()
        let controller = LoginItemController(service: fake)
        fake.status = .enabled
        controller.refresh()
        #expect(controller.isEnabled)
    }

    @Test("Mute is saved, read back and announced")
    func muteIsSaved() {
        let suite = "MenuBarControlsTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let preference = SoundPreference(defaults: defaults)
        #expect(!preference.isMuted)

        var announced = 0
        let observer = NotificationCenter.default.addObserver(
            forName: SoundPreference.didChange, object: preference, queue: nil
        ) { _ in announced += 1 }
        defer { NotificationCenter.default.removeObserver(observer) }

        preference.isMuted = true
        preference.isMuted = true

        #expect(announced == 1)
        #expect(SoundPreference.isMutedInDefaults(defaults))
        #expect(SoundPreference(defaults: defaults).isMuted)
    }
}
