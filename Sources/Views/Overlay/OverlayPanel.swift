import AppKit

/// A transparent, always-on-top, non-focus-stealing panel for the mascot overlay.
/// Stays visible across fullscreen apps, Mission Control, Space switches, and Cmd+Tab.
final class OverlayPanel: NSPanel {
    /// Host-owned keyboard eligibility for this concrete panel. Surface policy
    /// sets this explicitly; pointer hit testing does not imply focusability.
    /// Panels are pointer-only unless their surface owner explicitly opts into
    /// keyboard focus. This prevents mascot drags, stats clicks, decorations,
    /// and loading shells from stealing the key window from an app surface.
    var allowsKeyboardFocus = false
    /// Surface-local key routing hook. Returning true consumes the event.
    var onKeyDown: ((NSEvent) -> Bool)?
    /// Logical surface rendered by this physical panel. Shared hosts provide a
    /// dynamic resolver because their selected surface can change without the
    /// panel itself resigning key status.
    var commandSurfaceID: String?
    var commandSurfaceIDProvider: (() -> String?)?
    var resolvedCommandSurfaceID: String? {
        commandSurfaceIDProvider?() ?? commandSurfaceID
    }
    var onRightClick: ((NSPoint) -> Void)?
    var onDragBegan: (() -> Void)?
    var onDragMoved: ((NSPoint) -> Void)?
    var onDragEnded: ((NSPoint) -> Void)?
    /// The resize handle's drag: the press, the live size, then the size at
    /// release.
    var onResizeDragBegan: (() -> Void)?
    var onResizeDrag: ((Int) -> Void)?
    var onResizeDragEnd: ((Int) -> Void)?
    /// Fired when the stable alpha-derived rectangle used by surface layout
    /// changes. Each mascot runtime resolves this anchor once from its
    /// canonical resting loop; dynamic pose masks never update it.
    var onMascotPlacementFrameChanged: (() -> Void)?
    /// Fired when a mouse-down landed on the panel but outside the mascot's
    /// interactive region and was swallowed. A high rate in the field means
    /// users are clicking a mascot that isn't catching.
    var onMouseDownRejected: (() -> Void)?
    /// When set, the panel is SOLID (catches the mouse) only at window points
    /// where this returns true, and passes the mouse through everywhere else.
    /// Used by the overlay-host panel so the open menu catches clicks on its
    /// chips while the mascot underneath stays draggable through the gaps - the
    /// same per-position trick the mascot panel uses for its irregular shape.
    var solidHitTest: ((NSPoint) -> Bool)?
    private var isDraggingPanel = false
    private var mascotHitTestRegion: MascotPanelHitTestRegion?
    private var mascotPlacementRegion: MascotPanelHitTestRegion?
    private var mascotRuntimeID: UUID?
    private var isResizeHandleHitTestingEnabled = false
    private var isDraggingResizeHandle = false
    private var resizeDragStartPoint: NSPoint = .zero
    private var resizeDragStartSize = 0
    private var resizeDragCurrentSize = 0
    private var mousePassthroughTimer: Timer?
    private var isMousePassthroughEnabled = false
    private var grabPresentation: GrabPresentation?
    /// A panel that accepted mouse-down owns the rest of that physical mouse
    /// sequence. Region tracking must not make the window click-through before
    /// AppKit/WebKit receives the matching mouse-up.
    private var pressedMouseButtons: Set<Int> = []

    private struct GrabPresentation {
        let normalSize: NSSize
        let anchor: NSPoint
    }

