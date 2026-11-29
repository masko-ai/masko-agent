import Foundation
import XCTest
@testable import masko

final class MaskoDeveloperTimelineTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("masko-developer-timeline-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
        directory = nil
    }

    func testCanonicalEnvelopePreservesOrderingAndCausality() throws {
        let file = directory.appendingPathComponent("timeline.jsonl")
        var uptime = 100.0
        var ids = ["run-1", "event-1", "trace-1", "event-2"]
        let timeline = MaskoDeveloperTimeline(configuration: .init(
            enabled: true,
            directory: directory,
            fileURL: file,
            now: { Date(timeIntervalSince1970: 1_700_000_000) },
            uptime: {
                defer { uptime += 0.025 }
                return uptime
            },
            makeID: { ids.removeFirst() }
        ))

        let first = timeline.emit(
            .commandReceived,
            source: "surface-command-router",
            appId: "water",
            surfaceId: "reminder",
            details: ["prop_keys": .strings(["title"])]
        )
        _ = timeline.emit(
            .commandHandled,
            source: "surface-command-router",
            context: MaskoTimelineContext(
                traceId: first.traceId,
                parentEventId: first.eventId,
                operationId: "mount-operation"
            ),
            appId: "water",
            surfaceId: "reminder"
        )
        timeline.flush()

        let rows = try readRows(file)
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows[0]["schema_version"] as? Int, 1)
        XCTAssertEqual(rows[0]["seq"] as? Int, 1)
        XCTAssertEqual(rows[1]["seq"] as? Int, 2)
        XCTAssertEqual(rows[0]["event"] as? String, "command.received")
        XCTAssertEqual(rows[1]["event"] as? String, "command.handled")
        XCTAssertEqual(rows[0]["event_id"] as? String, "event-1")
        XCTAssertEqual(rows[0]["trace_id"] as? String, "trace-1")
        XCTAssertEqual(rows[1]["trace_id"] as? String, "trace-1")
        XCTAssertEqual(rows[1]["parent_event_id"] as? String, "event-1")
        XCTAssertEqual(rows[1]["operation_id"] as? String, "mount-operation")
        XCTAssertGreaterThanOrEqual(rows[1]["monotonic_ms"] as? Int ?? -1, 0)
    }

    func testSensitiveDetailsAreRedactedBeforeSerialization() throws {
        let file = directory.appendingPathComponent("timeline.jsonl")
        let timeline = MaskoDeveloperTimeline(configuration: .init(
            enabled: true,
            directory: directory,
            fileURL: file
        ))

        _ = timeline.emit(
            .mediaPreparationEvent,
            source: "media-preparation",
            level: .diagnostic,
            details: [
                "access_token": .string("secret"),
                "prompt": .string("private prompt"),
                "bundle_path": .string("/Users/person/private/index.html"),
                "nested": .object([
                    "videoUrl": .string("file:///Users/person/private/video.mov"),
                    "sourceURL": .string("https://example.test/signed?token=private"),
                    "items": .array([
                        .object(["bundlePath": .string("/Users/person/private/bundle")])
                    ])
                ]),
                "shell_command": .string("rm something"),
                "command": .string("exit"),
                "prop_keys": .strings(["title", "message"])
            ]
        )
        timeline.flush()

        let row = try XCTUnwrap(readRows(file).first)
        let details = try XCTUnwrap(row["details"] as? [String: Any])
        XCTAssertEqual(details["access_token"] as? String, "[redacted]")
        XCTAssertEqual(details["prompt"] as? String, "[redacted]")
        XCTAssertEqual(details["bundle_path"] as? String, "[redacted]")
        XCTAssertEqual(details["shell_command"] as? String, "[redacted]")
        XCTAssertEqual(details["command"] as? String, "exit")
        XCTAssertEqual(details["prop_keys"] as? [String], ["title", "message"])
        let nested = try XCTUnwrap(details["nested"] as? [String: Any])
        XCTAssertEqual(nested["videoUrl"] as? String, "[redacted]")
        XCTAssertEqual(nested["sourceURL"] as? String, "[redacted]")
        let items = try XCTUnwrap(nested["items"] as? [[String: Any]])
        XCTAssertEqual(items.first?["bundlePath"] as? String, "[redacted]")
    }

    func testRotationKeepsWritesInCanonicalJSONLFiles() throws {
        let file = directory.appendingPathComponent("timeline.jsonl")
        let timeline = MaskoDeveloperTimeline(configuration: .init(
            enabled: true,
            directory: directory,
            fileURL: file,
            maxFileBytes: 1,
            maxRotatedFiles: 2
        ))

        _ = timeline.emit(.runtimeStarted, source: "desktop-runtime")
        _ = timeline.emit(.runtimeReady, source: "desktop-runtime")
        timeline.flush()

        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.appendingPathExtension("1").path))
        XCTAssertEqual(try readRows(file).count, 1)
        XCTAssertEqual(try readRows(file.appendingPathExtension("1")).count, 1)
    }

    func testExpiredTimelineFilesArePrunedBeforeFirstWrite() throws {
        let current = directory.appendingPathComponent("timeline-current.jsonl")
        let expired = directory.appendingPathComponent("timeline-expired.jsonl")
        try Data("old\n".utf8).write(to: expired)
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes(
            [.modificationDate: now.addingTimeInterval(-8 * 86_400)],
            ofItemAtPath: expired.path
        )
        let timeline = MaskoDeveloperTimeline(configuration: .init(
            enabled: true,
            directory: directory,
            fileURL: current,
            retentionDays: 7,
            now: { now }
        ))

        _ = timeline.emit(.runtimeStarted, source: "desktop-runtime")
        timeline.flush()

        XCTAssertTrue(FileManager.default.fileExists(atPath: current.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: expired.path))
    }

    func testRetainedTimelineSegmentsHavePrivatePermissions() throws {
        let retained = directory.appendingPathComponent("timeline-20260713.jsonl.1")
        let current = directory.appendingPathComponent("timeline-current.jsonl")
        try Data("{}\n".utf8).write(to: retained)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o644],
            ofItemAtPath: retained.path
        )

        let timeline = MaskoDeveloperTimeline(configuration: .init(
            enabled: true,
            directory: directory,
            fileURL: current
        ))
        timeline.emit(.runtimeStarted, source: "desktop-runtime")
        timeline.flush()

        let attributes = try FileManager.default.attributesOfItem(atPath: retained.path)
        XCTAssertEqual(
            (attributes[FileAttributeKey.posixPermissions] as? NSNumber)?.intValue,
            0o600
        )
    }

    func testEventNamesRejectNonCanonicalSpelling() {
        XCTAssertNotNil(MaskoTimelineEventName(rawValue: "surface.host.plan.applied"))
        XCTAssertNil(MaskoTimelineEventName(rawValue: "surface.host.planApplied"))
        XCTAssertNil(MaskoTimelineEventName(rawValue: "Surface.Mounted"))
    }

    func testAmbientContextIsInheritedAndExplicitContextWins() throws {
        let file = directory.appendingPathComponent("timeline.jsonl")
        var ids = ["run", "ambient-event", "explicit-event"]
        let timeline = MaskoDeveloperTimeline(configuration: .init(
            enabled: true,
            directory: directory,
            fileURL: file,
            makeID: { ids.removeFirst() }
        ))
        let ambient = MaskoTimelineContext(
            traceId: "ambient-trace",
            parentEventId: "callback-start",
            operationId: "callback-operation"
        )
        MaskoTimelineScope.withValue(ambient) {
            timeline.emit(.commandReceived, source: "test")
            timeline.emit(
                .commandHandled,
                source: "test",
                context: MaskoTimelineContext(traceId: "explicit-trace")
            )
        }
        timeline.flush()

        let rows = try readRows(file)
        XCTAssertEqual(rows[0]["trace_id"] as? String, "ambient-trace")
        XCTAssertEqual(rows[0]["parent_event_id"] as? String, "callback-start")
        XCTAssertEqual(rows[0]["operation_id"] as? String, "callback-operation")
        XCTAssertEqual(rows[1]["trace_id"] as? String, "explicit-trace")
        XCTAssertNil(rows[1]["parent_event_id"])
    }

    func testDiagnosticPersistenceCanBeDisabledWithoutDroppingCoreEvents() throws {
        let file = directory.appendingPathComponent("timeline.jsonl")
        let timeline = MaskoDeveloperTimeline(configuration: .init(
            enabled: true,
            recordsDiagnosticEvents: false,
            directory: directory,
            fileURL: file
        ))

        timeline.emit(.canvasInputChanged, source: "test", level: .diagnostic)
        timeline.emit(.commandReceived, source: "test")
        timeline.flush()

        let rows = try readRows(file)
        XCTAssertEqual(rows.map { $0["event"] as? String }, ["command.received"])
    }

    func testMediaLoaderVisibilityIsDurableAndCorrelated() throws {
        let file = directory.appendingPathComponent("timeline.jsonl")
        let timeline = MaskoDeveloperTimeline(configuration: .init(
            enabled: true,
            recordsDiagnosticEvents: false,
            directory: directory,
            fileURL: file
        ))
        let shownContext = MascotMediaLoaderLogContext(
            source: .graphMedia,
            activationId: UUID(uuidString: "A52AAE3C-B5D1-464C-937C-1476EBF2896D"),
            preparationId: "working-preparation",
            cacheKey: "working-cache.mov",
            animationName: "Laptop Working loop",
            mascotName: "Ko",
            progress: .queued,
            nodeId: "laptop-working",
            nodeName: "Laptop Working",
            edgeId: "working-loop",
            displayedEdgeId: "idle-loop",
            phase: "looping",
            currentVideoFile: "previous.mov",
            appId: "session-activity",
            requestId: "working-request"
        )
        let hiddenContext = MascotMediaLoaderLogContext(
            source: .graphMedia,
            activationId: UUID(uuidString: "A52AAE3C-B5D1-464C-937C-1476EBF2896D"),
            preparationId: "working-preparation",
            cacheKey: "working-cache.mov",
            animationName: "Laptop Working loop",
            mascotName: "Ko",
            progress: .ready(cacheHit: false),
            nodeId: "laptop-working",
            nodeName: "Laptop Working",
            edgeId: "working-loop",
            displayedEdgeId: "idle-loop",
            phase: "looping",
            currentVideoFile: "working.mov",
            appId: "session-activity",
            requestId: "working-request"
        )

        MaskoDeveloperTimeline.withWriter(timeline) {
            MascotMediaLoaderTimeline.visibilityChanged(
                visible: true,
                presentationId: "loader-1",
                context: shownContext
            )
            MascotMediaLoaderTimeline.visibilityChanged(
                visible: false,
                presentationId: "loader-1",
                context: hiddenContext,
                durationMilliseconds: 275
            )
        }
        timeline.flush()

        let rows = try readRows(file)
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows.map { $0["event"] as? String }, [
            "media.loader.visibility.changed",
            "media.loader.visibility.changed"
        ])
        XCTAssertEqual(rows.map { $0["reason"] as? String }, [
            "loader_presented",
            "loader_dismissed"
        ])
        let shownDetails = try XCTUnwrap(rows[0]["details"] as? [String: Any])
        let hiddenDetails = try XCTUnwrap(rows[1]["details"] as? [String: Any])
        XCTAssertEqual(shownDetails["visible"] as? Bool, true)
        XCTAssertEqual(shownDetails["presentation_id"] as? String, "loader-1")
        XCTAssertEqual(shownDetails["presentation_source"] as? String, "graph_media")
        XCTAssertEqual(
            shownDetails["activation_id"] as? String,
            "A52AAE3C-B5D1-464C-937C-1476EBF2896D"
        )
        XCTAssertEqual(shownDetails["progress_stage"] as? String, "queued")
        XCTAssertEqual(shownDetails["preparation_id"] as? String, "working-preparation")
        XCTAssertEqual(shownDetails["cache_key"] as? String, "working-cache.mov")
        XCTAssertEqual(shownDetails["animation_name"] as? String, "Laptop Working loop")
        XCTAssertEqual(shownDetails["edge_id"] as? String, "working-loop")
        XCTAssertEqual(shownDetails["displayed_edge_id"] as? String, "idle-loop")
        XCTAssertEqual(shownDetails["node_id"] as? String, "laptop-working")
        XCTAssertEqual(hiddenDetails["visible"] as? Bool, false)
        XCTAssertEqual(hiddenDetails["presentation_id"] as? String, "loader-1")
        XCTAssertEqual(hiddenDetails["progress_stage"] as? String, "ready_downloaded")
        XCTAssertEqual(hiddenDetails["visible_duration_ms"] as? Int, 275)
        XCTAssertEqual(rows[1]["duration_ms"] as? Int, 275)
    }

    func testMediaPreparationRequestIsPrivacySafeAndJoinsGraphToCacheOperation() throws {
        let file = directory.appendingPathComponent("timeline.jsonl")
        let timeline = MaskoDeveloperTimeline(configuration: .init(
            enabled: true,
            directory: directory,
            fileURL: file
        ))
        let remoteURL = URL(
            string: "https://private.example.test/ko/working.mov?signature=secret"
        )!
        let request = MascotMediaPreparationRequest(
            id: "preparation-1",
            remoteURL: remoteURL,
            mascotName: "Ko",
            kind: .loop,
            edgeId: "working-loop",
            animationName: "Laptop Working loop",
            sourceNodeId: "working",
            sourceNodeName: "Laptop Working",
            targetNodeId: "working",
            targetNodeName: "Laptop Working",
            appId: "agent-session",
            requestId: "request-1"
        )

        MaskoDeveloperTimeline.withWriter(timeline) {
            MascotMediaPreparationTimeline.requested(request)
        }
        timeline.flush()

        let text = try String(contentsOf: file, encoding: .utf8)
        XCTAssertFalse(text.contains(remoteURL.absoluteString))
        XCTAssertFalse(text.contains("signature=secret"))
        XCTAssertFalse(text.contains("private.example.test"))

        let row = try XCTUnwrap(readRows(file).first)
        XCTAssertEqual(row["event"] as? String, "media.preparation.event")
        XCTAssertEqual(row["playback_id"] as? String, "preparation-1")
        XCTAssertEqual(row["operation_id"] as? String, "preparation-1")
        XCTAssertEqual(row["trace_id"] as? String, "preparation-1")
        XCTAssertEqual(row["app_id"] as? String, "agent-session")
        XCTAssertEqual(row["request_id"] as? String, "request-1")
        let details = try XCTUnwrap(row["details"] as? [String: Any])
        XCTAssertEqual(details["purpose"] as? String, "playback")
        XCTAssertEqual(details["media_kind"] as? String, "loop")
        XCTAssertEqual(details["edge_id"] as? String, "working-loop")
        XCTAssertEqual(details["animation_name"] as? String, "Laptop Working loop")
        XCTAssertEqual(details["cache_key"] as? String, request.cacheKey)
    }

    @MainActor
    func testArbitrationVerdictsKeepTheSurfacePresentationIdentity() throws {
        let file = directory.appendingPathComponent("timeline.jsonl")
        let timeline = MaskoDeveloperTimeline(configuration: .init(
            enabled: true,
            directory: directory,
            fileURL: file
        ))
        let participant = MaskoSurfaceParticipant(
            id: "host.card",
            frame: NSRect(x: 420, y: 300, width: 160, height: 160),
            priority: 82,
            archetype: .notice,
            mode: .interrupt,
            lifecycleIdentity: MaskoSurfaceLifecycleIdentity(
                appId: "water",
                surfaceId: "reminder",
                presentationId: "presentation-1"
            )
        )
        var previous: [String: MaskoSurfaceVerdictLogSnapshot] = [:]

        MaskoDeveloperTimeline.withWriter(timeline) {
            MaskoSurfaceCoordinator.logVerdictChanges(
                decisions: MaskoSurfaceArbiter.resolve([participant]),
                previous: &previous
            )
            MaskoSurfaceCoordinator.logVerdictChanges(
                decisions: [],
                previous: &previous
            )
        }
        timeline.flush()

        let verdicts = try readRows(file).filter {
            $0["event"] as? String == "arbitration.verdict.changed"
        }
        XCTAssertEqual(verdicts.count, 2)
        XCTAssertEqual(verdicts[0]["surface_presentation_id"] as? String, "presentation-1")
        XCTAssertEqual(verdicts[1]["surface_presentation_id"] as? String, "presentation-1")
        XCTAssertEqual(verdicts[1]["reason"] as? String, "removed")
    }

    @MainActor
    func testHostProjectionVerdictUsesOriginatingSurfaceLifecycleIdentity() throws {
        let file = directory.appendingPathComponent("timeline.jsonl")
        let timeline = MaskoDeveloperTimeline(configuration: .init(
            enabled: true,
            directory: directory,
            fileURL: file
        ))
        let lifecycle = MaskoSurfaceLifecycleIdentity(
            appId: "status-app",
            surfaceId: "masko.status",
            presentationId: "status-presentation"
        )
        let participant = MaskoSurfaceParticipant(
            id: "host.app-display",
            frame: NSRect(x: 20, y: 20, width: 200, height: 80),
            priority: 50,
            archetype: .hud,
            lifecycleIdentity: lifecycle
        )
        let decisions = MaskoSurfaceArbiter.resolve([participant])
        var previous: [String: MaskoSurfaceVerdictLogSnapshot] = [:]

        MaskoDeveloperTimeline.withWriter(timeline) {
            MaskoSurfaceCoordinator.logVerdictChanges(
                decisions: decisions,
                previous: &previous
            )
        }
        timeline.flush()

        let row = try XCTUnwrap(readRows(file).first)
        XCTAssertEqual(row["app_id"] as? String, "status-app")
        XCTAssertEqual(row["surface_id"] as? String, "masko.status")
        XCTAssertEqual(row["surface_presentation_id"] as? String, "status-presentation")
        let details = try XCTUnwrap(row["details"] as? [String: Any])
        XCTAssertEqual(details["renderer_surface"] as? String, "host.app-display")
        XCTAssertEqual(details["visible"] as? Bool, true)
    }

    @MainActor
    func testSharedRendererSelectionTracksEveryReservedSurfacePresentation() throws {
        let file = directory.appendingPathComponent("timeline.jsonl")
        let timeline = MaskoDeveloperTimeline(configuration: .init(
            enabled: true,
            directory: directory,
            fileURL: file
        ))
        let surface = MascotSpeechSurface()
        let lowPriority = MaskoSurfaceLifecycleIdentity(
            appId: "first-app",
            surfaceId: "masko.speech",
            presentationId: "first-presentation"
        )
        let highPriority = MaskoSurfaceLifecycleIdentity(
            appId: "second-app",
            surfaceId: "masko.speech",
            presentationId: "second-presentation"
        )

        MaskoDeveloperTimeline.withWriter(timeline) {
            surface.submit(MascotSpeechRequest(
                source: "first-app",
                text: "First",
                priority: 30,
                mode: .background,
                ttl: nil,
                typing: false,
                linkedBehavior: nil,
                dedupeKey: nil,
                lifecycleIdentity: lowPriority
            ))
            surface.submit(MascotSpeechRequest(
                source: "second-app",
                text: "Second",
                priority: 80,
                mode: .interrupt,
                ttl: nil,
                typing: false,
                linkedBehavior: nil,
                dedupeKey: nil,
                lifecycleIdentity: highPriority
            ))
        }
        timeline.flush()

        let rows = try readRows(file).filter {
            $0["event"] as? String == "surface.projection.selection.changed"
        }
        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(rows.map { $0["surface_presentation_id"] as? String }, [
            "first-presentation", "first-presentation", "second-presentation"
        ])
        XCTAssertEqual(rows.map { $0["to"] as? String }, [
            "selected", "suppressed", "selected"
        ])
        XCTAssertTrue(rows.allSatisfy { $0["outcome"] == nil })
        XCTAssertTrue(rows.allSatisfy {
            ($0["details"] as? [String: Any])?["renderer_surface"] as? String == "host.speech"
        })
    }

    @MainActor
    func testCommandLifecycleUsesOneTrace() throws {
        let file = directory.appendingPathComponent("timeline.jsonl")
        let timeline = MaskoDeveloperTimeline(configuration: .init(
            enabled: true,
            directory: directory,
            fileURL: file
        ))
        let route = MaskoSurfaceCommandRoute(
            surfaceID: "water:reminder",
            keyboardPolicy: .passive,
            shortcutScope: .visible,
            shortcutPolicy: [.exit, .unmodifiedExit]
        )

        let handled = MaskoDeveloperTimeline.withWriter(timeline) {
            MaskoSurfaceCommandTimeline.perform(command: "exit", route: route) {
                MaskoSurfaceCommandTimeline.perform(command: "exit", route: route) { true }
            }
        }
        timeline.flush()

        XCTAssertTrue(handled)
        let rows = try readRows(file)
        XCTAssertEqual(rows.compactMap { $0["event"] as? String }, [
            "command.received", "command.routed", "command.handled"
        ])
        XCTAssertEqual(Set(rows.compactMap { $0["trace_id"] as? String }).count, 1)
        XCTAssertNil(rows[0]["outcome"])
        XCTAssertNil(rows[1]["outcome"])
        XCTAssertEqual(rows[2]["outcome"] as? String, "success")
    }

    @MainActor
    func testMascotAdmissionAndVerdictKeepRequestAndAppIdentity() throws {
        let file = directory.appendingPathComponent("timeline.jsonl")
        let timeline = MaskoDeveloperTimeline(configuration: .init(
            enabled: true,
            directory: directory,
            fileURL: file
        ))
        let delivery = MascotInputChannel(
            publish: { _ in },
            supportsInput: { $0 == "action::drinkWater" }
        )
        let arbiter = MascotInputArbiter(resolvedInputSink: delivery)

        MaskoDeveloperTimeline.withWriter(timeline) {
            arbiter.upsert(MascotRequestedInput(
                id: "water-request",
                source: "water",
                appId: "water",
                target: .action("drinkWater"),
                priority: 82
            ))
            arbiter.upsert(MascotRequestedInput(
                id: "unsupported-request",
                source: "water",
                appId: "water",
                target: .action("missing"),
                priority: 82
            ))
        }
        timeline.flush()

        let rows = try readRows(file)
        let accepted = rows.filter {
            $0["event"] as? String == "mascot.request.accepted"
        }
        let verdict = try XCTUnwrap(rows.first {
            $0["event"] as? String == "mascot.arbitration.verdict.changed"
        })

        XCTAssertEqual(Set(accepted.compactMap { $0["request_id"] as? String }), [
            "water-request", "unsupported-request"
        ])
        XCTAssertTrue(accepted.allSatisfy { $0["app_id"] as? String == "water" })
        XCTAssertTrue(accepted.allSatisfy { $0["outcome"] as? String == "success" })
        XCTAssertEqual(verdict["app_id"] as? String, "water")
        XCTAssertFalse(rows.contains { $0["event"] as? String == "mascot.request.rejected" })
    }

    @MainActor
    func testMascotVerdictChangesWhenStableWinnerIdentityChangesSemantics() throws {
        let file = directory.appendingPathComponent("timeline.jsonl")
        let timeline = MaskoDeveloperTimeline(configuration: .init(
            enabled: true,
            directory: directory,
            fileURL: file
        ))
        let arbiter = MascotInputArbiter(publish: { _ in })
        let changed = MascotRequestedInput(
            id: "stable-request",
            source: "test-app",
            appId: "test-app",
            target: .behavior(.waiting),
            mode: .interrupt,
            priority: 74
        )

        MaskoDeveloperTimeline.withWriter(timeline) {
            arbiter.upsert(MascotRequestedInput(
                id: "stable-request",
                source: "test-app",
                appId: "test-app",
                target: .behavior(.working),
                mode: .background,
                priority: 52
            ))
            arbiter.upsert(changed)
            arbiter.upsert(changed)
        }
        timeline.flush()

        let verdicts = try readRows(file).filter {
            $0["event"] as? String == "mascot.arbitration.verdict.changed"
        }
        XCTAssertEqual(verdicts.count, 2)
        XCTAssertEqual(verdicts.map { $0["request_id"] as? String }, [
            "stable-request", "stable-request"
        ])
        let firstDetails = try XCTUnwrap(verdicts.first?["details"] as? [String: Any])
        let lastDetails = try XCTUnwrap(verdicts.last?["details"] as? [String: Any])
        XCTAssertEqual(firstDetails["winner_target"] as? String, "working")
        XCTAssertEqual(firstDetails["winner_mode"] as? String, "background")
        XCTAssertEqual(firstDetails["winner_priority"] as? Double, 52)
        XCTAssertEqual(lastDetails["winner_target"] as? String, "waiting")
        XCTAssertEqual(lastDetails["winner_mode"] as? String, "interrupt")
        XCTAssertEqual(lastDetails["winner_priority"] as? Double, 74)
    }

    @MainActor
    func testMascotVerdictChangesWhenSuppressedRequestChangesSemantics() throws {
        let file = directory.appendingPathComponent("timeline.jsonl")
        let timeline = MaskoDeveloperTimeline(configuration: .init(
            enabled: true,
            directory: directory,
            fileURL: file
        ))
        let arbiter = MascotInputArbiter(publish: { _ in })
        let changedSuppressed = MascotRequestedInput(
            id: "suppressed-request",
            source: "low-app",
            appId: "low-app",
            target: .behavior(.attention),
            mode: .background,
            priority: 25
        )

        MaskoDeveloperTimeline.withWriter(timeline) {
            arbiter.upsert(MascotRequestedInput(
                id: "winner-request",
                source: "high-app",
                appId: "high-app",
                target: .behavior(.working),
                mode: .interrupt,
                priority: 90
            ))
            arbiter.upsert(MascotRequestedInput(
                id: "suppressed-request",
                source: "low-app",
                appId: "low-app",
                target: .behavior(.waiting),
                mode: .background,
                priority: 20
            ))
            arbiter.upsert(changedSuppressed)
            arbiter.upsert(changedSuppressed)
        }
        timeline.flush()

        let verdicts = try readRows(file).filter {
            $0["event"] as? String == "mascot.arbitration.verdict.changed"
        }
        XCTAssertEqual(verdicts.count, 3)
        let details = try XCTUnwrap(verdicts.last?["details"] as? [String: Any])
        let suppressed = try XCTUnwrap(details["suppressed_requests"] as? [[String: Any]])
        XCTAssertEqual(suppressed.count, 1)
        XCTAssertEqual(suppressed[0]["request_id"] as? String, "suppressed-request")
        XCTAssertEqual(suppressed[0]["target"] as? String, "attention")
        XCTAssertEqual(suppressed[0]["priority"] as? Double, 25)
    }

    private func readRows(_ file: URL) throws -> [[String: Any]] {
        let text = try String(contentsOf: file, encoding: .utf8)
        return try text
            .split(separator: "\n")
            .map { line in
                let data = try XCTUnwrap(String(line).data(using: .utf8))
                return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            }
    }
}
