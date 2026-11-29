import AppKit
import MaskoPlayer
import SwiftUI

/// Where a runtime shows its player. A protocol so runtime tests use a fake.
@MainActor
protocol MascotPlayerPresenting: AnyObject {
    /// Shows a new player. When another one is on screen, the new one waits
    /// under it, hidden, until `promote`.
    func present(_ player: any MascotPlayerDriving, accessibilityName: String)
    /// The player's first frame is on screen: it replaces the one before,
    /// which is destroyed.
    func promote(_ player: any MascotPlayerDriving)
    /// The player's runtime is gone. It stays on screen until a newer player
    /// replaces it, so the desk is never empty during a swap.
    func retire(_ player: any MascotPlayerDriving)
}

/// The mascot panel's player container. It holds one `MaskoPlayerView` per
/// live player, with the player's own pointer handling off: the panel and
/// the overlay view keep hover, clicks and drags exactly as before, and
/// tell the player through `set` and `fire`.
///
/// During a mascot switch or a release update the new player's view waits
/// under the current one, hidden, until its first frame is on screen, then
/// the two swap in one transaction. Transparent mascots never show on top
/// of each other.
@MainActor
final class MascotPlayerStageView: NSView, MascotPlayerPresenting {
    private struct Entry {
        let player: any MascotPlayerDriving
        let view: NSView
        var retired = false
    }

    private var entries: [Entry] = []
    private(set) var accessibilityName = "Mascot"

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.isOpaque = false
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    /// The player shown now.
    var currentPlayer: (any MascotPlayerDriving)? {
        entries.first(where: { !$0.view.isHidden })?.player
    }

    var livePlayerCount: Int { entries.count }

    func present(_ player: any MascotPlayerDriving, accessibilityName: String) {
        guard let maskoPlayer = player as? MaskoPlayer else { return }
        DiagnosticBreadcrumbs.mark("mascot.player.presented")
        let view = MaskoPlayerView(player: maskoPlayer, pointer: false)
        view.frame = bounds
        view.autoresizingMask = [.width, .height]
        view.setAccessibilityElement(false)
        let isFirst = entries.isEmpty
        view.isHidden = !isFirst
        if let below = entries.first?.view {
            addSubview(view, positioned: .below, relativeTo: below)
        } else {
            addSubview(view)
        }
        entries.append(Entry(player: player, view: view))
        if isFirst {
            setName(accessibilityName)
        } else {
            pendingName = accessibilityName
        }
        #if DEBUG
        // A player keeps two video slots.
        PerfMonitor.shared.avPlayerCreated(owner: .mascotPlayer)
        PerfMonitor.shared.avPlayerCreated(owner: .mascotPlayer)
        #endif
    }

    private var pendingName: String?

    func promote(_ player: any MascotPlayerDriving) {
        guard let index = entries.firstIndex(where: { $0.player === player }) else { return }
        let promoted = entries[index]
        guard promoted.view.isHidden else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        promoted.view.isHidden = false
        let replaced = entries.enumerated().filter { $0.offset != index }.map(\.element)
        for entry in replaced {
            entry.view.removeFromSuperview()
        }
        CATransaction.commit()
        entries = [promoted]
        for entry in replaced {
            destroy(entry)
        }
        if let pendingName {
            setName(pendingName)
            self.pendingName = nil
        }
    }

    func retire(_ player: any MascotPlayerDriving) {
        guard let index = entries.firstIndex(where: { $0.player === player }) else { return }
        if entries[index].view.isHidden {
            // Never shown: nothing to keep on screen.
            let entry = entries.remove(at: index)
            entry.view.removeFromSuperview()
            destroy(entry)
            return
        }
        entries[index].retired = true
    }

    /// The mascot panel closes (snooze, close, another engine): every
    /// player stops for good.
    func destroyAll() {
        let all = entries
        entries = []
        for entry in all {
            entry.view.removeFromSuperview()
            destroy(entry)
        }
    }

