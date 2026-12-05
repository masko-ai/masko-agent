import AppKit
import SwiftUI

/// The quick actions dial: every action as a clean round icon chip clustered
/// in a TIGHT ARC at the top of the ring around the mascot (a fixed pixel gap apart,
/// not spread around the whole circle, so they read as one grouped control at
/// any mascot size). Each chip is a legible dark disc with the app's symbol; the
/// selected chip is a solid Daidai disc that pops and grows. Change mascot,
/// Snooze and Size open a level of chips in the same ring (mascot pictures,
/// lengths, sizes) with Back first. The selected item's name (plus a small
/// "N waiting" badge for notifications hidden behind the menu) sits in the
/// clear space just below the ring.
///
/// Keyboard (routed through AppMenuStore): left/right move the selection, Enter
/// activates, Esc steps back a level, then dismisses. Clicking outside the menu closes it without
/// consuming the click intended for the window underneath.
///
/// CRITICAL POSITIONING: mounted in a dedicated panel that is a CHILD WINDOW of
/// the mascot panel, centered on the mascot, so the ring wraps AROUND it.
struct AppRadialMenuView: View {
    /// Current mascot panel side; the ring scales from this so the chips wrap
    /// the mascot at any size instead of sitting on a fixed-diameter circle.
    let mascotSide: CGFloat

    @Environment(AppMenuStore.self) var store

    /// Drives the open burst: chips start collapsed at the mascot center and fly
    /// out to their arc spots when this flips true on appear.
    @State private var revealed = false

    /// Diameter of the circle the chip centers sit on - the same ring the
    /// breathing dial uses, so both overlays wrap the mascot identically.
    private var ringDiameter: CGFloat { MascotOverlayGeometry.ringDiameter(mascotSide: mascotSide) }
    /// Diameter of an idle chip.
    private let chipSize: CGFloat = MascotOverlayGeometry.dialChipSize
    /// Square canvas (matches the host panel) so the ring is never clipped.
    private var canvas: CGFloat { MascotOverlayGeometry.hostSide(mascotSide: mascotSide) }

    /// Warm-dark chip fill, legible on any desktop (≈ Canson with a warm cast).
    private let chipFill = Color(red: 0.086, green: 0.078, blue: 0.063)

    var body: some View {
        if store.isActive {
            GeometryReader { geo in
                ring(in: geo.size)
            }
            .frame(width: canvas, height: canvas)
            // Reading the choices keeps the dial open (no auto-dismiss).
            .onHover { store.setPointerInside($0) }
            // Open: each chip BURSTS out from the mascot center to its arc spot
            // (driven by `revealed` in `ring`), so there is no insertion group
            // transition. Close: the whole ring collapses back toward the mascot.
            .transition(.asymmetric(
                insertion: .identity,
                removal: .scale(scale: 0.2).combined(with: .opacity)
            ))
            .onAppear {
                withAnimation(.spring(response: 0.4, dampingFraction: 0.7)) {
                    revealed = true
                }
            }
            // Make the host panel key while the menu is open so the FIRST click on
            // a chip is delivered to it, instead of being eaten by macOS to focus
            // the floating panel (the "click two or three times" bug). Keyboard nav
            // runs through the global hotkey tap, so this does not affect it.
            .background(MenuPanelKeyMaker {
                store.dismissFromOutsideClick()
            })
        }
    }

    private var count: Int { max(store.items.count, 1) }

