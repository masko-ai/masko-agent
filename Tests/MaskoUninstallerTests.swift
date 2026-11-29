import Foundation
import Testing
@testable import masko

/// Uninstall with fake steps: every step runs even when one fails, and the
/// real plan covers everything Masko installs. No test runs a real step.
@Suite("Uninstall")
@MainActor
struct MaskoUninstallerTests {
    private struct StepFailed: Error {}

    private final class Log {
        var ran: [String] = []
    }

    @Test("a failing step never skips the others")
    func everyStepRuns() async {
        let log = Log()
        let uninstaller = MaskoUninstaller(
            steps: [
                .init(id: "claude-code", title: "Claude Code") { log.ran.append("claude-code"); throw StepFailed() },
                .init(id: "codex", title: "Codex") { log.ran.append("codex") },
                .init(id: "hermes", title: "Hermes") { log.ran.append("hermes"); throw StepFailed() },
                .init(id: "opencode", title: "OpenCode") { log.ran.append("opencode") },
            ],
            removeLocalData: { log.ran.append("data") }
        )

        let failed = await uninstaller.removeIntegrations()

        #expect(log.ran == ["claude-code", "codex", "hermes", "opencode"])
        #expect(failed.map(\.title) == ["Claude Code", "Hermes"])
        uninstaller.removeLocalData()
        #expect(log.ran.last == "data")
    }

    @Test("the real plan removes everything Masko installs, before the data")
    func realPlanCoversEveryInstall() {
        let ids = MaskoUninstaller.live().steps.map(\.id)
        for required in [
            "claude-code", "codex", "cursor", "kimi-code", "grok-build",
            "opencode", "hermes", "mascot-mcp", "ide-extension",
        ] {
            #expect(ids.contains(required), "\(required) is not uninstalled")
        }
        #expect(Set(ids).count == ids.count)
    }

    @Test("local data removal never names Masko for Mac's files or settings")
    func localDataIsMaskoAgentsOnly() {
        let domains = MaskoUninstaller.ownedDefaultsDomains
        #expect(domains.contains("com.masko.agent"))
        #expect(domains.contains("com.masko.agent.dev"))
        for maskoForMac in ["com.masko.desktop", "com.masko.desktop.dev", "masko", "masko-code"] {
            #expect(!domains.contains(maskoForMac))
        }
        #expect(AppIdentity.dataDirectory.lastPathComponent == ".masko-agent")
    }
}
