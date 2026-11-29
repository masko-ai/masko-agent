import Foundation
import Security

struct PendingDesktopCredentialRevocation: Codable, Equatable {
    let credential: String
    let deviceId: String
    let notBefore: Date?

    // Keep the existing on-disk key so released queues remain readable while
    // the code uses the correct credential terminology.
    private enum CodingKeys: String, CodingKey {
        case credential = "token"
        case deviceId
        case notBefore
    }
}

/// Owns durable Desktop credential material. Session decisions stay in
/// `AuthService`; this type only performs verified storage operations.
final class DesktopCredentialStore {
    private let bundleIdentifier: String
    private let defaults: UserDefaults

    init(
        bundleIdentifier: String = AppIdentity.bundleIdentifier,
        defaults: UserDefaults = .app
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.defaults = defaults
    }

    func readActiveCredential() -> String? {
        #if DEBUG
        return defaults.string(forKey: activeCredentialDefaultsKey)
        #else
        // Only this app's own service. Masko for Mac keeps its sign-in under
        // `com.masko.desktop.auth`; Masko Agent never reads or moves it.
        return readKeychain(service: activeCredentialService)
        #endif
    }

    @discardableResult
    func writeActiveCredential(_ credential: String) -> Bool {
        #if DEBUG
        defaults.set(credential, forKey: activeCredentialDefaultsKey)
        return defaults.string(forKey: activeCredentialDefaultsKey) == credential
        #else
        return writeKeychain(credential, service: activeCredentialService)
            && readKeychain(service: activeCredentialService) == credential
        #endif
    }

    @discardableResult
    func deleteActiveCredential() -> Bool {
        #if DEBUG
        defaults.removeObject(forKey: activeCredentialDefaultsKey)
        return defaults.object(forKey: activeCredentialDefaultsKey) == nil
        #else
        return deleteKeychain(service: activeCredentialService)
            && readKeychain(service: activeCredentialService) == nil
        #endif
    }

    func readPendingLoginCredential() -> String? {
        #if DEBUG
        return defaults.string(forKey: pendingLoginDefaultsKey)
        #else
        return readKeychain(service: pendingLoginService)
        #endif
    }

    @discardableResult
    func writePendingLoginCredential(_ credential: String) -> Bool {
        #if DEBUG
        defaults.set(credential, forKey: pendingLoginDefaultsKey)
        return defaults.string(forKey: pendingLoginDefaultsKey) == credential
        #else
        return writeKeychain(credential, service: pendingLoginService)
            && readKeychain(service: pendingLoginService) == credential
        #endif
    }

    @discardableResult
    func deletePendingLoginCredential() -> Bool {
        #if DEBUG
        defaults.removeObject(forKey: pendingLoginDefaultsKey)
        return defaults.object(forKey: pendingLoginDefaultsKey) == nil
        #else
        return deleteKeychain(service: pendingLoginService)
            && readKeychain(service: pendingLoginService) == nil
        #endif
    }

    func loadRevocations() -> [PendingDesktopCredentialRevocation] {
        let encoded: String?
        #if DEBUG
        encoded = defaults.string(forKey: pendingRevocationsDefaultsKey)
        #else
        encoded = readKeychain(service: pendingRevocationsService)
        #endif
        guard let encoded,
              let data = encoded.data(using: .utf8),
              let pending = try? JSONDecoder().decode(
                [PendingDesktopCredentialRevocation].self,
                from: data
              ) else {
            return []
        }
        return pending
    }

    @discardableResult
    func saveRevocations(_ pending: [PendingDesktopCredentialRevocation]) -> Bool {
        if pending.isEmpty {
            #if DEBUG
            defaults.removeObject(forKey: pendingRevocationsDefaultsKey)
            return defaults.object(forKey: pendingRevocationsDefaultsKey) == nil
            #else
            return deleteKeychain(service: pendingRevocationsService)
                && readKeychain(service: pendingRevocationsService) == nil
            #endif
        }

        guard let data = try? JSONEncoder().encode(pending),
              let encoded = String(data: data, encoding: .utf8) else {
            return false
        }
        #if DEBUG
        defaults.set(encoded, forKey: pendingRevocationsDefaultsKey)
        return defaults.string(forKey: pendingRevocationsDefaultsKey) == encoded
        #else
        return writeKeychain(encoded, service: pendingRevocationsService)
            && readKeychain(service: pendingRevocationsService) == encoded
        #endif
    }

    private var activeCredentialService: String { "\(bundleIdentifier).auth" }
    private var pendingLoginService: String { "\(activeCredentialService).pending-login" }
    private var pendingRevocationsService: String { "\(activeCredentialService).pending-revocations" }
    private var activeCredentialDefaultsKey: String { "debug-auth-access-token.\(bundleIdentifier)" }
    private var pendingLoginDefaultsKey: String { "debug-auth-pending-login.\(bundleIdentifier)" }
    private var pendingRevocationsDefaultsKey: String { "debug-auth-pending-revocations.\(bundleIdentifier)" }

    private func keychainQuery(service: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "access-token"
        ]
    }

    private func writeKeychain(_ value: String, service: String) -> Bool {
        let data = Data(value.utf8)
        let query = keychainQuery(service: service)
        let updateStatus = SecItemUpdate(
            query as CFDictionary,
            [kSecValueData as String: data] as CFDictionary
        )
        switch updateStatus {
        case errSecSuccess:
            return true
        case errSecItemNotFound:
            var addQuery = query
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
            return SecItemAdd(addQuery as CFDictionary, nil) == errSecSuccess
        default:
            return false
        }
    }

    private func readKeychain(service: String) -> String? {
        var query = keychainQuery(service: service)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private func deleteKeychain(service: String) -> Bool {
        let status = SecItemDelete(keychainQuery(service: service) as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}
