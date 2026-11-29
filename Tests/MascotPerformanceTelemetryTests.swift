import Foundation
import Testing
@testable import masko

struct MascotPerformanceTelemetryTests {
    @Test func playbackPropertiesJoinGraphProofToTheRequest() {
        let origin = MascotInputOrigin(
            requestId: "working-request",
            appId: "focus-app",
            inputSource: "focus-app",
            resolutionId: "working-resolution",
            requestedInput: "behavior::working",
            deliveredInput: "action::intenseFireWorking"
        )

        let properties = AnalyticsService.mascotPlaybackProperties(
            animationId: "intense-fire-loop",
            animationLabel: "Intense Fire Working",
            isLoop: true,
            edgeId: "intense-fire-loop",
            nodeId: "intense-fire",
            origin: origin
        )

        #expect(properties["request_id"] as? String == "working-request")
        #expect(properties["resolution_id"] as? String == "working-resolution")
        #expect(properties["requested_input"] as? String == "behavior::working")
        #expect(properties["delivered_input"] as? String == "action::intenseFireWorking")
        #expect(properties["input_source"] as? String == "focus-app")
        #expect(properties["animation_id"] as? String == "intense-fire-loop")
        #expect(properties["edge_id"] as? String == "intense-fire-loop")
        #expect(properties["node_id"] as? String == "intense-fire")
        #expect(properties["playback_kind"] as? String == "loop")
    }

    @Test func resolutionPropertiesRecordRequestedAndDeliveredInput() {
        let request = MascotRequestedInput(
            id: "working-request",
            source: "focus-app",
            appId: "focus-app",
            target: .behavior(.working),
            priority: 82
        )

        let properties = AnalyticsService.mascotPerformanceResolutionProperties(
            resolutionId: "middle-resolution",
            request: request,
            requestedInput: "behavior::working",
            deliveredInput: "behavior::working",
            deliveryOutcome: "delivered"
        )

        #expect(properties["personality_changed_input"] as? Bool == false)
        #expect(properties["personality_evaluated"] == nil)
        #expect(properties["requested_input"] as? String == "behavior::working")
        #expect(properties["delivered_input"] as? String == "behavior::working")
    }

    @Test func aDeliveredPerformanceIsNeverSent() {
        var sent = Set<String>()
        #expect(!AnalyticsService.admitsPerformanceResolution(
            requestId: "working-request",
            deliveryOutcome: "delivered",
            sent: &sent
        ))
        #expect(sent.isEmpty)
    }

    @Test func aFallbackIsSentOncePerRequestAndOutcome() {
        var sent = Set<String>()
        func admits(_ requestId: String, _ outcome: String) -> Bool {
            AnalyticsService.admitsPerformanceResolution(requestId: requestId, deliveryOutcome: outcome, sent: &sent)
        }

        #expect(admits("working-request", "fallback"))
        #expect(!admits("working-request", "fallback"), "every new frame of the same request repeats it")
        #expect(admits("working-request", "unsupported"))
        #expect(!admits("working-request", "unsupported"))
        #expect(admits("editing-request", "fallback"))
    }
}
