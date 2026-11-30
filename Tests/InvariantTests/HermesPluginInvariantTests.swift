import Foundation
import XCTest

/// Invariants I23 to I26 live in the bundled Hermes plugin (Python). Their
/// checks are Python unittests on the real module with its network calls
/// replaced (Python/test_hermes_plugin_invariants.py); this runs them.
final class HermesPluginInvariantTests: PropertySuite {
    func testI23_I24_I25_I26_HermesPluginInvariants() throws {
        let script = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Python/test_hermes_plugin_invariants.py")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["python3", "-I", script.path]
        // An empty home: the plugin reads ~/.masko-agent and ~/.hermes, and
        // must not reach a running Masko Agent or the relay (the script also
        // sets this itself when run alone).
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("hermes-home-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        var environment = ProcessInfo.processInfo.environment
        for name in ["MASKO_AGENT_API_TOKEN", "MASKO_AGENT_URL", "MASKO_AGENT_PORT", "MASKO_RELAY_URL", "MASKO_RELAY_KEY"] {
            environment.removeValue(forKey: name)
        }
        environment["HOME"] = home.path
        environment["HERMES_HOME"] = home.appendingPathComponent(".hermes").path
        process.environment = environment
        // A file, not a pipe: a full pipe would block the checks.
        let log = FileManager.default.temporaryDirectory.appendingPathComponent("hermes-plugin-\(UUID().uuidString).log")
        FileManager.default.createFile(atPath: log.path, contents: nil)
        defer { try? FileManager.default.removeItem(at: log) }
        let output = try FileHandle(forWritingTo: log)
        defer { try? output.close() }
        process.standardOutput = output
        process.standardError = output
        do {
            try process.run()
        } catch {
            throw XCTSkip("python3 is not available: \(error)")
        }
        let deadline = Date().addingTimeInterval(240)
        while process.isRunning, Date() < deadline {
            Thread.sleep(forTimeInterval: 0.1)
        }
        if process.isRunning {
            process.terminate()
            process.waitUntilExit()
            XCTFail("the plugin checks did not finish in 240 s")
        }
        let text = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
        if process.terminationStatus == 127 || text.contains("No such file or directory") && text.contains("python3") {
            throw XCTSkip("python3 is not available")
        }
        XCTAssertEqual(process.terminationStatus, 0, text)
    }
}