    private static let grabPresentationScale: CGFloat = 1.08

    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )

        titlebarAppearsTransparent = true
        titleVisibility = .hidden

        isFloatingPanel = true
        level = .screenSaver  // level 1000 — above fullscreen apps
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isMovableByWindowBackground = true
        hidesOnDeactivate = false
        animationBehavior = .none

        collectionBehavior = [
            .canJoinAllSpaces,           // visible in every Space/desktop
            .fullScreenAuxiliary,        // allowed into fullscreen app Spaces
            .stationary,                 // stay fixed during Mission Control
            .ignoresCycle,               // skip Cmd+` window cycling
            .fullScreenDisallowsTiling,  // prevent macOS 13+ tiling
        ]
    }

    /// Enable region pass-through with the given test (start tracking the
    /// cursor at 30Hz), or disable it (`nil`) and go fully click-through.
    func setSolidHitTest(_ test: ((NSPoint) -> Bool)?) {
        if test == nil {
            clearSolidHitTest(keepsMouseEvents: false)
        } else {
            solidHitTest = test
            startMousePassthroughTracking()
            updateMousePassthrough(for: NSEvent.mouseLocation)
        }
    }

    func clearSolidHitTest(keepsMouseEvents: Bool) {
        solidHitTest = nil
        stopMousePassthroughTracking()
        setMousePassthrough(!keepsMouseEvents)
    }

    /// Start accepting alpha information from one mascot runtime. The token
    /// prevents a late mask task from a replaced runtime mutating the reused
    /// panel. The previous placement anchor remains active until the new
    /// runtime resolves its deterministic anchor.
    func beginMascotRuntime(_ runtimeID: UUID) {
        mascotRuntimeID = runtimeID
    }

    /// Update the current pose's interaction region. This remains dynamic so
    /// clicks follow visible pixels, but it deliberately has no layout effect.
    func updateMascotHitTestRegion(
        _ region: MascotPanelHitTestRegion?,
        runtimeID: UUID? = nil
    ) {
        guard acceptsMascotRuntime(runtimeID) else { return }
        mascotHitTestRegion = region
        if region == nil {
            stopMousePassthroughTracking()
            setMousePassthrough(false)
        } else {
            startMousePassthroughTracking()
            updateMousePassthrough(for: NSEvent.mouseLocation)
        }
    }

    /// Replace the stable surface-placement anchor for one mascot runtime.
    /// Only the canonical resting loop resolves this value; ordinary pose masks
    /// must use `updateMascotHitTestRegion` instead.
    func updateMascotPlacementAnchor(
        _ region: MascotPanelHitTestRegion?,
        runtimeID: UUID? = nil
    ) {
        guard acceptsMascotRuntime(runtimeID) else { return }
        let previousPlacementFrame = mascotPlacementScreenFrame
        mascotPlacementRegion = region?.isValid == true ? region : nil
        let nextPlacementFrame = mascotPlacementScreenFrame
        guard nextPlacementFrame != previousPlacementFrame else { return }

        MaskoDeveloperTimeline.shared.emit(
            .mascotPlacementAnchorChanged,
            source: "mascot-placement-anchor",
            level: .detail,
            reason: mascotPlacementRegion == nil ? "full_panel_fallback" : "initial_loop_mask",
            details: [
                "previous_frame": .object(Self.timelineFrame(previousPlacementFrame)),
                "placement_frame": .object(Self.timelineFrame(nextPlacementFrame))
            ]
        )
        onMascotPlacementFrameChanged?()
    }

    func containsInteractiveMascotPoint(_ point: NSPoint) -> Bool {
        if isResizeHandleHitTestingEnabled && containsResizeHandlePoint(point) {
            return true
        }
        guard let mascotHitTestRegion else { return true }
        return mascotHitTestRegion.contains(point, in: contentView?.bounds.size ?? frame.size)
    }

    /// The mascot's visible bounds in screen coordinates: the window frame
    /// tightened to the alpha-mask region so docked cards hug the fox itself,
    /// not the empty transparent margins of the 300pt window. Falls back to the
    /// full frame when there is no valid mask.
    var mascotPlacementScreenFrame: NSRect {
        guard let mascotPlacementRegion else { return frame }
        let size = contentView?.bounds.size ?? frame.size
        let pixels = mascotPlacementRegion.pixelInsets(for: size)
        let width = max(1, size.width - pixels.left - pixels.right)
        let height = max(1, size.height - pixels.top - pixels.bottom)
        return NSRect(
            x: frame.minX + pixels.left,
            y: frame.minY + pixels.bottom,
            width: width,
            height: height
        )
    }

    private func acceptsMascotRuntime(_ runtimeID: UUID?) -> Bool {
        guard let runtimeID else { return true }
        return runtimeID == mascotRuntimeID
    }

    private static func timelineFrame(_ frame: NSRect) -> [String: MaskoTimelineValue] {
        [
            "x": .double(Double(frame.origin.x)),
            "y": .double(Double(frame.origin.y)),
            "width": .double(Double(frame.width)),
            "height": .double(Double(frame.height))
        ]
    }


    func setResizeHandleHitTestingEnabled(_ enabled: Bool) {
        guard isResizeHandleHitTestingEnabled != enabled else { return }
        isResizeHandleHitTestingEnabled = enabled
        updateMousePassthrough(for: NSEvent.mouseLocation)
    }

    /// Resize the physical player with the mascot while it is held. Physics
    /// continues to use the normal frame because the interaction coordinator
    /// restores that frame before ending the drag. Anchoring the resize to the
    /// grabbed point keeps the same mascot pixel under the pointer.
    func setGrabPresentationActive(_ active: Bool) {
        setGrabPresentationActive(active, cursorScreenPoint: NSEvent.mouseLocation)
    }

    func setGrabPresentationActive(_ active: Bool, cursorScreenPoint: NSPoint) {
        if active {
            guard grabPresentation == nil else { return }
            let normalFrame = frame
            guard normalFrame.width > 0, normalFrame.height > 0 else { return }

            let anchor = NSPoint(
                x: min(max((cursorScreenPoint.x - normalFrame.minX) / normalFrame.width, 0), 1),
                y: min(max((cursorScreenPoint.y - normalFrame.minY) / normalFrame.height, 0), 1)
            )
            let expandedSize = NSSize(
                width: normalFrame.width * Self.grabPresentationScale,
                height: normalFrame.height * Self.grabPresentationScale
            )
            grabPresentation = GrabPresentation(normalSize: normalFrame.size, anchor: anchor)
            setPresentationFrame(
                anchoredFrame(size: expandedSize, anchor: anchor, at: cursorScreenPoint)
            )
            return
        }

        guard let grabPresentation else { return }
        self.grabPresentation = nil
        setPresentationFrame(
            anchoredFrame(
                size: grabPresentation.normalSize,
                anchor: grabPresentation.anchor,
                at: cursorScreenPoint
            )
        )
    }

    private func anchoredFrame(size: NSSize, anchor: NSPoint, at screenPoint: NSPoint) -> NSRect {
        NSRect(
            x: screenPoint.x - anchor.x * size.width,
            y: screenPoint.y - anchor.y * size.height,
            width: size.width,
            height: size.height
        )
    }

    private func setPresentationFrame(_ newFrame: NSRect) {
        let childFrames = childWindows?.map { ($0, $0.frame) } ?? []
        setFrame(newFrame, display: true, animate: false)
        for (child, childFrame) in childFrames {
            child.setFrame(childFrame, display: true, animate: false)
        }
    }

    func hoverContextForInteraction() -> MascotHoverContext {
        let screenPoint = NSEvent.mouseLocation
        let windowPoint = convertPoint(fromScreen: screenPoint)
        let contentSize = contentView?.bounds.size ?? frame.size
        let insideMaskRegion = containsInteractiveMascotPoint(windowPoint)
        let insideVideoRegion = windowPoint.x >= 0
            && windowPoint.x <= contentSize.width
            && windowPoint.y >= 0
            && windowPoint.y <= contentSize.height

        var fields: [String: Any] = [
            "cursor_screen_x": Double(screenPoint.x),
            "cursor_screen_y": Double(screenPoint.y),
            "panel_x": Double(frame.origin.x),
            "panel_y": Double(frame.origin.y),
            "panel_width": Double(frame.width),
            "panel_height": Double(frame.height),
            "point_in_panel_x": Double(windowPoint.x),
            "point_in_panel_y": Double(windowPoint.y),
            "content_width": Double(contentSize.width),
            "content_height": Double(contentSize.height),
            "inside_hover_region": insideVideoRegion,
            "inside_interactive_region": insideMaskRegion,
            "inside_resize_handle": containsResizeHandlePoint(windowPoint),
            "ignores_mouse_events": ignoresMouseEvents,
            "mouse_passthrough": isMousePassthroughEnabled,
            "panel_dragging": isDraggingPanel
        ]

        if let mascotHitTestRegion {
            let maskPixelInsets = mascotHitTestRegion.pixelInsets(for: contentSize)
            fields["mask_present"] = true
            fields["mask_valid"] = mascotHitTestRegion.isValid
            fields["mask_top"] = Double(maskPixelInsets.top)
            fields["mask_bottom"] = Double(maskPixelInsets.bottom)
            fields["mask_left"] = Double(maskPixelInsets.left)
            fields["mask_right"] = Double(maskPixelInsets.right)
        } else {
            fields["mask_present"] = false
            fields["mask_valid"] = false
        }

        return MascotHoverContext(isInsideInteractiveRegion: insideVideoRegion, diagnostics: fields)
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, onKeyDown?(event) == true {
            return
        }
        if event.type == .leftMouseDown || event.type == .rightMouseDown || event.type == .otherMouseDown {
            guard containsInteractiveMascotPoint(event.locationInWindow) else {
                onMouseDownRejected?()
                updateMousePassthrough(for: NSEvent.mouseLocation)
                return
            }
            pressedMouseButtons.insert(event.buttonNumber)
        }
        if event.type == .rightMouseDown, let onRightClick {
            let screenPoint = convertPoint(toScreen: event.locationInWindow)
            onRightClick(screenPoint)
            return
        }
        // Own the complete resize sequence at the panel boundary. SwiftUI wraps
        // NSViewRepresentable in a private platform host whose hitTest result
        // can be the wrapper instead of the handle view. Exact-class routing
        // therefore intermittently turned a resize into a mascot movement drag.
        if handleResizeEvent(event) {
            return
        }
        if event.type == .leftMouseDown {
            isDraggingPanel = true
            onDragBegan?()
        }
        // Let AppKit process the event first so frame.origin is final
        super.sendEvent(event)
        if event.type == .leftMouseUp || event.type == .rightMouseUp || event.type == .otherMouseUp {
            pressedMouseButtons.remove(event.buttonNumber)
        }
        if event.type == .leftMouseDragged && isDraggingPanel {
            onDragMoved?(frame.origin)
        }
        if event.type == .leftMouseUp && isDraggingPanel {
            isDraggingPanel = false
            onDragEnded?(frame.origin)
        }
        let endedMouseSequence = event.type == .leftMouseUp
            || event.type == .rightMouseUp
            || event.type == .otherMouseUp
        if pressedMouseButtons.isEmpty, endedMouseSequence {
            updateMousePassthrough(for: NSEvent.mouseLocation)
        }
    }

    override func close() {
        stopMousePassthroughTracking()
        super.close()
    }

    override var canBecomeKey: Bool { allowsKeyboardFocus }
    override var canBecomeMain: Bool { false }
    override var isExcludedFromWindowsMenu: Bool {
        get { true }
        set { }
    }

    private func startMousePassthroughTracking() {
        guard mousePassthroughTimer == nil else { return }
        // Performance: 30Hz main-run-loop timer, one rectangle lookup per tick,
        // no filesystem or network I/O, no persistent memory beyond one region.
        // The timer fires on the main thread, so the tick runs in place: a
        // Task per tick was 30 allocations and 30 extra main-queue hops a second.
        let timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.updateMousePassthrough(for: NSEvent.mouseLocation)
            }
        }
        mousePassthroughTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func stopMousePassthroughTracking() {
        mousePassthroughTimer?.invalidate()
        mousePassthroughTimer = nil
    }

    private func updateMousePassthrough(for screenPoint: NSPoint) {
        guard pressedMouseButtons.isEmpty else {
            setMousePassthrough(false)
            return
        }
        // A shared host delegates its solid region to the selected renderer.
        if let solidHitTest {
            let windowPoint = convertPoint(fromScreen: screenPoint)
            setMousePassthrough(!solidHitTest(windowPoint))
            return
        }

        guard mascotHitTestRegion != nil, !isDraggingPanel else {
            setMousePassthrough(false)
            return
        }

        let windowPoint = convertPoint(fromScreen: screenPoint)
        let shouldPassThrough = !containsInteractiveMascotPoint(windowPoint)
        setMousePassthrough(shouldPassThrough)
    }

    private func containsResizeHandlePoint(_ point: NSPoint) -> Bool {
        let size = contentView?.bounds.size ?? frame.size
        let hitSize = OverlaySize.resizeHandleHitTestPixels
        return point.x >= size.width - hitSize
            && point.x <= size.width
            && point.y >= 0
            && point.y <= hitSize
    }

    private func handleResizeEvent(_ event: NSEvent) -> Bool {
        switch event.type {
        case .leftMouseDown:
            guard isResizeHandleHitTestingEnabled,
                  containsResizeHandlePoint(event.locationInWindow) else {
                return false
            }
            isDraggingResizeHandle = true
            resizeDragStartPoint = convertPoint(toScreen: event.locationInWindow)
            resizeDragStartSize = Int(frame.width.rounded())
            resizeDragCurrentSize = resizeDragStartSize
            onResizeDragBegan?()
            return true

        case .leftMouseDragged:
            guard isDraggingResizeHandle else { return false }
            let pixels = MascotResizeDrag.pixels(
                startSize: resizeDragStartSize,
                startPoint: resizeDragStartPoint,
                currentPoint: convertPoint(toScreen: event.locationInWindow)
            )
            resizeDragCurrentSize = pixels
            onResizeDrag?(pixels)
            return true

        case .leftMouseUp:
            guard isDraggingResizeHandle else { return false }
            let pixels = resizeDragCurrentSize
            isDraggingResizeHandle = false
            pressedMouseButtons.remove(event.buttonNumber)
            onResizeDragEnd?(pixels)
            if pressedMouseButtons.isEmpty {
                updateMousePassthrough(for: NSEvent.mouseLocation)
            }
            return true

        default:
            return false
        }
    }

    private func setMousePassthrough(_ enabled: Bool) {
        guard !enabled || pressedMouseButtons.isEmpty else { return }
        // Passthrough is self-locking: while ignoresMouseEvents is true the
        // panel receives no events, so only the tracking timer can ever flip
        // it back. Never enable passthrough without a live timer.
        if enabled, mousePassthroughTimer == nil, mascotHitTestRegion != nil || solidHitTest != nil {
            startMousePassthroughTracking()
        }
        guard isMousePassthroughEnabled != enabled else { return }
        isMousePassthroughEnabled = enabled
        ignoresMouseEvents = enabled
    }
}

