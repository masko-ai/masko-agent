import Foundation

/// The reply-once state every bridge transport shares: a request is answered
/// by Masko or closed by the agent, exactly once, from any thread.
///
/// More than one party may watch one request (the connector that keeps a map
/// of open requests, and Control that shows the card): every handler runs
/// exactly once when the agent closes first, and none runs after Masko
/// replied (invariant I26).
final class ReplyOnce {
    private let lock = NSLock()
    private var alive = true
    private var remoteCloseHandlers: [() -> Void] = []
    private var endHandlers: [() -> Void] = []

    var isAlive: Bool {
        lock.lock()
        defer { lock.unlock() }
        return alive
    }

    /// Claims the one reply. False when the request was already answered or
    /// closed, so the caller must not send anything. Runs the end handlers.
    func resolve() -> Bool {
        lock.lock()
        guard alive else { lock.unlock(); return false }
        alive = false
        remoteCloseHandlers.removeAll()
        let ended = endHandlers
        endHandlers.removeAll()
        lock.unlock()
        ended.forEach { $0() }
        return true
    }

    /// Marks the request closed by the agent and runs every remote close
    /// handler, then every end handler, once. Network callbacks pass
    /// `onMainQueue` so the handlers run where the interaction store lives.
    func closeFromRemote(onMainQueue: Bool = false) {
        lock.lock()
        guard alive else { lock.unlock(); return }
        alive = false
        let handlers = remoteCloseHandlers + endHandlers
        remoteCloseHandlers.removeAll()
        endHandlers.removeAll()
        lock.unlock()
        if onMainQueue {
            DispatchQueue.main.async { handlers.forEach { $0() } }
        } else {
            handlers.forEach { $0() }
        }
    }

    /// Keeps `handler` for a later remote close and returns true. When the
    /// request is already over it runs `handler` now and returns false.
    @discardableResult
    func onRemoteClose(_ handler: @escaping () -> Void) -> Bool {
        lock.lock()
        guard alive else {
            lock.unlock()
            handler()
            return false
        }
        remoteCloseHandlers.append(handler)
        lock.unlock()
        return true
    }

    /// Runs `handler` once when the request ends in any way: Masko replied
    /// or the agent closed it. Runs it now when the request is already over.
    func onEnd(_ handler: @escaping () -> Void) {
        lock.lock()
        guard alive else {
            lock.unlock()
            handler()
            return
        }
        endHandlers.append(handler)
        lock.unlock()
    }
}

/// A reply-once transport whose own source can close it, for example when
/// the agent answers in its terminal or a newer request replaces it.
protocol SourceClosableTransport: ResponseTransport {
    func closeFromSource()
}
