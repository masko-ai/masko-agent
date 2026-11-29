import Foundation
import Testing
@testable import masko

@Suite("HapticFeedbackControl")
@MainActor
struct HapticFeedbackControlTests {
    @Test("channel plays the first request and suppresses cooldown duplicates")
    func channelSuppressesCooldownDuplicates() {
        var clock = Date(timeIntervalSinceReferenceDate: 100)
        var performed: [HapticFeedbackStyle] = []
        let channel = HapticFeedbackChannel(
            isEnabled: { true },
            cooldown: 0.2,
            now: { clock },
            perform: { performed.append($0) }
        )
        let request = HapticFeedbackRequest(style: .confirm, source: "masko-core", key: "pickup-threshold")

        channel.request(request)
        #expect(performed.count == 1)
        clock = clock.addingTimeInterval(0.1)
        channel.request(request)
        #expect(performed.count == 1)
        clock = clock.addingTimeInterval(0.15)
        channel.request(request)
        #expect(performed.count == 2)
    }

    @Test("channel respects disabled setting")
    func channelRespectsDisabledSetting() {
        var performed: [HapticFeedbackStyle] = []
        let channel = HapticFeedbackChannel(isEnabled: { false }, perform: { performed.append($0) })

        channel.request(HapticFeedbackRequest(style: .confirm, source: "masko-core"))

        #expect(performed.isEmpty)
    }

    @Test("channel performs only allowed requests")
    func channelPerformsOnlyAllowedRequests() {
        var performed: [HapticFeedbackStyle] = []
        let channel = HapticFeedbackChannel(isEnabled: { true }, cooldown: 1) { style in
            performed.append(style)
        }

        channel.request(HapticFeedbackRequest(style: .confirm, source: "masko-core"))
        channel.request(HapticFeedbackRequest(style: .confirm, source: "masko-core"))

        #expect(performed == [.confirm])
    }
}
