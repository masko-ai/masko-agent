import AppKit
import AVFoundation
import MaskoOverlay
import MaskoPlayer
import SwiftUI

/// Someone else's mascot coming onto this screen with a message: a friend,
/// a colleague or an agent. It appears at the screen edge, walks in beside
/// the mascot on the desk (with its walk clip and travel, else it slides),
/// shows the message, plays a voice clip when there is one, and walks out.
struct MascotVisit: Codable, Equatable, Identifiable, Sendable {
    let id: String
    /// Who sends it, as shown on the bubble.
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
    private var bubble: NSPanel?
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
    func present(_ visit: MascotVisit, timeout: TimeInterval = 45) async -> Answer {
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

        // The voice message, then the bubble.
        if let clip = visit.voiceClipUrl.flatMap(URL.init(string:)), visit.mascotLink != nil {
            await playVoice(clip, in: overlay, side: side, then: player)
        }
        let answer = await ask(visit, beside: overlay.frame, timeout: timeout)

        // Walk out the way it came.
        bubble?.orderOut(nil)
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

    private func ask(_ visit: MascotVisit, beside frame: NSRect, timeout: TimeInterval) async -> Answer {
        await withCheckedContinuation { continuation in
            var finished = false
            let finish: (Answer) -> Void = { answer in
                guard !finished else { return }
                finished = true
                continuation.resume(returning: answer)
            }
            let view = VisitBubbleView(visit: visit, onAnswer: finish)
            let panel = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 280, height: 150),
                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
            )
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.level = .screenSaver
            panel.hasShadow = true
            panel.becomesKeyOnlyIfNeeded = true
            panel.contentView = NSHostingView(rootView: view)
            let size = panel.contentView?.fittingSize ?? CGSize(width: 280, height: 150)
            panel.setFrame(NSRect(x: frame.midX - size.width / 2, y: frame.maxY + 6, width: size.width, height: size.height), display: true)
            panel.orderFrontRegardless()
            MaskoOverlay.keepStill(panel)
            self.bubble = panel
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                finish(.timedOut)
            }
        }
    }

    private func tearDown() {
        bubble?.orderOut(nil)
        bubble = nil
        overlay?.orderOut(nil)
        overlay = nil
        player = nil
    }
}

/// The visitor's bubble: who it is from, the message, and Reply or OK.
private struct VisitBubbleView: View {
    let visit: MascotVisit
    let onAnswer: (MascotVisitorPresenter.Answer) -> Void
    @State private var replying = false
    @State private var reply = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(visit.fromAddress.map { "\(visit.fromName) @\($0)" } ?? visit.fromName)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
            if let message = visit.message, !message.isEmpty {
                Text(message)
                    .font(.system(size: 13))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if replying {
                TextField("Your answer", text: $reply)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { send() }
                HStack {
                    Spacer()
                    Button("Send") { send() }.keyboardShortcut(.defaultAction)
                }
            } else {
                HStack {
                    if visit.fromAddress != nil {
                        Button("Report") { onAnswer(.report) }
                            .buttonStyle(.borderless)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Reply") { replying = true }
                    Button("OK") { onAnswer(.ok) }.keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(12)
        .frame(width: 280, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color(nsColor: .windowBackgroundColor)))
    }

    private func send() {
        let text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        onAnswer(.reply(text))
    }
}