    private func ring(in size: CGSize) -> some View {
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let radius = ringDiameter / 2
        return ZStack {
            ForEach(Array(store.items.enumerated()), id: \.element.id) { index, item in
                // Gestures sit on the CHIP (before .position) so the hit area is
                // the 46pt disc, not the whole canvas. The host panel captures
                // the mouse only while the menu is open, so hovering highlights a
                // chip and clicking activates it - and the keyboard (arrows +
                // Enter) keeps working, whichever the user reaches for.
                chip(item: item, isSelected: index == store.selectedIndex)
                    .onHover { if $0 { store.selectIndex(index) } }
                    .onTapGesture { store.tapConfirm(index: index) }
                    // Burst from the mascot center out to the arc on open.
                    .scaleEffect(revealed ? 1 : 0.2)
                    .opacity(revealed ? 1 : 0)
                    .position(revealed
                        ? chipPosition(index: index, center: center, radius: radius)
                        : center)
                    .animation(Motion.standard(Motion.fast), value: store.selectedIndex)
            }
            if let line = store.guideCaption {
                // Above the chips, in the headroom over the ring: the
                // chips stay clear.
                guideLabel(line)
                    .position(x: center.x, y: center.y - radius - MascotOverlayGeometry.dialChipSize / 2 - 22)
                    .opacity(revealed ? 1 : 0)
            } else {
                bottomLabel
                    .position(labelPosition(center: center, radius: radius))
                    .opacity(revealed ? 1 : 0)
            }
        }
    }

    /// Center-to-center distance between adjacent chips along the arc. Driving
    /// the angular step from a PIXEL gap (not 360/count) keeps the chips a
    /// constant, tight distance apart at any ring size - so they cluster close
    /// together instead of spreading around the whole circle.

    /// Chips sit in a TIGHT ARC at the top of the ring (12 o'clock), centered and
    /// a fixed pixel gap apart, with item 0 on the left reading rightward. The
    /// arc narrows as the ring grows, so a big mascot does not fling them to the
    /// far cardinal points - they stay grouped just above its head.
    private func chipPosition(index: Int, center _: CGPoint, radius _: CGFloat) -> CGPoint {
        MascotOverlayGeometry.dialChipCenter(index: index, count: count, hostSide: canvas)
    }

    private func labelPosition(center: CGPoint, radius: CGFloat) -> CGPoint {
        CGPoint(x: center.x, y: center.y - radius + chipSize / 2 + 21)
    }

    // MARK: - Icon chip

    private func chip(item: AppMenuItem, isSelected: Bool) -> some View {
        // The chip that asks to be chosen pulses until the pointer is on it.
        let asks = item.id == store.attentionItemID && !isSelected
        return ZStack {
            if asks {
                ChipPulse(size: chipSize)
            }
            Circle()
                .fill(isSelected ? Constants.orangePrimary : chipFill)
                .overlay(
                    Circle().strokeBorder(
                        isSelected ? Color.clear : Color.white.opacity(0.14),
                        lineWidth: 1
                    )
                )
            chipContent(item.chipContent, isSelected: isSelected)
        }
        .frame(width: chipSize, height: chipSize)
        .overlay(
            Circle().strokeBorder(Constants.orangePrimary.opacity(asks ? 0.95 : 0), lineWidth: 2)
        )
        // The mascot on the desk, or the current size, wears a white ring.
        .overlay(
            Circle()
                .strokeBorder(Color.white.opacity(item.isCurrent ? 0.9 : 0), lineWidth: 2)
                .padding(-3)
        )
        .scaleEffect(isSelected ? 1.18 : 1)
        .contentShape(Circle())
    }

