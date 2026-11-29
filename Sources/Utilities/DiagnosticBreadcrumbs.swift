import Foundation

/// Small release-safe breadcrumbs for crash and operational diagnosis. The
/// developer timeline is debug-only; lifecycle facts must not be duplicated
/// here merely to make a second causal log. Never pass user content, paths,
/// URLs, or request payloads as breadcrumb properties.
enum DiagnosticBreadcrumbs {
    private static let queue = DispatchQueue(label: "com.masko.agent.diagnostic-breadcrumbs")
    private static let maxLogBytes: UInt64 = 2 * 1024 * 1024

    /// One non-daily file with a single rotated copy, `breadcrumbs.log.1`.
    static let logURL = LocalStorage.appSupportDir
        .appendingPathComponent("diagnostics", isDirectory: true)
        .appendingPathComponent("breadcrumbs.log")

    static func mark(_ event: String, _ properties: [String: CustomStringConvertible] = [:]) {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let timestamp = formatter.string(from: Date())
        let suffix = properties
            .sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value)" }
            .joined(separator: " ")
        let line = suffix.isEmpty
            ? "\(timestamp) \(event)"
            : "\(timestamp) \(event) \(suffix)"

        print("[diagnostic] \(line)")
        queue.async {
            guard let data = (line + "\n").data(using: .utf8) else { return }
            DiagnosticFile.append(data, to: logURL, maxBytes: maxLogBytes, rotatedCopies: 1)
        }
    }
}