    private func destroy(_ entry: Entry) {
        entry.player.onEvent = nil
        entry.player.destroy()
        (entry.view as? MaskoPlayerView)?.player = nil
        #if DEBUG
        PerfMonitor.shared.avPlayerDestroyed(owner: .mascotPlayer)
        PerfMonitor.shared.avPlayerDestroyed(owner: .mascotPlayer)
        #endif
        DiagnosticBreadcrumbs.mark("mascot.player.destroyed")
    }

    private func setName(_ name: String) {
        accessibilityName = name
        setAccessibilityLabel(name)
    }

    override func layout() {
        super.layout()
        for entry in entries {
            entry.view.frame = bounds
        }
    }
}

/// What the mascot panel's SwiftUI content reads: the stage, which outlives
/// a release update or mascot switch inside the same panel, and the runtime
/// that drives it now.
@MainActor
@Observable
final class MascotPlayerOverlayModel {
    @ObservationIgnored let stage = MascotPlayerStageView()
    private(set) var runtime: MascotPlayerRuntime?
    private(set) var activationId = UUID()

    func attach(_ runtime: MascotPlayerRuntime, activationId: UUID) {
        self.runtime = runtime
        self.activationId = activationId
    }

    func destroy() {
        runtime = nil
        stage.destroyAll()
    }
}

/// The player stage in SwiftUI. The container takes the clicks and the
/// pointer itself (its `MaskoPlayerView`s take none), so SwiftUI's tap and
/// hover modifiers work as on the old engine's video view.
struct MascotPlayerStageRepresentable: NSViewRepresentable {
    let stage: MascotPlayerStageView

    func makeNSView(context: Context) -> MascotPlayerStageView {
        stage
    }

    func updateNSView(_ nsView: MascotPlayerStageView, context: Context) {}
}

/// The desk mascot played by `MaskoPlayer`: the same facing turn, resize
/// handle, debug mask and "Getting {name} ready" card as the old engine's
/// view, around the player stage.
struct MascotPlayerOverlayView: View {
    let model: MascotPlayerOverlayModel
    let resizeState: MascotOverlayResizeState
    let displayState: MascotOverlayDisplayState
    let interactionObserver: MascotInteractionObserver?
    @Bindable private var mediaActivity = VideoPreparationActivityCenter.shared

    init(
        model: MascotPlayerOverlayModel,
        resizeState: MascotOverlayResizeState,
        displayState: MascotOverlayDisplayState,
        interactionObserver: MascotInteractionObserver?
    ) {
        self.model = model
        self.resizeState = resizeState
        self.displayState = displayState
        self.interactionObserver = interactionObserver
    }

    var body: some View {
        let showsCard = mediaActivity.shouldPresentActivationLoader(for: model.activationId)
        ZStack(alignment: .bottomTrailing) {
            MascotPlayerStageRepresentable(stage: model.stage)
                .modifier(MascotFacingTurn(displayState: displayState))
                .opacity(showsCard ? 0 : 1)
                .onTapGesture {
                    model.runtime?.handleClick()
                    interactionObserver?.tapped()
                }
                .onHover { isOver in
                    interactionObserver?.hoverChanged(isOver)
                }

            if displayState.isDebugVisible, let runtime = model.runtime {
                MaskDebugOverlay(insets: runtime.debugMaskInsets)
                    .allowsHitTesting(false)
            }

            if resizeState.isResizeModeEnabled {
                ResizeHandle()
            }

            if showsCard {
                GeometryReader { proxy in
                    let side = min(156, max(116, min(proxy.size.width, proxy.size.height) * 0.62))
                    let name = mediaActivity.activationName ?? "mascot"
                    MascotMediaLoadingCard(
                        progress: mediaActivity.activationProgress,
                        title: "Getting \(name) ready",
                        timelineContext: MascotMediaLoaderLogContext(
                            source: .runtimeActivation,
                            activationId: model.activationId,
                            mascotName: name,
                            progress: mediaActivity.activationProgress
                        )
                    )
                    .frame(width: side, height: side)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                }
                .allowsHitTesting(false)
                .transition(.opacity)
            }
        }
    }
}