    @ViewBuilder
    private func chipContent(_ content: AppMenuItem.ChipContent, isSelected: Bool) -> some View {
        let ink = isSelected ? Color.black.opacity(0.82) : Color.white.opacity(0.88)
        switch content {
        case let .symbol(name):
            Image(systemName: name)
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(ink)
        case let .text(text):
            Text(text)
                .font(.system(size: text.count > 2 ? 12 : 15, weight: .bold, design: .rounded))
                .foregroundStyle(ink)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        case let .agent(text, status, logo):
            // The agent's logo (a white glyph, or Hermes' round picture),
            // dimmed for an agent that is not on this Mac, and a dot in the
            // corner: filled when connected, a ring when it can be.
            Group {
                if let image = Self.agentLogo(named: logo) {
                    if image.isTemplate {
                        Image(nsImage: image)
                            .renderingMode(.template)
                            .resizable()
                            .scaledToFit()
                            .frame(width: chipSize * 0.5, height: chipSize * 0.5)
                            .foregroundStyle(ink)
                    } else {
                        Image(nsImage: image)
                            .resizable()
                            .scaledToFill()
                            .frame(width: chipSize - 10, height: chipSize - 10)
                            .clipShape(Circle())
                    }
                } else {
                    Text(text)
                        .font(.system(size: 15, weight: .bold, design: .rounded))
                        .foregroundStyle(ink)
                        .lineLimit(1)
                }
            }
            .opacity(status == .notInstalled ? 0.4 : 1)
            .frame(width: chipSize, height: chipSize)
                .overlay(alignment: .bottomTrailing) {
                    agentStatusDot(status, isSelected: isSelected)
                        .padding(7)
                }
        case let .thumbnail(url, fallback):
            // The mascot's first pose, cropped to the chip; its first letter
            // until the picture loads, or when it has none.
            AsyncImage(url: url) { phase in
                if let image = phase.image {
                    image
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .padding(5)
                } else {
                    Text(fallback)
                        .font(.system(size: 17, weight: .bold, design: .rounded))
                        .foregroundStyle(ink)
                }
            }
            .frame(width: chipSize, height: chipSize)
            .clipShape(Circle())
        }
    }

    /// Agent logos ship in Resources/Images as agent-logo-<id>.png: white
    /// glyphs drawn in the chip's ink, except Hermes, which is a picture.
    private static var agentLogoCache: [String: NSImage] = [:]
    private static func agentLogo(named name: String) -> NSImage? {
        if let cached = agentLogoCache[name] { return cached }
        guard let url = Bundle.module.url(forResource: name, withExtension: "png", subdirectory: "Images"),
              let image = NSImage(contentsOf: url) else { return nil }
        image.isTemplate = name != "agent-logo-hermes"
        agentLogoCache[name] = image
        return image
    }

    @ViewBuilder
    private func agentStatusDot(_ status: AgentConnectionStatus, isSelected: Bool) -> some View {
        switch status {
        case .connected:
            Circle()
                .fill(isSelected ? Color.black.opacity(0.82) : Constants.orangePrimary)
                .frame(width: 8, height: 8)
        case .notConnected:
            Circle()
                .strokeBorder(isSelected ? Color.black.opacity(0.6) : Color.white.opacity(0.7), lineWidth: 1.5)
                .frame(width: 8, height: 8)
        case .notInstalled:
            EmptyView()
        }
    }

    // MARK: - Selected name + "N waiting" badge (below the ring)

    private var bottomLabel: some View { nameLabel }

    /// During the first-launch tour: what the mascot is saying, above the
    /// chips, since the dial hides the speech bubble.
    private func guideLabel(_ line: String) -> some View {
        Text(line)
            .font(MaskoType.caption)
            .foregroundStyle(.white)
            .multilineTextAlignment(.center)
            .lineLimit(2)
            .minimumScaleFactor(0.85)
            .frame(maxWidth: 250)
            .fixedSize(horizontal: false, vertical: true)
        .id(line)
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(chipFill))
        .shadow(color: .black.opacity(0.22), radius: 4, x: 0, y: 1)
        .allowsHitTesting(false)
        .transition(.opacity)
    }

    private var nameLabel: some View {
        HStack(spacing: 7) {
            Text(store.selectedItem?.title ?? "")
                .font(MaskoType.label)
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.82)
                .id(store.selectedItem?.id ?? "")
            if store.hiddenCount > 0 {
                HStack(spacing: 4) {
                    Image(systemName: "bell.fill").font(.system(size: 9, weight: .semibold))
                    Text("\(store.hiddenCount)")
                        .font(MaskoType.label)
                }
                .foregroundStyle(Constants.orangePrimary)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 3)
        .background(Capsule().fill(chipFill))
        .shadow(color: .black.opacity(0.22), radius: 4, x: 0, y: 1)
        .fixedSize()
        .allowsHitTesting(false)
    }
}

