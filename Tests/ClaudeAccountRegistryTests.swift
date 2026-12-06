import XCTest
@testable import masko

final class ClaudeAccountRegistryTests: XCTestCase {

    private var defaults: UserDefaults!
    private var suiteName: String!
    private var tempDir: URL!

    override func setUpWithError() throws {
        suiteName = "ClaudeAccountRegistryTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        ClaudeAccountRegistry.userDefaults = defaults
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("claude-accounts-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        // Resolve /var -> /private/var so fixture paths compare equal to
        // what directory listings and the registry's normalization return.
        tempDir = tempDir.resolvingSymlinksInPath()
    }

    override func tearDownWithError() throws {
        ClaudeAccountRegistry.userDefaults = .app
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: tempDir)
    }

    private func makeConfigDir(_ name: String) throws -> String {
        let dir = tempDir.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.path
    }

    /// Writes an extra account the way the removed editing UI saved it, so
    /// the tests pin the stored format users still have on disk.
    @discardableResult
    private func saveAccount(configDir: String, colorName: String = "asagi") throws -> ClaudeAccountRegistry.Account {
        let account = ClaudeAccountRegistry.Account(
            id: UUID().uuidString,
            label: URL(fileURLWithPath: configDir).lastPathComponent,
            configDir: configDir,
            colorName: colorName
        )
        let saved = ClaudeAccountRegistry.extraAccounts + [account]
        defaults.set(try JSONEncoder().encode(saved), forKey: "claude.extraAccounts")
        return account
    }

    // MARK: - Coming from Masko for Mac

