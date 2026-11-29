import Testing
@testable import masko

@Suite("Kimi hook installer")
struct KimiHookInstallerTests {
    private let command = "/tmp/hook-sender --source kimi-code"

    @Test("install preserves unrelated TOML and hooks")
    func installPreservesUnrelatedTOMLAndHooks() throws {
        let original = """
        # Keep this comment.
        default_model = "kimi-for-coding"

        [[hooks]]
        event = "Stop"
        command = "/tmp/user-hook"
        timeout = 10

        [mcp.client]
        enabled = true
        """ + "\n"

        let installed = try KimiHookInstaller.installingManagedHooks(
            in: original,
            managedCommand: command
        )

        #expect(installed.hasPrefix(original))
        #expect(!installed.contains("\\/"), "TOML does not support JSON's escaped slash")
        #expect(installed.contains("command = \"/tmp/user-hook\""))
        let managedEvents = try KimiHookInstaller.managedEvents(
            in: installed,
            managedCommand: command
        )
        #expect(managedEvents == Set(KimiHookInstaller.events))
    }

    @Test("install is idempotent")
    func installIsIdempotent() throws {
        let original = "# User config\n[provider]\nname = \"kimi\"\n"
        let first = try KimiHookInstaller.installingManagedHooks(in: original, managedCommand: command)
        let second = try KimiHookInstaller.installingManagedHooks(in: first, managedCommand: command)
        #expect(second == first)
    }

    @Test("uninstall removes only Masko hooks")
    func uninstallRemovesOnlyMaskoHooks() throws {
        let original = """
        [[hooks]]
        event = "Stop"
        command = "/tmp/user-hook"

        [provider]
        name = "kimi"
        """ + "\n"
        let installed = try KimiHookInstaller.installingManagedHooks(in: original, managedCommand: command)
        let uninstalled = try KimiHookInstaller.removingManagedHooks(
            from: installed,
            managedCommand: command
        )

        #expect(uninstalled == original + "\n")
        #expect(uninstalled.contains("/tmp/user-hook"))
        #expect(!uninstalled.contains(KimiHookInstaller.managedComment))
    }

    @Test("ambiguous managed block is rejected")
    func ambiguousManagedBlockIsRejected() {
        let ambiguous = """
        [[hooks]]
        # Masko Agent managed Kimi Code hook.
        event = "Stop"
        command = { invalid = true }
        """

        var didThrow = false
        do {
            _ = try KimiHookInstaller.removingManagedHooks(from: ambiguous, managedCommand: command)
        } catch {
            didThrow = true
        }
        #expect(didThrow)
    }

    @Test("Masko for Mac's Kimi hooks are left alone")
    func maskoForMacHooksAreLeftAlone() throws {
        let maskoForMac = """
        [[hooks]]
        # Masko Desktop managed Kimi Code hook.
        event = "Stop"
        command = "/Users/me/.masko-desktop/hooks/hook-sender --source kimi-code"
        timeout = 5
        """ + "\n"
        let ours = KimiHookInstaller.commandString
        #expect(ours.contains("/.masko-agent/hooks/hook-sender"))

        let installed = try KimiHookInstaller.installingManagedHooks(in: maskoForMac, managedCommand: ours)
        #expect(installed.hasPrefix(maskoForMac))
        #expect(try KimiHookInstaller.managedEvents(in: maskoForMac, managedCommand: ours).isEmpty)

        let uninstalled = try KimiHookInstaller.removingManagedHooks(from: installed, managedCommand: ours)
        #expect(uninstalled.contains("/.masko-desktop/hooks/hook-sender --source kimi-code"))
        #expect(!uninstalled.contains(KimiHookInstaller.managedComment))

        // A Masko for Mac table without a readable command is not ours to judge.
        let unreadable = "[[hooks]]\n# Masko Desktop managed Kimi Code hook.\nevent = \"Stop\"\ncommand = { invalid = true }\n"
        #expect(try KimiHookInstaller.removingManagedHooks(from: unreadable, managedCommand: ours) == unreadable)
    }
}
