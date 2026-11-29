import Foundation
@testable import masko

/// A file watcher the test drives by hand. `poll()` asks for the scan the
/// production watcher asks for on its periodic timer, which is also what it
/// does every second when FSEvents cannot start.
final class ManualSessionFileWatcher: SessionFileChangeWatching {
    var onChange: ((SessionFileChange) -> Void)?

    func start() throws {}
    func stop() {}

    /// The scan the production watcher runs right after it starts.
    @MainActor
    func startup() async {
        onChange?(.reconciliationRequired(.startup))
        await Self.drainMainActor()
    }

    @MainActor
    func poll() async {
        onChange?(.reconciliationRequired(.periodic))
        await Self.drainMainActor()
    }

    /// The monitors hand lines to the main actor in tasks. Yielding a few
    /// times lets those tasks run before the test asserts.
    @MainActor
    static func drainMainActor() async {
        for _ in 0..<5 { await Task.yield() }
    }
}