    /// Masko for Mac's settings and support folder, with or without its
    /// hand-over file.
    private func maskoForMac(handedOver: Bool, accounts: [ClaudeAccountRegistry.Account]) throws -> MaskoForMacLibrary {
        let support = tempDir.appendingPathComponent("masko-desktop-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        if handedOver {
            try Data(#"{"agents":["claude-code"],"version":"0.41.0"}"#.utf8)
                .write(to: support.appendingPathComponent("handover.json"))
        }
        let theirs = UserDefaults(suiteName: suiteName + "-masko-for-mac")!
        theirs.removePersistentDomain(forName: suiteName + "-masko-for-mac")
        if !accounts.isEmpty {
            theirs.set(try JSONEncoder().encode(accounts), forKey: "claude.extraAccounts")
        }
        theirs.set("Personal", forKey: "claude.defaultAccountLabel")
        addTeardownBlock { theirs.removePersistentDomain(forName: self.suiteName + "-masko-for-mac") }
        return MaskoForMacLibrary(supportDirectory: support, clipDirectory: support, settings: theirs)
    }

    private func account(_ label: String) -> ClaudeAccountRegistry.Account {
        ClaudeAccountRegistry.Account(id: UUID().uuidString, label: label, configDir: "/tmp/\(label)", colorName: "asagi")
    }

    func testAccountsOfMaskoForMacComeAlongAfterTheHandOver() throws {
        let work = account("claude-work")
        let library = try maskoForMac(handedOver: true, accounts: [work])

        XCTAssertEqual(ClaudeAccountRegistry.adoptFromMaskoForMac(library: library), 1)
        XCTAssertEqual(ClaudeAccountRegistry.extraAccounts, [work])
        XCTAssertEqual(ClaudeAccountRegistry.defaultAccount.label, "Personal")
        // Once: an account the person later drops does not come back.
        defaults.removeObject(forKey: "claude.extraAccounts")
        XCTAssertEqual(ClaudeAccountRegistry.adoptFromMaskoForMac(library: library), 0)
        XCTAssertEqual(ClaudeAccountRegistry.extraAccounts, [])
    }

    func testNothingIsTakenWhileMaskoForMacStillRuns() throws {
        let library = try maskoForMac(handedOver: false, accounts: [account("claude-work")])

        XCTAssertEqual(ClaudeAccountRegistry.adoptFromMaskoForMac(library: library), 0)
        XCTAssertEqual(ClaudeAccountRegistry.extraAccounts, [])
        // Still to do once it hands over.
        try Data(#"{"agents":[]}"#.utf8).write(to: library.supportDirectory.appendingPathComponent("handover.json"))
        XCTAssertEqual(ClaudeAccountRegistry.adoptFromMaskoForMac(library: library), 1)
    }

    func testAccountsSavedHereWinOverMaskoForMac() throws {
        let mine = try saveAccount(configDir: try makeConfigDir("claude-mine"))
        let library = try maskoForMac(handedOver: true, accounts: [account("claude-work")])

        XCTAssertEqual(ClaudeAccountRegistry.adoptFromMaskoForMac(library: library), 0)
        XCTAssertEqual(ClaudeAccountRegistry.extraAccounts, [mine])
    }

    // MARK: - Folders that still hold Masko for Mac's hooks

    /// A Claude config folder in `home`, with the given hook commands on
    /// PermissionRequest (none: no hooks at all).
    @discardableResult
    private func makeClaudeFolder(_ name: String, in home: URL, hookCommands: [String]) throws -> URL {
        let folder = home.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("projects"), withIntermediateDirectories: true)
        var settings: [String: Any] = ["theme": "dark"]
        if !hookCommands.isEmpty {
            settings["hooks"] = ["PermissionRequest": hookCommands.map { ["matcher": "", "hooks": [["type": "command", "command": $0]]] }]
        }
        try JSONSerialization.data(withJSONObject: settings).write(to: folder.appendingPathComponent("settings.json"))
        return folder
    }

    private func hookCommands(in folder: URL) throws -> [String] {
        let data = try Data(contentsOf: folder.appendingPathComponent("settings.json"))
        let settings = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let entries = (settings["hooks"] as? [String: Any])?["PermissionRequest"] as? [[String: Any]] ?? []
        return entries.flatMap { ($0["hooks"] as? [[String: Any]] ?? []).compactMap { $0["command"] as? String } }
    }

    private let oldHook = "/Users/me/.masko-desktop/hooks/hook-sender --source claude-code"

    func testAFolderStillOnMaskoForMacHooksBecomesAnAccountAndLosesThem() throws {
        let home = tempDir.appendingPathComponent("home")
        let work = try makeClaudeFolder(".claude-work", in: home, hookCommands: [oldHook, "/usr/local/bin/my-own-hook"])
        let clean = try makeClaudeFolder(".claude-other", in: home, hookCommands: ["/usr/local/bin/my-own-hook"])
        try FileManager.default.createDirectory(at: home.appendingPathComponent("Documents"), withIntermediateDirectories: true)
        let library = try maskoForMac(handedOver: true, accounts: [])

        let adopted = ClaudeAccountRegistry.adoptFoldersStillOnMaskoForMac(library: library, home: home) { false }

        XCTAssertEqual(adopted.map(\.configDir), [work.path])
        XCTAssertEqual(adopted.first?.label, "claude-work")
        XCTAssertEqual(ClaudeAccountRegistry.extraAccounts.map(\.configDir), [work.path])
        XCTAssertEqual(try hookCommands(in: work), ["/usr/local/bin/my-own-hook"], "only Masko for Mac's hook goes")
        XCTAssertEqual(try hookCommands(in: clean), ["/usr/local/bin/my-own-hook"], "a folder without its hooks is not touched")
        // Once.
        try makeClaudeFolder(".claude-late", in: home, hookCommands: [oldHook])
        XCTAssertEqual(ClaudeAccountRegistry.adoptFoldersStillOnMaskoForMac(library: library, home: home) { true }.count, 0)
    }

    func testFoldersWaitUntilMaskoForMacHandedOverAndClaudeCodeIsConnected() throws {
        let home = tempDir.appendingPathComponent("home")
        let work = try makeClaudeFolder(".claude-work", in: home, hookCommands: [oldHook])
        let running = try maskoForMac(handedOver: false, accounts: [])
        XCTAssertEqual(ClaudeAccountRegistry.adoptFoldersStillOnMaskoForMac(library: running, home: home) { true }.count, 0,
                       "Masko for Mac still serves these hooks")

        // Handed over with Claude Code disconnected there, and not connected here.
        try Data(#"{"agents":["codex"]}"#.utf8).write(to: running.supportDirectory.appendingPathComponent("handover.json"))
        XCTAssertEqual(ClaudeAccountRegistry.adoptFoldersStillOnMaskoForMac(library: running, home: home) { false }.count, 0)
        XCTAssertEqual(try hookCommands(in: work), [oldHook])

        // The person connects Claude Code later: taken over at the next launch.
        XCTAssertEqual(ClaudeAccountRegistry.adoptFoldersStillOnMaskoForMac(library: running, home: home) { true }.count, 1)
    }

    func testAnAccountAlreadyRegisteredIsNotAddedTwice() throws {
        let home = tempDir.appendingPathComponent("home")
        let work = try makeClaudeFolder(".claude-work", in: home, hookCommands: [oldHook])
        try saveAccount(configDir: work.path)
        let library = try maskoForMac(handedOver: true, accounts: [])

        XCTAssertEqual(ClaudeAccountRegistry.adoptFoldersStillOnMaskoForMac(library: library, home: home) { true }.count, 0)
        XCTAssertEqual(ClaudeAccountRegistry.extraAccounts.count, 1)
    }

    // MARK: - Saved accounts

    func testDefaultAccountAlwaysPresent() {
        XCTAssertEqual(ClaudeAccountRegistry.allAccounts.count, 1)
        XCTAssertEqual(ClaudeAccountRegistry.allAccounts[0].id, "default")
        XCTAssertEqual(ClaudeAccountRegistry.allAccounts[0].colorName, "daidai")
        XCTAssertFalse(ClaudeAccountRegistry.hasMultipleAccounts)
    }

    func testSavedExtraAccountIsRead() throws {
        let dir = try makeConfigDir("claude-work")
        let account = try saveAccount(configDir: dir)

        XCTAssertEqual(ClaudeAccountRegistry.extraAccounts, [account])
        XCTAssertTrue(ClaudeAccountRegistry.hasMultipleAccounts)
        XCTAssertEqual(ClaudeAccountRegistry.allAccounts.map(\.id), ["default", account.id])
    }

    func testDefaultAccountReadsSavedLabelAndColor() {
        defaults.set("Main", forKey: "claude.defaultAccountLabel")
        defaults.set("asagi", forKey: "claude.defaultAccountColor")
        XCTAssertEqual(ClaudeAccountRegistry.defaultAccount.label, "Main")
        XCTAssertEqual(ClaudeAccountRegistry.defaultAccount.colorName, "asagi")
        XCTAssertEqual(ClaudeAccountRegistry.defaultAccount.configDir,
                       ClaudeAccountRegistry.defaultConfigDir)
    }

    // MARK: - Attribution

    func testTranscriptPathAttribution() throws {
        let workDir = try makeConfigDir("claude-work")
        let account = try saveAccount(configDir: workDir)

        let workTranscript = workDir + "/projects/-Users-x-proj/abc.jsonl"
        XCTAssertEqual(ClaudeAccountRegistry.account(forTranscriptPath: workTranscript)?.id, account.id)

        let defaultTranscript = ClaudeAccountRegistry.defaultConfigDir + "/projects/-Users-x-proj/def.jsonl"
        XCTAssertEqual(ClaudeAccountRegistry.account(forTranscriptPath: defaultTranscript)?.id, "default")

        XCTAssertNil(ClaudeAccountRegistry.account(forTranscriptPath: "/somewhere/else.jsonl"))
        XCTAssertNil(ClaudeAccountRegistry.account(forTranscriptPath: nil))
    }

    func testBadgeOnlyWithMultipleAccounts() throws {
        let defaultTranscript = ClaudeAccountRegistry.defaultConfigDir + "/projects/-p/s.jsonl"

        // Single account: never a badge, even for a resolvable path.
        XCTAssertNil(ClaudeAccountRegistry.badge(forTranscriptPath: defaultTranscript))

        let workDir = try makeConfigDir("claude-work")
        try saveAccount(configDir: workDir)

        XCTAssertEqual(
            ClaudeAccountRegistry.badge(forTranscriptPath: defaultTranscript)?.label,
            "Default"
        )
        let workBadge = ClaudeAccountRegistry.badge(
            forTranscriptPath: workDir + "/projects/-p/s.jsonl"
        )
        XCTAssertEqual(workBadge?.label, "claude-work")
        XCTAssertEqual(workBadge?.colorName, "asagi")
        XCTAssertNil(ClaudeAccountRegistry.badge(forTranscriptPath: "/somewhere/else.jsonl"))
    }

    // MARK: - HookInstaller integration

    func testClaudeConfigPointsSettingsIntoAccountDir() throws {
        let dir = try makeConfigDir("claude-work")
        let config = HookInstaller.claudeConfig(configDir: dir)
        XCTAssertEqual(config.settingsPath, dir + "/settings.json")
        XCTAssertEqual(config.id, HookInstaller.claude.id)
        XCTAssertEqual(config.events, HookInstaller.claude.events)
    }

    func testClaudeExtraConfigsFollowRegistry() throws {
        XCTAssertTrue(HookInstaller.claudeExtraConfigs.isEmpty)
        let dir = try makeConfigDir("claude-work")
        try saveAccount(configDir: dir)
        XCTAssertEqual(HookInstaller.claudeExtraConfigs.count, 1)
        XCTAssertEqual(
            HookInstaller.claudeExtraConfigs[0].config.settingsPath,
            dir + "/settings.json"
        )
    }

    // MARK: - Plan lookup follows the account config root

    func testClaudeConfigRootComesFromARegisteredAccount() throws {
        let configRoot = try makeConfigDir("claude-work")
        try saveAccount(configDir: configRoot)
        let request = InteractionRequest(
            id: UUID(),
            transcriptPath: configRoot + "/projects/-Users-x-proj/abc.jsonl",
            assistantDisplayName: "Claude Code"
        )
        XCTAssertEqual(request.claudeConfigRoot, configRoot)

        let noTranscript = InteractionRequest(id: UUID(), assistantDisplayName: "Claude Code")
        XCTAssertNil(noTranscript.claudeConfigRoot)
    }

    func testClaudeConfigRootIgnoresUnregisteredAndEscapingPaths() throws {
        let configRoot = try makeConfigDir("claude-work")
        try saveAccount(configDir: configRoot)
        for path in [
            "/Users/x/unregistered/projects/p/abc.jsonl",
            configRoot + "/projects/../../../etc/passwd",
            "relative/projects/p/abc.jsonl",
        ] {
            let request = InteractionRequest(id: UUID(), transcriptPath: path, assistantDisplayName: "Claude Code")
            XCTAssertNil(request.claudeConfigRoot, path)
        }
    }

    private func makePlanFixture(_ name: String, transcriptText: String) throws -> (configRoot: String, transcript: String) {
        let configRoot = try makeConfigDir(name)
        let projectsDir = configRoot + "/projects/-Users-x-proj"
        try FileManager.default.createDirectory(atPath: projectsDir, withIntermediateDirectories: true)
        let transcriptPath = projectsDir + "/session.jsonl"
        try transcriptText.write(toFile: transcriptPath, atomically: true, encoding: .utf8)
        return (configRoot, transcriptPath)
    }

    func testFindPlanPathResolvesAgainstAccountConfigRoot() throws {
        let fixture = try makePlanFixture(
            "claude-work",
            transcriptText: #"{"text":"Wrote plan to claude-work/plans/my-plan-1.md"}"#
        )
        let plansDir = fixture.configRoot + "/plans"
        try FileManager.default.createDirectory(atPath: plansDir, withIntermediateDirectories: true)
        let planPath = plansDir + "/my-plan-1.md"
        try "the plan".write(toFile: planPath, atomically: true, encoding: .utf8)

        XCTAssertEqual(
            InteractionRequest.findPlanPath(inTranscript: fixture.transcript, configRoot: fixture.configRoot),
            planPath
        )
        // The transcript must lie under the account's projects folder.
        XCTAssertNil(InteractionRequest.findPlanPath(
            inTranscript: fixture.transcript,
            configRoot: try makeConfigDir("other-account")
        ))
    }

    func testPlanSymlinkedOutsideTheAccountIsNotRead() throws {
        let fixture = try makePlanFixture(
            "claude-work",
            transcriptText: #"{"text":"Wrote plan to claude-work/plans/evil-plan.md"}"#
        )
        let secret = tempDir.appendingPathComponent("secret.txt")
        try "secret".write(to: secret, atomically: true, encoding: .utf8)
        let plansDir = fixture.configRoot + "/plans"
        try FileManager.default.createDirectory(atPath: plansDir, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            atPath: plansDir + "/evil-plan.md",
            withDestinationPath: secret.path
        )
        try saveAccount(configDir: fixture.configRoot)

        XCTAssertNil(InteractionRequest.findPlanPath(inTranscript: fixture.transcript, configRoot: fixture.configRoot))
        let request = InteractionRequest(
            id: UUID(),
            toolName: "ExitPlanMode",
            transcriptPath: fixture.transcript,
            assistantDisplayName: "Claude Code"
        )
        XCTAssertNil(request.planFileContent)
    }

    func testPlanFileContentReadsTheVerifiedAccountPlan() throws {
        let fixture = try makePlanFixture(
            "claude-work",
            transcriptText: #"{"text":"Wrote plan to claude-work/plans/my-plan-1.md"}"#
        )
        let plansDir = fixture.configRoot + "/plans"
        try FileManager.default.createDirectory(atPath: plansDir, withIntermediateDirectories: true)
        try "  the plan \n".write(toFile: plansDir + "/my-plan-1.md", atomically: true, encoding: .utf8)
        try saveAccount(configDir: fixture.configRoot)

        let request = InteractionRequest(
            id: UUID(),
            toolName: "ExitPlanMode",
            transcriptPath: fixture.transcript,
            assistantDisplayName: "Claude Code"
        )
        XCTAssertEqual(request.planFileContent, "the plan")
    }

    func testPlanTextInToolInputWins() {
        let request = InteractionRequest(
            id: UUID(),
            toolName: "ExitPlanMode",
            toolInput: ["plan": AnyCodable("1. Inspect")],
            transcriptPath: "/nowhere/projects/p/s.jsonl",
            assistantDisplayName: "Claude Code"
        )
        XCTAssertEqual(request.planFileContent, "1. Inspect")
    }

    func testReadLatestPlanFileScopedToConfigRoot() throws {
        let configRoot = try makeConfigDir("claude-work")
        let plansDir = configRoot + "/plans"
        try FileManager.default.createDirectory(atPath: plansDir, withIntermediateDirectories: true)
        try "account plan".write(toFile: plansDir + "/plan.md", atomically: true, encoding: .utf8)

        XCTAssertEqual(
            InteractionRequest.readLatestPlanFile(transcriptPath: nil, configRoot: configRoot),
            "account plan"
        )
    }

    func testReadLatestPlanFileUsesThePlansFolderNextToTheTranscript() throws {
        let fixture = try makePlanFixture("claude-work", transcriptText: "{}")
        let projectPlans = fixture.configRoot + "/projects/-Users-x-proj/plans"
        try FileManager.default.createDirectory(atPath: projectPlans, withIntermediateDirectories: true)
        try "project plan".write(toFile: projectPlans + "/plan.md", atomically: true, encoding: .utf8)
        // A plan of another project is never picked, whatever the cwd says.
        let otherPlans = fixture.configRoot + "/projects/-Users-x-other/plans"
        try FileManager.default.createDirectory(atPath: otherPlans, withIntermediateDirectories: true)
        try "other plan".write(toFile: otherPlans + "/newer.md", atomically: true, encoding: .utf8)

        XCTAssertEqual(
            InteractionRequest.readLatestPlanFile(transcriptPath: fixture.transcript, configRoot: fixture.configRoot),
            "project plan"
        )
    }
}
