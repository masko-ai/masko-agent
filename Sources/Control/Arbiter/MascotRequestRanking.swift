import Foundation

/// A mascot request that takes part in ranking.
protocol MascotRankedRequest {
    var priority: Double { get }
    var mode: MascotInputMode { get }
}

extension MascotRequestedInput: MascotRankedRequest {}
extension MascotRequestedBehaviorInput: MascotRankedRequest {}

/// The one ranking rule for mascot requests. The arbiter uses it to pick the
/// winner, the behavior resolver to pick the behavior winner, and the input
/// channel to pick what plays when the winner's animation is missing, so the
/// three can never drift apart.
///
/// Foreground requests (interrupt or exclusive) beat background ones. Within
/// that set, the higher priority wins, then interrupt over exclusive over
/// background. Ties keep the first request in the given order.
///
/// Performance: one linear pass over the active requests (a handful), no
/// allocation beyond the foreground filter.
enum MascotRequestRanking {
    static func winner<Request: MascotRankedRequest>(in requests: [Request]) -> Request? {
        let foreground = requests.filter { $0.mode == .interrupt || $0.mode == .exclusive }
        let candidates = foreground.isEmpty ? requests : foreground
        return candidates.max(by: rankedBefore)
    }

    static func rankedBefore<Request: MascotRankedRequest>(_ lhs: Request, _ rhs: Request) -> Bool {
        if lhs.priority != rhs.priority {
            return lhs.priority < rhs.priority
        }
        return modeRank(lhs.mode) < modeRank(rhs.mode)
    }

    private static func modeRank(_ mode: MascotInputMode) -> Int {
        switch mode {
        case .background: 0
        case .exclusive: 1
        case .interrupt: 2
        }
    }
}
