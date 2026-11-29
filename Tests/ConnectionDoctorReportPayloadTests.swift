import XCTest
@testable import masko

@MainActor
final class ConnectionDoctorReportPayloadTests: XCTestCase {
    func testReportKeepsOnlyMaskoHooks() {
        let hooks: [String: Any] = [
            "PreToolUse": [
                ["matcher": "*", "hooks": [
                    ["type": "command", "command": "~/.masko-agent/hooks/hook-sender"],
                    ["type": "command", "command": "secret-tool --token abc"],
                ]],
                ["matcher": "Bash", "hooks": [["type": "command", "command": "other-tool"]]],
            ],
            "Stop": [["hooks": [["type": "command", "command": "notify-me"]]]],
        ]

        let kept = ConnectionDoctor.maskoHooksOnly(hooks)

        XCTAssertEqual(Array(kept.keys), ["PreToolUse"])
        let groups = try? XCTUnwrap(kept["PreToolUse"] as? [[String: Any]])
        XCTAssertEqual(groups?.count, 1)
        let commands = (groups?.first?["hooks"] as? [[String: Any]])?.compactMap { $0["command"] as? String }
        XCTAssertEqual(commands, ["~/.masko-agent/hooks/hook-sender"])
    }

    func testReportReplacesHomeFoldersInEveryString() {
        let home = NSHomeDirectory()
        let redacted = ConnectionDoctor.redactedForReport([
            "log": ["opened \(home)/project/file.swift", "other /Users/someone/notes.txt"],
            "nested": ["path": "\(home)/.claude/settings.json"],
            "count": 3,
        ]) as? [String: Any]

        XCTAssertEqual(redacted?["log"] as? [String], ["opened ~/project/file.swift", "other /Users/~/notes.txt"])
        XCTAssertEqual((redacted?["nested"] as? [String: Any])?["path"] as? String, "~/.claude/settings.json")
        XCTAssertEqual(redacted?["count"] as? Int, 3)
    }

    func testReportPayloadIncludesFullMascotGraph() async throws {
        let config = MaskoAnimationConfig(
            version: "1.0-old-claude-template",
            name: "Old Claude Template",
            initialNode: "idle",
            autoPlay: true,
            nodes: [
                MaskoAnimationNode(
                    id: "idle",
                    name: "Idle",
                    transparentThumbnailUrl: "https://assets.masko.ai/idle.png"
                ),
                MaskoAnimationNode(
                    id: "working",
                    name: "Working",
                    transparentThumbnailUrl: "https://assets.masko.ai/working.png"
                ),
            ],
            edges: [
                MaskoAnimationEdge(
                    id: "idle-to-working",
                    source: "idle",
                    target: "working",
                    isLoop: false,
                    duration: 1,
                    conditions: [
                        MaskoAnimationCondition(input: "claudeCode::isWorking", value: .bool(true)),
                    ],
                    conditionGroups: nil,
                    videos: MaskoAnimationVideos(
                        webm: "https://assets.masko.ai/idle-working.webm",
                        hevc: "https://assets.masko.ai/idle-working.mov"
                    ),
                    priority: nil,
                    speed: nil,
                    sound: nil,
                    movement: nil
                ),
            ],
            inputs: [
                MaskoAnimationInput(
                    name: "claudeCode::isWorking",
                    type: "boolean",
                    defaultValue: .bool(false),
                    system: true
                ),
            ],
            physics: nil
        )
        let mascot = SavedMascot(
            id: UUID(),
            name: "Old Claude Template",
            config: config,
            addedAt: Date(timeIntervalSince1970: 0),
            templateSlug: nil,
            listingId: nil,
            mascotVersion: nil,
            marketplaceReleaseContentHash: nil,
            previewVideoUrl: nil
        )
        let doctor = ConnectionDoctor(
            localServer: LocalServer(),
            notifications: DoctorNotificationReaderStub(),
            sessions: DoctorSessionReaderStub(),
            mascotStore: DoctorMascotReaderStub(mascots: [mascot])
        )

        let payload = doctor.buildReportPayload()
        XCTAssertNotNil(try? JSONSerialization.data(withJSONObject: payload))

        let mascots = try XCTUnwrap(payload["mascots"] as? [[String: Any]])
        let first = try XCTUnwrap(mascots.first)
        XCTAssertEqual(first["name"] as? String, "Old Claude Template")

        let graph = try XCTUnwrap(first["graph"] as? [String: Any])
        XCTAssertEqual(graph["name"] as? String, "Old Claude Template")

        let edges = try XCTUnwrap(graph["edges"] as? [[String: Any]])
        XCTAssertEqual(edges.first?["id"] as? String, "idle-to-working")
        XCTAssertNotNil(edges.first?["videos"] as? [String: Any])
    }

    /// Integration ids must stay the ids of the system apps that own them, or
    /// the doctor would silently stop checking an integration.
    func testIntegrationIdsMatchTheirSystemApps() {
        let systemApps: [any MaskoSystemApp] = [
            AgentSystemApp(spec: .claudeCode),
            AgentSystemApp(spec: .codex),
            AgentSystemApp(spec: .cursor),
            AgentSystemApp(spec: .kimiCode),
            AgentSystemApp(spec: .grokBuild),
            AgentSystemApp(spec: .openCode),
            AgentSystemApp(spec: .hermes),
        ]
        XCTAssertEqual(
            AgentConnectionTarget.allCases.map(\.rawValue),
            systemApps.map(\.id)
        )
    }
}

@MainActor
private final class DoctorNotificationReaderStub: ConnectionDoctorNotificationReading {
    func totalCount() -> Int { 0 }
    func latest() -> NotificationMessage? { nil }
}

@MainActor
private final class DoctorSessionReaderStub: ConnectionDoctorSessionReading {
    var activeSessionCount: Int { 0 }
}

@MainActor
private final class DoctorMascotReaderStub: ConnectionDoctorMascotReading {
    let mascots: [SavedMascot]

    init(mascots: [SavedMascot]) {
        self.mascots = mascots
    }
}

final class HookProgramNameTests: XCTestCase {
    func testOnlyTheProgramNameIsKeptNeverItsArguments() {
        XCTAssertEqual(ConnectionDoctor.hookProgramName("/usr/local/bin/node ~/hooks/lint.js --fix"), "node")
        XCTAssertEqual(ConnectionDoctor.hookProgramName("~/bin/notify.sh"), "notify.sh")
        XCTAssertEqual(
            ConnectionDoctor.hookProgramName("curl -X POST https://hooks.slack.com/services/T0/B0/SECRET"),
            "curl"
        )
        XCTAssertEqual(ConnectionDoctor.hookProgramName("bash -c 'echo $TOKEN'"), "bash")
        XCTAssertEqual(ConnectionDoctor.hookProgramName("TOKEN=abc123 run"), "other")
        XCTAssertEqual(ConnectionDoctor.hookProgramName(""), "other")
    }
}
