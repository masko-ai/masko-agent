import XCTest
@testable import masko

/// Tests for the hardened, never-clobber settings install path.
///
/// The core guarantee: masko must never overwrite a Claude/Codex settings file
/// it could not safely read, must write atomically, and must not churn the file
/// when nothing changed. A read failure that silently returned `{}` used to let
/// `install()` wipe the user's entire config.
final class HookInstallerSafetyTests: XCTestCase {
    private var dir: URL!
    private var path: String { dir.appendingPathComponent("settings.json").path }

    override func setUp() {
        super.setUp()
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("HookInstallerSafetyTests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
        dir = nil
        super.tearDown()
    }

    // MARK: - readSettings: missing vs unreadable

    func testReadSettingsReturnsEmptyWhenFileMissing() throws {
        let settings = try HookInstaller.readSettings(settingsPath: path)
        XCTAssertTrue(settings.isEmpty, "a missing settings file is safe to start fresh")
    }

    func testReadSettingsReturnsEmptyWhenFileEmpty() throws {
        FileManager.default.createFile(atPath: path, contents: Data())
        let settings = try HookInstaller.readSettings(settingsPath: path)
        XCTAssertTrue(settings.isEmpty, "an empty file is treated as fresh, not corrupt")
    }

    func testReadSettingsParsesValidJSON() throws {
        try Data(#"{"model":"opus","hooks":{}}"#.utf8).write(to: URL(fileURLWithPath: path))
        let settings = try HookInstaller.readSettings(settingsPath: path)
        XCTAssertEqual(settings["model"] as? String, "opus")
    }

    func testReadSettingsThrowsOnCorruptFileInsteadOfClobbering() throws {
        // Clearly-malformed JSON the file exists but cannot be parsed.
        let corrupt = "{ this is not valid json "
        try Data(corrupt.utf8).write(to: URL(fileURLWithPath: path))
        XCTAssertThrowsError(try HookInstaller.readSettings(settingsPath: path)) { error in
            guard case HookInstaller.InstallError.settingsUnreadable = error else {
                return XCTFail("expected settingsUnreadable, got \(error)")
            }
        }
        // Crucially, the original file is untouched (we never wrote over it).
        let raw = try String(contentsOfFile: path, encoding: .utf8)
        XCTAssertEqual(raw, corrupt, "a corrupt file must not be modified")
    }

    // MARK: - writeSettings: atomic, backup, no-op

    /// Masko for Mac's hooks, current and legacy, as it writes them.
    private let maskoForMacCommand = NSHomeDirectory() + "/.masko-desktop/hooks/hook-sender --source claude-code"
    private let maskoForMacLegacyCommand = "~/.masko-desktop/hooks/hook-sender.sh"

    func testInstallReplacesOnlyOurEntryAndKeepsMaskoForMacAndOtherHooks() throws {
        let other: [String: Any] = ["type": "command", "command": "/company/policy-check", "timeout": 9]
        let maskoForMac: [String: Any] = ["matcher": "", "hooks": [["type": "command", "command": maskoForMacCommand]]]
        let mixed: [String: Any] = [
            "matcher": "Bash", "hooks": [
                ["type": "command", "command": maskoForMacLegacyCommand], other
            ]
        ]
        let original: [String: Any] = ["model": "opus", "hooks": [
            "PreToolUse": [mixed, maskoForMac, HookInstaller.hookEntry(for: HookInstaller.claude, event: "PreToolUse")],
            "CustomEvent": [["hooks": [other]]]
        ]]
        let merged = HookInstaller.installingHooks(in: original, agent: HookInstaller.claude)
        let hooks = try XCTUnwrap(merged["hooks"] as? [String: Any])
        let pre = try XCTUnwrap(hooks["PreToolUse"] as? [[String: Any]])
        XCTAssertEqual(pre.count, 3, "Masko for Mac's entries stay, ours is not duplicated")
        XCTAssertTrue(NSDictionary(dictionary: pre[0]).isEqual(to: mixed))
        XCTAssertTrue(NSDictionary(dictionary: pre[1]).isEqual(to: maskoForMac))
        let ours = try XCTUnwrap((pre[2]["hooks"] as? [[String: Any]])?.first)
        XCTAssertEqual(ours["command"] as? String, HookInstaller.binaryPath + " --source claude-code")
        XCTAssertEqual(merged["model"] as? String, "opus")
        XCTAssertNotNil(hooks["CustomEvent"])
        let permissions = try XCTUnwrap(hooks["PermissionRequest"] as? [[String: Any]])
        XCTAssertEqual(permissions.count, 1)
        let permission = try XCTUnwrap((permissions[0]["hooks"] as? [[String: Any]])?.first)
        XCTAssertNil(permission["async"], "permission requests must remain blocking")
        let again = HookInstaller.installingHooks(in: merged, agent: HookInstaller.claude)
        XCTAssertTrue(NSDictionary(dictionary: merged).isEqual(to: again), "install must be idempotent")
    }

    func testUninstallKeepsMaskoForMacHooks() throws {
        let maskoForMac: [String: Any] = ["matcher": "", "hooks": [["type": "command", "command": maskoForMacCommand]]]
        let settings: [String: Any] = ["hooks": [
            "Stop": [maskoForMac, HookInstaller.hookEntry(for: HookInstaller.claude, event: "Stop")]
        ]]
        try HookInstaller.writeSettings(settings, settingsPath: path)
        let agent = HookInstaller.claudeConfig(configDir: dir.path)
        try HookInstaller.uninstall(agent: agent)

        let back = try HookInstaller.readSettings(settingsPath: path)
        let stop = try XCTUnwrap((back["hooks"] as? [String: Any])?["Stop"] as? [[String: Any]])
        XCTAssertEqual(stop.count, 1)
        XCTAssertTrue(NSDictionary(dictionary: stop[0]).isEqual(to: maskoForMac))
    }

    func testInstallTakesOutMaskoWorktreeHooksAndKeepsOthers() throws {
        let ours = HookInstaller.hookEntry(for: HookInstaller.claude, event: "WorktreeCreate")
        let theirs: [String: Any] = ["hooks": [["type": "command", "command": "/usr/local/bin/make-worktree"]]]
        let original: [String: Any] = ["hooks": [
            "WorktreeCreate": [ours, theirs],
            "WorktreeRemove": [HookInstaller.hookEntry(for: HookInstaller.claude, event: "WorktreeRemove")]
        ]]

        let merged = HookInstaller.installingHooks(in: original, agent: HookInstaller.claude)
        let hooks = try XCTUnwrap(merged["hooks"] as? [String: Any])
        let create = try XCTUnwrap(hooks["WorktreeCreate"] as? [[String: Any]])
        XCTAssertEqual(create.count, 1)
        XCTAssertTrue(NSDictionary(dictionary: create[0]).isEqual(to: theirs))
        XCTAssertNil(hooks["WorktreeRemove"])
        XCTAssertFalse(HookInstaller.claude.events.contains("WorktreeCreate"))
    }

    func testBinaryLivesInMaskoAgentsOwnFolder() {
        XCTAssertEqual(HookInstaller.binaryPath, NSHomeDirectory() + "/.masko-agent/hooks/hook-sender")
    }

    func testOwnershipMatchesOnlyMaskoAgentsBinary() {
        for command in [HookInstaller.binaryPath, HookInstaller.binaryPath + " --source codex-cli"] {
            XCTAssertTrue(HookInstaller.isCurrentCommand(command))
        }
        for command in [
            maskoForMacCommand,
            NSHomeDirectory() + "/.masko-desktop/hooks/hook-sender",
            maskoForMacLegacyCommand,
            HookInstaller.binaryPath + ".sh",
            HookInstaller.binaryPath + "-other --source claude-code",
            "/other/hook-sender",
            "echo " + HookInstaller.binaryPath,
        ] {
            XCTAssertFalse(HookInstaller.isCurrentCommand(command), command)
        }
        XCTAssertFalse(HookInstaller.isCurrentCommand(nil))
    }

    func testDirectHookInstallPreservesMaskoForMacPolicyAndVersion() throws {
        let maskoForMacCursor = NSHomeDirectory() + "/.masko-desktop/hooks/hook-sender --source cursor"
        let original: [String: Any] = ["version": 1, "hooks": ["preToolUse": [
            ["command": maskoForMacCursor],
            ["command": "/company/policy-check"]
        ]]]
        let merged = HookInstaller.installingHooks(in: original, agent: HookInstaller.cursor)
        let hooks = try XCTUnwrap(merged["hooks"] as? [String: Any])
        let pre = try XCTUnwrap(hooks["preToolUse"] as? [[String: Any]])
        XCTAssertEqual(pre.count, 3)
        XCTAssertEqual(pre[0]["command"] as? String, maskoForMacCursor)
        XCTAssertEqual(pre[1]["command"] as? String, "/company/policy-check")
        XCTAssertEqual(pre[2]["command"] as? String, HookInstaller.binaryPath + " --source cursor")
        XCTAssertEqual(merged["version"] as? Int, 1)
    }

    func testWriteSettingsCreatesFileAndIsReadableBack() throws {
        try HookInstaller.writeSettings(["a": 1, "hooks": [:]], settingsPath: path)
        let back = try HookInstaller.readSettings(settingsPath: path)
        XCTAssertEqual(back["a"] as? Int, 1)
    }

    func testWriteSettingsBacksUpPriorContentsBeforeOverwriting() throws {
        try Data(#"{"original":true}"#.utf8).write(to: URL(fileURLWithPath: path))
        try HookInstaller.writeSettings(["replaced": true], settingsPath: path)

        let backup = try String(contentsOfFile: path + ".masko-agent-bak", encoding: .utf8)
        XCTAssertTrue(backup.contains("original"), "prior contents are backed up before overwrite")
    }

    func testWriteSettingsIsNoOpWhenContentUnchanged() throws {
        try HookInstaller.writeSettings(["k": "v"], settingsPath: path)
        // No backup should be created on the first write of identical content.
        try? FileManager.default.removeItem(atPath: path + ".masko-agent-bak")

        let before = try FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date
        Thread.sleep(forTimeInterval: 0.01)
        try HookInstaller.writeSettings(["k": "v"], settingsPath: path)
        let after = try FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date

        XCTAssertEqual(before, after, "writing identical content must not rewrite the file")
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: path + ".masko-agent-bak"),
            "a no-op write must not churn a backup"
        )
    }

    func testWriteThenReadPreservesUnrelatedKeys() throws {
        // Simulate the merge contract: user's other settings survive a hook write.
        try HookInstaller.writeSettings(
            ["model": "opus", "env": ["X": "1"], "hooks": ["Stop": []]],
            settingsPath: path
        )
        let back = try HookInstaller.readSettings(settingsPath: path)
        XCTAssertEqual(back["model"] as? String, "opus")
        XCTAssertNotNil(back["env"], "unrelated user settings are preserved")
    }
}
