import XCTest
@testable import masko

/// Each local Masko MCP tool: argument checks, what it asks the app for,
/// and what it tells the agent.
@MainActor
final class MaskoMCPToolboxTests: XCTestCase {
    private var host: FakeMaskoMCPHost!
    private var toolbox: MaskoMCPToolbox!

    override func setUp() async throws {
        host = FakeMaskoMCPHost()
        toolbox = MaskoMCPToolbox(host: host)
    }

    private func call(_ name: String, _ arguments: [String: Any] = [:], clientName: String? = nil) async throws -> MaskoMCPToolResult {
        let result = await toolbox.call(name: name, arguments: arguments, clientName: clientName)
        return try XCTUnwrap(result)
    }

    // MARK: - Status and diagnostics

    func testGetStatusSummarisesAndCarriesTheStructuredStatus() async throws {
        let result = try await call("get_status")
        XCTAssertFalse(result.isError)
        XCTAssertTrue(result.text.hasPrefix("Masko Agent 0.1.0, Ko (shown), connected: Claude Code, server running on port 46832."), result.text)
        let structured = try XCTUnwrap(result.structured)
        XCTAssertEqual(structured["mascot_shown"] as? Bool, true)
        XCTAssertEqual(structured["server_port"] as? Int, 46832)
        XCTAssertEqual((structured["mascot"] as? [String: Any])?["canvas_id"] as? String, "c-ko")
        XCTAssertEqual((structured["agents"] as? [[String: Any]])?.count, 2)
    }

    func testGetDiagnosticsReturnsTheDoctorText() async throws {
        host.diagnostics = "1 error(s)\n[error] Port file: missing"
        let result = try await call("get_diagnostics")
        XCTAssertEqual(result.text, "1 error(s)\n[error] Port file: missing")
    }

    func testDoctorTextPutsProblemsFirst() {
        let text = ConnectionDoctor.textReport([
            .init(id: "a", name: "Server", status: .ok, message: "running", canAutoFix: false),
            .init(id: "b", name: "Codex hooks", status: .warning, message: "old", canAutoFix: true),
            .init(id: "c", name: "Port file", status: .error, message: "missing", canAutoFix: false),
        ])
        XCTAssertEqual(text.components(separatedBy: "\n"), [
            "1 error(s), 1 warning(s), 1 ok.",
            "[error] Port file: missing",
            "[warning] Codex hooks: old (Repair connections fixes this)",
            "[ok] Server: running",
        ])
    }

    // MARK: - Mascots

    func testListMascots() async throws {
        host.mascotList = [MaskoMCPMascot(id: "A", name: "Ko", origin: "public_release", canvasId: "c", active: true)]
        let result = try await call("list_mascots")
        XCTAssertTrue(result.text.hasPrefix("1 mascot(s) installed."))
        XCTAssertEqual((result.structured?["mascots"] as? [[String: Any]])?.first?["name"] as? String, "Ko")
    }

    func testUseMascotNeedsAKnownId() async throws {
        let id = UUID()
        host.knownIds = [id]
        let r1 = try await call("use_mascot", ["id": id.uuidString])
        XCTAssertFalse(r1.isError)
        let r2 = try await call("use_mascot", ["id": UUID().uuidString])
        XCTAssertTrue(r2.isError)
        let r3 = try await call("use_mascot", ["id": "Ko"])
        XCTAssertTrue(r3.isError)
        XCTAssertEqual(host.usedIds.count, 2)
    }

    func testRemoveMascotSaysWhoTookItsPlace() async throws {
        host.removeResult = .removed(
            name: "Mango",
            newActive: MaskoMCPMascot(id: "B", name: "Ko", origin: "public_release", canvasId: nil, active: true)
        )
        let result = try await call("remove_mascot", ["id": UUID().uuidString])
        XCTAssertEqual(result.text, "Removed Mango. Ko is on the desk now.")
        host.removeResult = .notFound
        let r4 = try await call("remove_mascot", ["id": UUID().uuidString])
        XCTAssertTrue(r4.isError)
    }

    func testAddMascotParsesTheLinkAndDefaultsToActive() async throws {
        host.addResult = .added(MaskoMCPMascot(id: "C", name: "Mango", origin: "app_link", canvasId: "c1", active: true), isNew: true)
        let result = try await call("add_mascot", [
            "link": "https://api.masko.ai/v1/canvases/c1/delivery?key=masko_app_abc&target=web",
        ])
        XCTAssertFalse(result.isError)
        XCTAssertTrue(result.text.hasPrefix("Added Mango. It is on the desk."), result.text)
        let (link, makeActive) = try XCTUnwrap(host.addedLinks.first)
        XCTAssertTrue(makeActive)
        XCTAssertEqual(link, .appLink(canvasId: "c1", link: URL(string: "https://api.masko.ai/v1/canvases/c1/delivery?key=masko_app_abc")!))
    }

    func testAddMascotWithAnUpdateAndMakeActiveFalse() async throws {
        host.addResult = .added(MaskoMCPMascot(id: "C", name: "Mango", origin: "public_release", canvasId: "c1", active: false), isNew: false)
        let result = try await call("add_mascot", ["link": "c1", "make_active": false])
        XCTAssertTrue(result.text.hasPrefix("Updated Mango."), result.text)
        XCTAssertEqual(host.addedLinks.first?.0, .publicCanvas(canvasId: "c1"))
        XCTAssertEqual(host.addedLinks.first?.1, false)
    }

