import Foundation
import Testing
@testable import masko

/// Records installer calls and serves fake states, so the store runs
/// without touching any agent's config.
private final class FakeInstallers: @unchecked Sendable {
    private let lock = NSLock()
    private var connected: Set<AgentConnectionTarget>
    private var unavailable: Set<AgentConnectionTarget>
    private var failing: Set<AgentConnectionTarget>
    private(set) var calls: [String] = []

    init(
        connected: Set<AgentConnectionTarget> = [],
        unavailable: Set<AgentConnectionTarget> = [],
        failing: Set<AgentConnectionTarget> = []
    ) {
        self.connected = connected
        self.unavailable = unavailable
        self.failing = failing
    }

    var installers: AgentConnectionInstallers {
        AgentConnectionInstallers(
            read: { target in
                self.lock.withLock {
                    AgentConnectionState(
                        connected: self.connected.contains(target),
                        available: !self.unavailable.contains(target)
                    )
                }
            },
            connect: { target in
                try self.lock.withLock {
                    self.calls.append("connect:\(target.rawValue)")
                    if self.failing.contains(target) { throw FakeInstallError() }
                    self.connected.insert(target)
                }
            },
            disconnect: { target in
                try self.lock.withLock {
                    self.calls.append("disconnect:\(target.rawValue)")
                    if self.failing.contains(target) { throw FakeInstallError() }
                    self.connected.remove(target)
                }
            }
        )
    }

    var recordedCalls: [String] { lock.withLock { calls } }
}

private struct FakeInstallError: LocalizedError {
    var errorDescription: String? { "settings file is read-only" }
}

@MainActor
struct AgentConnectionsStoreTests {
    @Test
    func toggleConnectsAnAgentThatIsNotConnected() async {
        let fake = FakeInstallers(connected: [.claudeCode])
        let store = AgentConnectionsStore(installers: fake.installers)
        var changed: [AgentConnectionTarget] = []

        await store.toggle(.codex) { changed.append($0) }

        #expect(fake.recordedCalls == ["connect:codex"])
        #expect(store.state(.codex)?.connected == true)
        #expect(store.state(.claudeCode)?.connected == true)
        #expect(store.lastError == nil)
        #expect(store.working == nil)
        #expect(changed == [.codex])
    }

    @Test
    func toggleDisconnectsAConnectedAgent() async {
        let fake = FakeInstallers(connected: [.cursor])
        let store = AgentConnectionsStore(installers: fake.installers)
        await store.repairFinished(error: nil)

        await store.toggle(.cursor)

        #expect(fake.recordedCalls == ["disconnect:cursor"])
        #expect(store.state(.cursor)?.connected == false)
    }

    @Test
    func aFailedInstallKeepsTheStateAndShowsTheError() async {
        let fake = FakeInstallers(failing: [.hermes])
        let store = AgentConnectionsStore(installers: fake.installers)
        var changed: [AgentConnectionTarget] = []

        await store.toggle(.hermes) { changed.append($0) }

        #expect(store.state(.hermes)?.connected == false)
        #expect(store.lastError == "Hermes: settings file is read-only")
        #expect(changed.isEmpty)

        await store.toggle(.codex)
        #expect(store.lastError == nil)
    }

    @Test
    func missingPluginAgentsReadAsUnavailable() async {
        let fake = FakeInstallers(unavailable: [.openCode])
        let store = AgentConnectionsStore(installers: fake.installers)
        await store.repairFinished(error: "Agent link: denied")

        #expect(store.state(.openCode)?.available == false)
        #expect(store.lastError == "Agent link: denied")
        #expect(
            AgentConnectionsMenuText.title(.openCode, state: store.state(.openCode))
                == "OpenCode (not installed on this Mac)"
        )
        #expect(AgentConnectionsMenuText.title(.codex, state: store.state(.codex)) == "Codex")
    }

    @Test
    func toggleReportsWhatHappened() async {
        let fake = FakeInstallers(connected: [.cursor], failing: [.hermes])
        let store = AgentConnectionsStore(installers: fake.installers)
        await store.refreshNow()

        #expect(await store.toggle(.codex) == .connected)
        #expect(await store.toggle(.cursor) == .disconnected)
        #expect(await store.toggle(.hermes) == .failed("settings file is read-only"))
    }

    @Test
    func anAgentThatIsNotInstalledIsNeverTouched() async {
        let fake = FakeInstallers(unavailable: [.kimiCode])
        let store = AgentConnectionsStore(installers: fake.installers)
        await store.refreshNow()

        #expect(await store.toggle(.kimiCode) == .notInstalled)
        #expect(fake.recordedCalls.isEmpty)
    }

    @Test
    func aConnectedAgentThatIsNoLongerFoundCanStillBeDisconnected() async {
        let fake = FakeInstallers(connected: [.grokBuild], unavailable: [.grokBuild])
        let store = AgentConnectionsStore(installers: fake.installers)
        await store.refreshNow()

        #expect(store.state(.grokBuild)?.status == .connected)
        #expect(await store.toggle(.grokBuild) == .disconnected)
        #expect(fake.recordedCalls == ["disconnect:grok-build"])
        #expect(store.state(.grokBuild)?.status == .notInstalled)
    }

    @Test
    func statusFollowsConnectedThenInstalled() {
        #expect(AgentConnectionState(connected: true, available: false).status == .connected)
        #expect(AgentConnectionState(connected: false, available: true).status == .notConnected)
        #expect(AgentConnectionState(connected: false, available: false).status == .notInstalled)
    }

    @Test
    func toastTextNamesTheAgent() {
        #expect(AgentConnectionOutcome.connected.toastTitle(for: .codex) == "Codex connected")
        #expect(AgentConnectionOutcome.disconnected.toastTitle(for: .cursor) == "Cursor disconnected")
        #expect(
            AgentConnectionOutcome.notInstalled.toastTitle(for: .hermes)
                == "Hermes is not installed on this Mac"
        )
        #expect(AgentConnectionOutcome.failed("denied").toastBody == "denied")
        #expect(AgentConnectionOutcome.connected.toastBody == nil)
    }
}
