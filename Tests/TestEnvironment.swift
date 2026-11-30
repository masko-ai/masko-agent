import Foundation
import XCTest

/// Per-test filesystem sandbox.
///
/// Every test that constructs a real ``NotificationStore`` must pass
/// one of these directories in via `init(storageDirectory:)` so no
/// state leaks into `~/Library/Application Support/masko-agent/`.
/// Keeps every run self-contained to the OS temp dir and gets cleaned
/// up in `tearDown`.
///
/// Usage:
/// ```swift
/// private var sandbox: TestSandbox!
/// override func setUp() async throws {
///     sandbox = TestSandbox()
///     store = NotificationStore(storageDirectory: sandbox.directory)
/// }
/// override func tearDown() async throws {
///     store.stopTimers()
///     sandbox.cleanup()
/// }
/// ```
final class TestSandbox {
    let directory: URL

    init(label: String = #function) {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("masko-tests", isDirectory: true)
        let slug = label
            .replacingOccurrences(of: "()", with: "")
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: "-")
        self.directory = base.appendingPathComponent(
            "\(slug)-\(UUID().uuidString)",
            isDirectory: true
        )
        try? FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: directory)
    }
}

/// Lets tasks queued on the main actor run before the test asserts.
@MainActor
func drainMainActor() async {
    await Task.yield()
    try? await Task.sleep(nanoseconds: 20_000_000)
    await Task.yield()
}

/// Keeps scheduled actions until the test runs them one by one.
@MainActor
final class SchedulerSpy {
    private var actions: [@MainActor () -> Void] = []

    var pendingCount: Int {
        actions.count
    }

    func schedule(_ action: @escaping @MainActor () -> Void) {
        actions.append(action)
    }

    func runNext() {
        let action = actions.removeFirst()
        action()
    }
}
