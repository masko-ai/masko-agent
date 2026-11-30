import AppKit
import AVFoundation
import MaskoOverlay
import MaskoPlayer

/// Someone else's mascot coming onto this screen with a message: a friend,
/// a colleague or an agent. It appears at the screen edge, walks in beside
/// the mascot on the desk (with its walk clip and travel, else it slides),
/// shows the message, plays a voice clip when there is one, and walks out.
struct MascotVisit: Codable, Equatable, Identifiable, Sendable {
    let id: String
    /// Who sends it, as shown on the card.
    let fromName: String
    let fromAddress: String?
    /// The visiting mascot's release link (public or app link).
    let mascotLink: String?
    let message: String?
    /// A talking clip with its voice, played once it arrived.
    let voiceClipUrl: String?

    enum CodingKeys: String, CodingKey {
        case id
        case fromName = "from_name"
        case fromAddress = "from_address"
        case mascotLink = "mascot_link"
        case message
        case voiceClipUrl = "voice_clip_url"
    }
}

@MainActor
final class MascotVisitorPresenter {
    enum Answer: Equatable {
        case ok, reply(String), timedOut
        /// The person reported the visit; masko.ai also blocks its sender.
        case report
    }

    private let resident: () -> NSRect?
    private var overlay: MaskoOverlay?
    private var player: MaskoPlayer?
    private(set) var isVisiting = false

    init(resident: @escaping () -> NSRect?) {
        self.resident = resident
    }

    /// Where a visitor of `side` stops beside the resident mascot: on its
    /// right when there is room on the screen, else on its left. Pure.
    static func standingOrigin(resident: NSRect, side: CGFloat, screen: NSRect) -> CGPoint {
        let right = resident.maxX + 8
        let x = right + side <= screen.maxX ? right : resident.minX - side - 8
        return CGPoint(x: x, y: resident.minY)
    }

    /// Plays a visit and returns how the person answered. One at a time.
    /// `ask` shows the message on the mascot's own question card.
    func present(
        _ visit: MascotVisit,
        timeout: TimeInterval = 45,
        ask: (MascotVisit, TimeInterval) async -> Answer
    ) async -> Answer {
        // One visitor at a time: a second waits for the first to leave.
        while isVisiting {
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
        isVisiting = true
        defer { isVisiting = false; tearDown() }

        let home = resident()
        let side = home?.width ?? 200
        let screenFrame = (home.flatMap { frame in NSScreen.screens.first { $0.frame.intersects(frame) } } ?? NSScreen.main)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let stand = home.map { Self.standingOrigin(resident: $0, side: side, screen: screenFrame) }
            ?? CGPoint(x: screenFrame.maxX - side - 40, y: screenFrame.minY + 40)
        let fromRight = stand.x > (home?.midX ?? screenFrame.midX)
        let edgeX = fromRight ? screenFrame.maxX : screenFrame.minX - side

        // The visitor's mascot, with its walks read from its clips' travel.
        var walks: (right: MascotDirector.Walk?, left: MascotDirector.Walk?) = (nil, nil)
        let player: MaskoPlayer
        if let raw = visit.mascotLink, case let .success(link) = MascotReleaseLink.parse(raw),
           case let .success(release) = await PublicCanvasReleaseClient.fetch(link: link),
           let data = release.delivery.deliveryJSON {
            walks = MascotDirector.walks(in: release.config)
            player = MaskoPlayer(delivery: data)
        } else if let clip = visit.voiceClipUrl.flatMap(URL.init(string:)) {
            player = MaskoPlayer(clip: clip)
        } else {
            return .timedOut
        }
        player.sound = !SoundPreference.shared.isMuted
        self.player = player
        let overlay = MaskoOverlay(player: player, size: CGSize(width: side, height: side), origin: CGPoint(x: edgeX, y: stand.y))
        self.overlay = overlay
        overlay.show()

        // Walk in, facing the way it goes.
        let inWalk = fromRight ? walks.left : walks.right
        await walk(overlay, player: player, walk: inWalk, toX: stand.x, side: side)

        // The voice message, then the message card.
        if let clip = visit.voiceClipUrl.flatMap(URL.init(string:)), visit.mascotLink != nil {
            await playVoice(clip, in: overlay, side: side, then: player)
        }
        let answer = await ask(visit, timeout)

        // Walk out the way it came.
        let outWalk = fromRight ? walks.right : walks.left
        await walk(overlay, player: player, walk: outWalk, toX: edgeX, side: side)
        return answer
    }

    // MARK: - Moving

    private func walk(_ overlay: MaskoOverlay, player: MaskoPlayer, walk: MascotDirector.Walk?, toX: CGFloat, side: CGFloat) async {
        let startX = overlay.frame.origin.x
        let distance = toX - startX
        guard abs(distance) > 1 else { return }
        // Points per second: the walk's own pace, else a calm slide.
        let speed = walk.map { abs($0.speed) * Double(side) } ?? 600
        if let walk { player.set(walk.input, true) }
        let start = Date()
        let duration = Double(abs(distance)) / max(speed, 40)
        while true {
            let t = min(1, Date().timeIntervalSince(start) / duration)
            overlay.setFrameOrigin(CGPoint(x: startX + distance * CGFloat(t), y: overlay.frame.origin.y))
            if t >= 1 { break }
            try? await Task.sleep(nanoseconds: 16_000_000)
        }
        if let walk { player.set(walk.input, false) }
    }

    // MARK: - Voice

    private func playVoice(_ clip: URL, in overlay: MaskoOverlay, side: CGFloat, then mascot: MaskoPlayer) async {
        let talking = MaskoPlayer(clip: clip)
        talking.sound = !SoundPreference.shared.isMuted
        let view = MaskoPlayerView(player: talking)
        view.frame = NSRect(origin: .zero, size: CGSize(width: side, height: side))
        view.autoresizingMask = [.width, .height]
        let mascotView = overlay.contentView
        overlay.contentView = view
        let seconds = (try? await AVURLAsset(url: clip).load(.duration).seconds) ?? 6
        try? await Task.sleep(nanoseconds: UInt64(min(max(seconds, 1), 60) * 1_000_000_000))
        overlay.contentView = mascotView
        _ = mascot
    }

    // MARK: - The message

    /// The card's buttons: OK, and Report when the sender has an address.
    /// "Other" on the card is the typed reply.
    static func cardOptions(for visit: MascotVisit) -> [String] {
        visit.fromAddress == nil ? ["OK"] : ["OK", "Report"]
    }

    /// Who the card says the visit is from.
    static func cardHeader(for visit: MascotVisit) -> String {
        visit.fromAddress.map { "\(visit.fromName) @\($0)" } ?? visit.fromName
    }

    /// The card's answer as a visit answer. Pure.
    static func answer(from result: MaskoMCPAskResult, for visit: MascotVisit) -> Answer {
        guard case let .answered(raw) = result else { return .timedOut }
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text == "OK" || text.isEmpty { return .ok }
        if text == "Report", visit.fromAddress != nil { return .report }
        return .reply(text)
    }

    private func tearDown() {
        overlay?.orderOut(nil)
        overlay = nil
        player = nil
    }
}
