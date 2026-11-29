import Foundation

@Observable
@MainActor
final class IDEExtensionStatusStore {
    enum RefreshReason: String {
        case startup
        case installAction = "install_action"
        case uninstallAction = "uninstall_action"
    }

    private let statusProvider: @Sendable () -> [ExtensionInstaller.IDEStatus]
    private var refreshTask: Task<Void, Never>?
    private var lastRefreshStartedAt: Date?
    private static let minimumRefreshInterval: TimeInterval = 1.0

    private(set) var statuses: [ExtensionInstaller.IDEStatus] = []
    private(set) var isRefreshing = false
    private(set) var lastRefreshedAt: Date?

    init(statusProvider: @escaping @Sendable () -> [ExtensionInstaller.IDEStatus] = { ExtensionInstaller.allIDEStatuses() }) {
        self.statusProvider = statusProvider
    }

    func refresh(
        reason: RefreshReason,
        force: Bool = false,
        syncRuntimeGate: Bool = true,
        upgradeIfInstalled: Bool = false
    ) {
        if isRefreshing { return }
        if !force,
           let lastRefreshStartedAt,
           Date().timeIntervalSince(lastRefreshStartedAt) < Self.minimumRefreshInterval {
            return
        }

        lastRefreshStartedAt = Date()
        isRefreshing = true

        refreshTask = Task.detached(priority: .utility) { [statusProvider] in
            let fresh = statusProvider()
            await MainActor.run {
                self.statuses = fresh
                self.lastRefreshedAt = Date()
                self.isRefreshing = false
                if syncRuntimeGate {
                    self.syncRuntimeGate(from: fresh, reason: reason)
                }
                if upgradeIfInstalled, fresh.contains(where: { $0.isInstalled }) {
                    ExtensionInstaller.upgradeIfNeeded()
                }
                self.reportProbeFailures(fresh, reason: reason)
            }
        }
    }

    func install(command: String) async throws {
        try await runAction(operation: "ide_extension_install", ideCommand: command) {
            try ExtensionInstaller.install(command: command)
        }
        refresh(reason: .installAction, force: true)
    }

    func uninstall(command: String) async throws {
        try await runAction(operation: "ide_extension_uninstall", ideCommand: command) {
            try ExtensionInstaller.uninstall(command: command)
        }
        refresh(reason: .uninstallAction, force: true)
    }

    private func runAction(
        operation: String,
        ideCommand: String,
        action: @escaping @Sendable () throws -> Void
    ) async throws {
        do {
            try await Task.detached(priority: .userInitiated) {
                try action()
            }.value
        } catch {
            AnalyticsService.shared.captureOperationalError(
                error,
                operation: operation,
                properties: ["ide_command": ideCommand]
            )
            throw error
        }
    }

    private func syncRuntimeGate(from statuses: [ExtensionInstaller.IDEStatus], reason: RefreshReason) {
        guard !statuses.isEmpty else { return }
        let anyInstalled = statuses.contains { $0.isInstalled }
        if let runtimeGateValue = Self.runtimeGateValue(for: statuses) {
            UserDefaults.app.set(runtimeGateValue, forKey: "ideExtensionEnabled")
        }
        AnalyticsService.shared.track(.ideExtensionStatusRefreshed, properties: [
            "reason": reason.rawValue,
            "detected_count": statuses.filter(\.isDetected).count,
            "installed_count": statuses.filter(\.isInstalled).count,
            "failed_count": statuses.filter { $0.checkError != nil }.count,
            "failure_kinds": statuses.compactMap { $0.probeFailure?.kind.rawValue }.sorted(),
            "any_installed": anyInstalled,
        ])
        print(
            "[masko-agent] IDE extension status" +
                " reason=\(reason.rawValue)" +
                " detected=\(statuses.filter(\.isDetected).count)" +
                " installed=\(statuses.filter(\.isInstalled).count)" +
                " failed=\(statuses.filter { $0.probeFailure != nil }.count)"
        )
    }

    static func runtimeGateValue(for statuses: [ExtensionInstaller.IDEStatus]) -> Bool? {
        guard !statuses.isEmpty else { return nil }
        if statuses.contains(where: { $0.isInstalled }) {
            return true
        }
        if statuses.contains(where: { $0.probeFailure != nil }) {
            return nil
        }
        return false
    }

    private func reportProbeFailures(_ statuses: [ExtensionInstaller.IDEStatus], reason: RefreshReason) {
        for status in statuses {
            guard let failure = status.probeFailure,
                  failure.kind.isOperationalError else { continue }
            let error = IDEExtensionStatusError(
                message: failure.message
            )
            AnalyticsService.shared.captureOperationalError(
                error,
                operation: "ide_extension_status_probe",
                properties: [
                    "reason": reason.rawValue,
                    "ide_command": status.command,
                    "ide_name": status.name,
                    "failure_kind": failure.kind.rawValue,
                ]
            )
        }
    }
}

private struct IDEExtensionStatusError: Error, LocalizedError {
    let message: String

    var errorDescription: String? { message }
}
