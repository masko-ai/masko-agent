import XCTest
@testable import masko

final class RunningProcessesTests: XCTestCase {
    /// A matcher shape `RunningProcesses` does not read never matches, which
    /// would end every session of that agent.
    func testEveryPolicyMatcherIsUnderstood() {
        for policy in AgentSessionReconciliationPolicy.defaults {
            for matcher in policy.processMatchers {
                XCTAssertNotNil(RunningProcesses.parse(matcher), "\(policy.source): \(matcher)")
            }
        }
        XCTAssertNil(RunningProcesses.parse(["-i", "claude"]))
        XCTAssertNil(RunningProcesses.parse(["claude"]))
    }

    func testMatchesLikePgrep() throws {
        let marker = "masko-test-\(UUID().uuidString)"
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sh")
        // `exec -a` gives the child an argv[0] with a folder, as node-hosted agents have.
        child.arguments = ["-c", "exec -a /opt/\(marker)/bin/agentname /bin/sleep 30"]
        try child.run()
        defer { child.terminate() }

        var processes = RunningProcesses.snapshot()
        for _ in 0..<50 where processes.firstMatch(["-x", "agentname"]) == nil {
            Thread.sleep(forTimeInterval: 0.02)
            processes = RunningProcesses.snapshot()
        }

        // -x: the whole base name of argv[0], not a part of it.
        XCTAssertEqual(processes.firstMatch(["-x", "agentname"])?.pid, child.processIdentifier)
        XCTAssertNil(processes.firstMatch(["-x", "agentnam"]))
        XCTAssertNil(processes.firstMatch(["-x", marker]))
        // -f: anywhere in the arguments, as an extended regular expression.
        XCTAssertEqual(processes.firstMatch(["-f", "\(marker)/bin/agentname 30"])?.pid, child.processIdentifier)
        XCTAssertEqual(processes.firstMatch(["-f", "\(marker).bin/agent(name|title)"])?.pid, child.processIdentifier)
        XCTAssertNil(processes.firstMatch(["-f", "\(marker)/bin/agentname 31"]))
        // Like pgrep, never this process or its ancestors.
        XCTAssertFalse(processes.entries.contains { $0.pid == getpid() || $0.pid == getppid() })
    }

    func testWatchRemembersTheMatchUntilItsProcessStops() throws {
        let marker = "masko-test-\(UUID().uuidString)"
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sh")
        child.arguments = ["-c", "exec -a \(marker) /bin/sleep 30"]
        try child.run()
        defer { if child.isRunning { child.terminate() } }

        let hermes = AgentSessionReconciliationPolicy(
            source: .hermes,
            staleAfter: 3600,
            processMatchers: [["-x", marker]]
        )
        let absent = AgentSessionReconciliationPolicy(
            source: .kimiCode,
            staleAfter: 3600,
            processMatchers: [["-x", "nothing-\(marker)"]]
        )
        let watch = AgentProcessWatch()
        var running: Set<AgentSource> = []
        for _ in 0..<50 where running.isEmpty {
            Thread.sleep(forTimeInterval: 0.05)
            running = watch.runningSources(among: [hermes, absent])
        }
        XCTAssertEqual(running, [.hermes])
        XCTAssertEqual(watch.runningSources(among: [hermes, absent]), [.hermes])

        child.terminate()
        child.waitUntilExit()
        XCTAssertEqual(watch.runningSources(among: [hermes, absent]), [])
    }
}
