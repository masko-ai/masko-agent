import Foundation

/// The reply-once state every bridge transport shares: a request is answered
/// by Masko or closed by the agent, exactly once, from any thread.
final class ReplyOnce {
    private let lock = NSLock()
    private var alive = true
    private var remoteCloseHandler: (() -> Void)?

    var isAlive: Bool {
        lock.lock()
        defer { lock.unlock() }
        return alive
    }

    /// Claims the one reply. False when the request was already answered or
    /// closed, so the caller must not send anything.
    func resolve() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard alive else { return false }
        alive = false
        remoteCloseHandler = nil
        return true
    }

    /// Marks the request closed by the agent and runs the remote close
    /// handler once. Network callbacks pass `onMainQueue` so the handler runs
    /// where the interaction store lives.
    func closeFromRemote(onMainQueue: Bool = false) {
        lock.lock()
        guard alive else { lock.unlock(); return }
        alive = false
        let handler = remoteCloseHandler
        remoteCloseHandler = nil
        lock.unlock()
        if onMainQueue {
            DispatchQueue.main.async { handler?() }
        } else {
            handler?()
        }
    }

    /// Keeps `handler` for a later remote close and returns true. When the
    /// request is already over it runs `handler` now and returns false, so
    /// the caller need not watch the connection.
    @discardableResult
    func onRemoteClose(_ handler: @escaping () -> Void) -> Bool {
        lock.lock()
        guard alive else {
            lock.unlock()
            handler()
            return false
        }
        remoteCloseHandler = handler
        lock.unlock()
        return true
    }
}

/// A reply-once transport whose own source can close it, for example when
/// the agent answers in its terminal or a newer request replaces it.
protocol SourceClosableTransport: ResponseTransport {
    func closeFromSource()
}
