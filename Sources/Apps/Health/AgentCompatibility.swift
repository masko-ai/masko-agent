import Foundation

// Exact agent versions whose unstable payloads Masko was tested against.
// The health probes and settings flag any other installed version for review.

enum KimiCodeCompatibility {
    /// Kimi's hook payloads are not a stable external contract. Keep this
    /// version visible in Apps so a CLI update prompts a focused review.
    static let testedVersion = "0.36.1"

    static func requiresReview(installedVersion: String) -> Bool {
        let version = installedVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !version.isEmpty,
              version != "not-detected",
              version != "not-installed" else { return false }
        return version != testedVersion
    }
}

enum OpenCodeCompatibility {
    /// Direct question and permission replies use OpenCode's injected legacy
    /// plugin client, which is not a stable public contract. Keep this exact
    /// tested version visible in settings and health diagnostics.
    static let testedVersion = "1.18.18"

    static func requiresReview(installedVersion: String) -> Bool {
        let normalized = installedVersion
            .replacingOccurrences(of: "opencode", with: "", options: .caseInsensitive)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty,
              normalized != "not-detected",
              normalized != "not-installed" else { return false }
        return normalized != testedVersion
    }
}

enum GrokBuildCompatibility {
    /// Grok's hook and shared-leader payloads are not a stable external
    /// contract. Keep the tested version visible so updates trigger review.
    static let testedVersion = "1.0.4"

    static func requiresReview(installedVersion: String) -> Bool {
        let version = installedVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !version.isEmpty,
              version != "not-detected",
              version != "not-installed" else { return false }
        return version != testedVersion
    }
}
