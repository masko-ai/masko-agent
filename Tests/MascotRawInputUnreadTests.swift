import Testing
@testable import masko

/// ``MascotRawInput/unreadInputs(_:)`` is the only notification-derived raw
/// input apps read. Pending request state must never leak into it.
struct MascotRawInputUnreadTests {
    @Test func emptyCountsProduceNoInputs() {
        #expect(MascotRawInput.unreadInputs(NotificationCounts()).isEmpty)
    }

    @Test func perSourceFanoutIncludesUnreadSourcesOnly() {
        var counts = NotificationCounts()
        counts.activeBySource = ["slack": 1]
        counts.unreadBySource = ["gmail": 2, "gateway": 0]

        let inputs = MascotRawInput.unreadInputs(counts)

        #expect(inputs["gmail::hasUnread"]?.boolValue == true)
        #expect(inputs["gateway::hasUnread"]?.boolValue == false)
        #expect(inputs["slack::hasUnread"] == nil)
        #expect(inputs["slack::hasPending"] == nil)
    }

    @Test func pendingRequestsDoNotBecomeInputs() {
        var counts = NotificationCounts()
        counts.pendingTotal = 2
        counts.activeRequests = 1
        counts.activeElicitations = 1

        let inputs = MascotRawInput.unreadInputs(counts)

        #expect(!inputs.keys.contains { $0.hasPrefix("agent::") })
        #expect(!inputs.keys.contains { $0.hasPrefix("behavior::") })
        #expect(inputs.isEmpty)
    }
}