/// Makes the radial menu's host panel the key window while the menu is open, so
/// the first click on a chip is delivered to it instead of being swallowed by
/// macOS to focus the floating, non-activating panel. Mounted only while the
/// menu is on screen (its parent view exists only then).
private struct MenuPanelKeyMaker: NSViewRepresentable {
    let onOutsideClick: @MainActor () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onOutsideClick: onOutsideClick)
    }

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async {
            guard let window = nsView.window else { return }
            context.coordinator.install(for: window)
            if !window.isKeyWindow {
                window.makeKey()
            }
            // The card panel orders itself in front whenever a toast or card
            // shows, and its empty space overlaps the chips above the mascot:
            // a click there reached it and closed the dial as an outside
            // click. While the dial is open, it stays in front.
            window.orderFrontRegardless()
        }
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.stop()
    }

    @MainActor
    final class Coordinator {
        private let onOutsideClick: @MainActor () -> Void
        private weak var menuWindow: NSWindow?
        private var localMouseMonitor: Any?
        private var globalMouseMonitor: Any?

        init(onOutsideClick: @escaping @MainActor () -> Void) {
            self.onOutsideClick = onOutsideClick
        }

        func install(for window: NSWindow) {
            guard menuWindow !== window else { return }
            stop()
            menuWindow = window

            // Events in another application never reach the local monitor.
            globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(
                matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.logOutsideClick(kind: "another app", event: nil)
                    self?.onOutsideClick()
                }
            }

            // Preserve clicks on a radial chip. Every other local click keeps
            // flowing to its target while the menu dismisses around it.
            localMouseMonitor = NSEvent.addLocalMonitorForEvents(
                matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
            ) { [weak self] event in
                guard let self else { return event }
                if event.window !== self.menuWindow {
                    self.logOutsideClick(kind: "another Masko window", event: event)
                    Task { @MainActor [weak self] in
                        self?.onOutsideClick()
                    }
                }
                return event
            }
        }

        /// Where a click that closed the dial landed, against the dial's own
        /// window: read it in the app log to see why a click missed a chip.
        func logOutsideClick(kind: String, event: NSEvent?) {
            let point = NSEvent.mouseLocation
            let menu = menuWindow.map { NSStringFromRect($0.frame) } ?? "none"
            let inside = menuWindow.map { NSPointInRect(point, $0.frame) } ?? false
            var target = ""
            if let window = event?.window {
                target = " target=\(type(of: window)) frame=\(NSStringFromRect(window.frame)) level=\(window.level.rawValue)"
            }
            print("[masko-agent] quick actions outside click (\(kind)) at=\(NSStringFromPoint(point)) inside_dial_window=\(inside) dial=\(menu)\(target)")
        }

        func stop() {
            if let localMouseMonitor {
                NSEvent.removeMonitor(localMouseMonitor)
                self.localMouseMonitor = nil
            }
            if let globalMouseMonitor {
                NSEvent.removeMonitor(globalMouseMonitor)
                self.globalMouseMonitor = nil
            }
            menuWindow = nil
        }
    }
}

// MARK: - A chip that asks to be chosen

/// Two Daidai rings that leave the chip one after the other and fade, over
/// and over: "something new here". With Reduce Motion on, nothing moves and
/// the chip's own Daidai outline carries it.
/// Performance: two repeating SwiftUI animations, only while the dial is
/// open and the chip asks.
private struct ChipPulse: View {
    let size: CGFloat
    @State private var out = false

    var body: some View {
        ZStack {
            ring(delay: 0)
            ring(delay: 0.7)
        }
        .frame(width: size, height: size)
        .allowsHitTesting(false)
        .onAppear {
            guard !Motion.reduceMotion else { return }
            out = true
        }
    }

    private func ring(delay: Double) -> some View {
        Circle()
            .strokeBorder(Constants.orangePrimary, lineWidth: 3)
            .scaleEffect(out ? 1.75 : 1)
            .opacity(out ? 0 : 0.9)
            .animation(
                Motion.reduceMotion ? nil : .easeOut(duration: 1.4).repeatForever(autoreverses: false).delay(delay),
                value: out
            )
    }
}
