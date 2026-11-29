import XCTest
@testable import masko

/// The launch step of the local MCP: the bridge binary is copied in place,
/// and only connected agents get the MCP entry.
final class MascotMCPBridgeInstallerTests: XCTestCase {
    private var home: URL!

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent("mcp-bridge-install-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: home)
    }

    func testTheBridgeIsCopiedAndMadeExecutable() throws {
        let source = home.appendingPathComponent("built-bridge")
        try Data("#!/bin/sh\necho hi\n".utf8).write(to: source)
        let destination = home.appendingPathComponent(".masko-agent/bin/masko-agent-mcp").path
        try MascotMCPBridgeInstaller.ensureBinaryExists(bridgePath: destination, source: source)
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: destination))
        XCTAssertEqual(FileManager.default.contents(atPath: destination), try Data(contentsOf: source))
        XCTAssertEqual(ConnectionDoctor.checkMCPBridge(path: destination).status, .ok)
    }

    func testAMissingBundledBridgeIsAPackagingError() {
        XCTAssertThrowsError(try MascotMCPBridgeInstaller.ensureBinaryExists(bridgePath: home.path + "/x", source: nil))
        XCTAssertEqual(ConnectionDoctor.checkMCPBridge(path: home.path + "/x").status, .warning)
    }

    func testOnlyConnectedAgentsAreRegistered() throws {
        let registrar = MascotMCPRegistrar(
            homeDirectory: home.path,
            environment: [:],
            bridgePath: "/opt/masko/bin/masko-agent-mcp",
            requiresInstalledBridge: false,
            claudeExecutable: { nil },
            runCommand: { _, _ in 0 }
        )
        let errors = MascotMCPBridgeInstaller.registerConnectedAgents(registrar: registrar) { $0 == .cursor }
        XCTAssertEqual(errors, [])
        XCTAssertTrue(try registrar.isMascotMCPRegistered(for: .cursor))
        XCTAssertFalse(try registrar.isMascotMCPRegistered(for: .claudeCode))
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.path + "/.claude.json"))
    }
}
