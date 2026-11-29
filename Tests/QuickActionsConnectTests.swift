import XCTest
@testable import masko

/// Quick actions > Connect: the level of agents with their states, and
/// choosing one, run against fake installers so no agent config changes.
@MainActor
final class QuickActionsConnectTests: XCTestCase {
    private final class Fake: @unchecked Sendable {
        let lock = NSLock()
        var connected: Set<AgentConnectionTarget> = [.claudeCode]
        var missing: Set<AgentConnectionTarget> = [.hermes]
        var calls: [String] = []

        var installers: AgentConnectionInstallers {
            AgentConnectionInstallers(
                read: { target in
                    self.lock.withLock {
                        AgentConnectionState(
                            connected: self.connected.contains(target),
                            available: !self.missing.contains(target)
                        )
                    }
                },
                connect: { target in
                    self.lock.withLock {
                        self.calls.append("connect:\(target.rawValue)")
                        self.connected.insert(target)
                    }
                },
                disconnect: { target in
                    self.lock.withLock {
                        self.calls.append("disconnect:\(target.rawValue)")
                        self.connected.remove(target)
                    }
                }
            )
        }
    }

    private var fake: Fake!
    private var appStore: AppStore!

    override func setUp() {
        super.setUp()
        fake = Fake()
        appStore = AppStore(agentConnectionInstallers: fake.installers)
    }

    override func tearDown() {
        appStore = nil
        fake = nil
        super.tearDown()
    }

    func testConnectOpensEveryAgentWithItsState() async {
        appStore.appMenuStore.onOpenRequest?(.rightClick)
        XCTAssertEqual(appStore.appMenuStore.items[1], .connectMenu)
        // What choosing Connect does: select it, then open its level.
        appStore.appMenuStore.selectIndex(1)

        await appStore.showConnectLevel(page: 0, replacingLevel: false)

        XCTAssertEqual(appStore.appMenuStore.items, [
            .back,
            .agent(.claudeCode, .connected),
            .agent(.codex, .notConnected),
            .agent(.cursor, .notConnected),
            .agent(.kimiCode, .notConnected),
            .agent(.grokBuild, .notConnected),
            .moreAgents(page: 1),
        ])
        XCTAssertEqual(appStore.appMenuStore.selectedIndex, 1)

        await appStore.showConnectLevel(page: 1, replacingLevel: true)
        XCTAssertEqual(appStore.appMenuStore.items, [
            .back,
            .agent(.openCode, .notConnected),
            .agent(.hermes, .notInstalled),
            .moreAgents(page: 0),
        ])

        // Back still returns to the first level, on Connect.
        appStore.appMenuStore.tapConfirm(index: 0)
        XCTAssertEqual(appStore.appMenuStore.items, appStore.buildAppMenuItems())
        XCTAssertEqual(appStore.appMenuStore.selectedItem, .connectMenu)
    }

    func testTheLevelDoesNotOpenOnceTheDialClosed() async {
        appStore.appMenuStore.onOpenRequest?(.rightClick)
        appStore.appMenuStore.close()

        await appStore.showConnectLevel(page: 0, replacingLevel: false)

        XCTAssertFalse(appStore.appMenuStore.isActive)
    }

    func testChoosingAnAgentClosesTheDialAndTogglesIt() async {
        appStore.appMenuStore.onOpenRequest?(.rightClick)
        await appStore.showConnectLevel(page: 0, replacingLevel: false)
        XCTAssertTrue(AppMenuItem.agent(.codex, .notConnected).opensLevel == false)

        let codex = await appStore.toggleAgentConnectionFromDial(.codex)
        let claude = await appStore.toggleAgentConnectionFromDial(.claudeCode)
        let hermes = await appStore.toggleAgentConnectionFromDial(.hermes)
        XCTAssertEqual(codex, .connected)
        XCTAssertEqual(claude, .disconnected)
        XCTAssertEqual(hermes, .notInstalled)

        let fake = self.fake!
        XCTAssertEqual(fake.lock.withLock { fake.calls }, ["connect:codex", "disconnect:claude-code"])
        // The menu bar reads the same store, so it shows the change too.
        XCTAssertEqual(appStore.agentConnections.state(.codex)?.status, .connected)
        XCTAssertEqual(appStore.agentConnections.state(.claudeCode)?.status, .notConnected)
        XCTAssertEqual(
            AgentConnectionsMenuText.title(.hermes, state: appStore.agentConnections.state(.hermes)),
            "Hermes (not installed on this Mac)"
        )
    }

    func testAgentChipsSayTheirStateUnderTheDial() {
        XCTAssertEqual(AppMenuItem.agent(.claudeCode, .connected).title, "Claude Code: connected")
        XCTAssertEqual(AppMenuItem.agent(.codex, .notConnected).title, "Codex: not connected")
        XCTAssertEqual(AppMenuItem.agent(.hermes, .notInstalled).title, "Hermes: not installed")
        XCTAssertEqual(AppMenuItem.agent(.openCode, .connected).chipContent, .agent("OC", .connected, logo: "agent-logo-opencode"))
        XCTAssertEqual(AppMenuItem.agent(.codex, .connected).analyticsAction, "disconnect_agent")
        XCTAssertEqual(AppMenuItem.agent(.codex, .notConnected).analyticsAction, "connect_agent")
    }

    func testAnAgentNotReadYetShowsAsNotConnected() {
        let level = AppMenuItem.connectLevel(states: [:], page: 0)
        XCTAssertEqual(level[1], .agent(.claudeCode, .notConnected))
        XCTAssertEqual(level.count, 1 + AppMenuItem.agentsPerPage + 1)
    }
}

final class AgentLogoResourceTests: XCTestCase {
    /// Every agent in the Connect dial has its logo in the app bundle.
    func testEveryAgentHasABundledLogo() {
        for target in AgentConnectionTarget.allCases {
            let url = Bundle.module.url(forResource: "agent-logo-\(target.rawValue)", withExtension: "png", subdirectory: "Images")
            XCTAssertNotNil(url, "missing logo for \(target.rawValue)")
        }
    }
}