    func testAddMascotRefusesBadLinksBeforeAskingTheApp() async throws {
        for link in ["", "https://evil.example/v1/public/canvases/c1/delivery", "https://masko.ai/api/v1/canvases/c1/delivery"] {
            let result = try await call("add_mascot", ["link": link])
            XCTAssertTrue(result.isError, link)
        }
        let r5 = try await call("add_mascot", [:])
        XCTAssertTrue(r5.isError)
        XCTAssertTrue(host.addedLinks.isEmpty)
    }

    func testAddMascotPassesTheAppsFailure() async throws {
        host.addResult = .failed("This canvas has no public release.")
        let result = try await call("add_mascot", ["link": "c1"])
        XCTAssertTrue(result.isError)
        XCTAssertEqual(result.text, "This canvas has no public release.")
    }

    // MARK: - Showing and talking

    func testShowAndHideMascot() async throws {
        let r6 = try await call("show_mascot")
        XCTAssertEqual(r6.text, "The mascot is on the desk.")
        host.shownChanges = false
        let r7 = try await call("hide_mascot")
        XCTAssertEqual(r7.text, "The mascot was already hidden.")
        XCTAssertEqual(host.shownCalls, [true, false])
    }

    func testSayClampsSecondsAndChecksTheText() async throws {
        let r8 = try await call("say", ["text": " Build done ", "seconds": 500])
        XCTAssertFalse(r8.isError)
        XCTAssertEqual(host.said.first?.0, "Build done")
        XCTAssertEqual(host.said.first?.1, 60)
        _ = try await call("say", ["text": "Hi"])
        XCTAssertEqual(host.said.last?.1, 6)
        let r9 = try await call("say", ["text": "  "])
        XCTAssertTrue(r9.isError)
        let r10 = try await call("say", ["text": String(repeating: "a", count: 281)])
        XCTAssertTrue(r10.isError)
        host.sayAccepted = false
        let r11 = try await call("say", ["text": "Hi"])
        XCTAssertTrue(r11.isError)
    }

    func testAskPassesOptionsAndClampsTheTimeout() async throws {
        host.askResult = .answered("Blue")
        let result = try await call("ask", ["question": "Which color?", "options": ["Blue", " ", "Red"], "timeout_seconds": 1])
        XCTAssertEqual(result.text, "Blue")
        XCTAssertEqual(result.structured?["answered"] as? Bool, true)
        let asked = try XCTUnwrap(host.asked.first)
        XCTAssertEqual(asked.options, ["Blue", "Red"])
        XCTAssertEqual(asked.timeout, 10)
        _ = try await call("ask", ["question": "Ok?"])
        XCTAssertEqual(host.asked.last?.timeout, 120)
    }

    func testAskReportsNoAnswerAndRefusesBadArguments() async throws {
        host.askResult = .noAnswer
        let r12 = try await call("ask", ["question": "Ok?"])
        XCTAssertEqual(r12.text, "no answer")
        host.askResult = .dismissed
        let r13 = try await call("ask", ["question": "Ok?"])
        XCTAssertTrue(r13.text.hasPrefix("no answer"))
        host.askResult = .unavailable("The mascot is hidden")
        let r14 = try await call("ask", ["question": "Ok?"])
        XCTAssertTrue(r14.isError)
        let r15 = try await call("ask", [:])
        XCTAssertTrue(r15.isError)
        let r16 = try await call("ask", ["question": "Ok?", "options": "Yes"])
        XCTAssertTrue(r16.isError)
        let r17 = try await call("ask", ["question": "Ok?", "options": ["1", "2", "3", "4", "5", "6", "7"]])
        XCTAssertTrue(r17.isError)
    }

    // MARK: - Agents

    func testListAgents() async throws {
        host.agentList = [MaskoMCPAgent(id: "codex", name: "Codex", status: "not_installed")]
        let result = try await call("list_agents")
        XCTAssertEqual((result.structured?["agents"] as? [[String: Any]])?.first?["status"] as? String, "not_installed")
    }

    func testConnectAndDisconnectAcceptIdsAndNames() async throws {
        let r18 = try await call("connect_agent", ["agent": "Claude Code"])
        XCTAssertFalse(r18.isError)
        host.agentOutcome = .disconnected
        let r19 = try await call("disconnect_agent", ["agent": "kimi"])
        XCTAssertFalse(r19.isError)
        XCTAssertEqual(host.agentCalls.map(\.0), [.claudeCode, .kimiCode])
        XCTAssertEqual(host.agentCalls.map(\.1), [true, false])
        let r20 = try await call("connect_agent", ["agent": "vim"])
        XCTAssertTrue(r20.isError)
        host.agentOutcome = .notInstalled
        let r21 = try await call("connect_agent", ["agent": "grok-build"])
        XCTAssertTrue(r21.isError)
        host.agentOutcome = .failed("disk full")
        let r22 = try await call("connect_agent", ["agent": "codex"])
        XCTAssertTrue(r22.text.contains("disk full"))
    }

    func testAgentNamesMapToTargets() {
        XCTAssertEqual(MaskoMCPToolbox.agentTarget("open_code"), .openCode)
        XCTAssertEqual(MaskoMCPToolbox.agentTarget("OpenCode"), .openCode)
        XCTAssertEqual(MaskoMCPToolbox.agentTarget("grok"), .grokBuild)
        XCTAssertEqual(MaskoMCPToolbox.agentTarget("hermes"), .hermes)
        XCTAssertNil(MaskoMCPToolbox.agentTarget(42))
    }

    func testUnknownToolIsNil() async {
        let result = await toolbox.call(name: "nope", arguments: [:])
        XCTAssertNil(result)
    }
}
