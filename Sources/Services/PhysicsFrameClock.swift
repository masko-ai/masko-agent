import AppKit
import QuartzCore

/// Frame source for position integration. Physics owns when this clock runs;
/// callers only mutate physics inputs and never start or stop frames directly.
@MainActor
protocol PhysicsFrameClock: AnyObject {
    var onFrame: ((TimeInterval) -> Void)? { get set }
    var isRunning: Bool { get }

    func start()
    func stop()
    func invalidate()
}

@MainActor
private final class PhysicsDisplayLinkTarget: NSObject {
    weak var owner: DisplayLinkPhysicsFrameClock?

    init(owner: DisplayLinkPhysicsFrameClock) {
        self.owner = owner
    }

    @objc
    func handleDisplayLink(_ link: CADisplayLink) {
        owner?.handleDisplayLink(link)
    }
}

/// Main-run-loop display clock. Pausing it removes the display-rate callback
/// entirely while keeping the sensor and canvas pipelines independent.
@MainActor
final class DisplayLinkPhysicsFrameClock: NSObject, PhysicsFrameClock {
    var onFrame: ((TimeInterval) -> Void)?
    private(set) var isRunning = false

    private var displayLink: CADisplayLink?
    private lazy var displayLinkTarget = PhysicsDisplayLinkTarget(owner: self)
    private var lastTimestamp: CFTimeInterval?
    private var isInvalidated = false

    func start() {
        guard !isInvalidated, !isRunning else { return }
        guard let link = displayLink ?? makeDisplayLink() else { return }

        lastTimestamp = nil
        isRunning = true
        link.isPaused = false
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        lastTimestamp = nil
        displayLink?.isPaused = true
    }

    func invalidate() {
        guard !isInvalidated else { return }
        isInvalidated = true
        isRunning = false
        lastTimestamp = nil
        displayLink?.invalidate()
        displayLink = nil
        onFrame = nil
    }

    private func makeDisplayLink() -> CADisplayLink? {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return nil }
        let link = screen.displayLink(
            target: displayLinkTarget,
            selector: #selector(PhysicsDisplayLinkTarget.handleDisplayLink(_:))
        )
        link.isPaused = true
        link.add(to: .main, forMode: .common)
        displayLink = link
        return link
    }

    fileprivate func handleDisplayLink(_ link: CADisplayLink) {
        guard isRunning else { return }

        let timestamp = link.timestamp
        let dt: TimeInterval
        if let lastTimestamp {
            dt = timestamp - lastTimestamp
        } else {
            dt = link.targetTimestamp - timestamp
        }
        self.lastTimestamp = timestamp
        onFrame?(dt)
    }

    deinit {
        displayLink?.invalidate()
    }
}