struct MascotPanelHitTestRegion: Equatable {
    /// Fractional insets keep the region correct across live resizes: pixel
    /// insets frozen at one panel size once shrank the clickable area to ~8%
    /// of the panel after a 500pt -> 200pt resize, making the mascot nearly
    /// impossible to grab.
    let insets: NormalizedMaskInsets
    let isValid: Bool

    /// A mask leaving less than this fraction of the panel interactive in
    /// EITHER dimension is treated as invalid: falling back to a fully
    /// clickable panel beats an invisible sliver the user can't find. The
    /// check is per-dimension, not area, so a legitimately slim mascot (thin
    /// but tall) keeps its real mask.
    private static let minimumInteractiveDimensionFraction: CGFloat = 0.12

    init(insets: NormalizedMaskInsets, isValid: Bool) {
        self.insets = insets
        let interactiveWidth = max(0, 1 - insets.left - insets.right)
        let interactiveHeight = max(0, 1 - insets.top - insets.bottom)
        self.isValid = isValid
            && interactiveWidth >= Self.minimumInteractiveDimensionFraction
            && interactiveHeight >= Self.minimumInteractiveDimensionFraction
    }

    func contains(_ point: NSPoint, in size: CGSize) -> Bool {
        guard isValid else { return true }

        let pixelInsets = insets.scaled(to: size)
        let minX = pixelInsets.left
        let maxX = size.width - pixelInsets.right
        let minY = pixelInsets.bottom
        let maxY = size.height - pixelInsets.top
        guard maxX > minX, maxY > minY else { return true }

        return point.x >= minX
            && point.x <= maxX
            && point.y >= minY
            && point.y <= maxY
    }

    func pixelInsets(for size: CGSize) -> MaskInsets {
        insets.scaled(to: size)
    }
}
