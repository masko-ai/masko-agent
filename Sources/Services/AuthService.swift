import Foundation
import Observation
import Security
import CryptoKit

/// Manages the user's masko.ai account sign-in state.
///
/// # Flow
///
/// 1. An Add to Mac link while signed out opens the sign-in page
/// 2. Desktop opens `/api/auth/desktop` with its device, state, and PKCE challenge
/// 3. User completes Google OAuth in browser
/// 4. Browser redirects with a short-lived one-time code
/// 5. Desktop exchanges the code plus its PKCE verifier over HTTPS
/// 6. Desktop submits a locally generated credential over HTTPS
/// 7. The server atomically pairs the Mac, registers that credential, and
///    returns only the account profile
/// 8. Desktop stores the credential in Keychain
///
/// # Storage
///
/// - Desktop credential: Keychain (`<bundle id>.auth` / `access-token`, so `com.masko.agent.auth`)
/// - User profile (email, name): UserDefaults (non-sensitive, OK to cache)
/// - OAuth state and PKCE verifier: UserDefaults.app only for the browser round trip
@Observable
@MainActor
final class AuthService {
    static let shared = AuthService()

    // MARK: - Published state

    private(set) var isSignedIn: Bool = false
    private(set) var userEmail: String?
    private(set) var userName: String?
    private(set) var userId: String?

    /// Pending OAuth state nonce. Only valid during an in-flight sign-in.
    private var pendingState: String?
    private var pendingLoginCredential: String?
    /// The PKCE verifier lives in memory only: another program running as
    /// the user could read it from UserDefaults together with the state and
    /// finish a sign-in into its own account. A quit mid-sign-in means
    /// signing in again.
    private var pendingCodeVerifier: String?

    enum AuthCallbackFailure: Equatable, Error {
        case invalidURL
        case missingCodeOrState
        case stateMismatch
        case exchangeRejected
        case networkUnavailable
        case secureStorageUnavailable
    }

    enum StoredSessionValidation: Equatable {
        case noSession
        case validated
        case offlineTrusted
        case rejected
    }

    struct AuthenticatedDesktopContext: Equatable {
        let userId: String
        let credential: String
        let deviceId: String
        let generation: UInt64
    }

    private var sessionGeneration: UInt64 = 0
    private var protectedOperationCount = 0
    private var revocationRetryTask: Task<Void, Never>?
    private let credentialStore: DesktopCredentialStore

    struct PendingSession: Identifiable, Equatable {
        let credential: String
        let userId: String
        let email: String
        let name: String?

        var id: String { userId }
    }

    private struct Profile: Decodable {
        let id: String
        let email: String
        let name: String?
    }

    private struct LoginExchangeResponse: Decodable {
        let profile: Profile
    }

    // MARK: - Init

    init(credentialStore: DesktopCredentialStore = DesktopCredentialStore()) {
        self.credentialStore = credentialStore
        // Load cached state on launch
        self.userEmail = UserDefaults.app.string(forKey: UDKeys.email)
        self.userName = UserDefaults.app.string(forKey: UDKeys.name)
        self.userId = UserDefaults.app.string(forKey: UDKeys.userId)
        self.isSignedIn = (desktopCredential != nil) && (userId != nil)
    }

    // MARK: - Sign in

    /// Build the sign-in URL and return it. Caller opens it in the system browser.
    func signInURL(deviceId: String) -> URL {
        let pending = resolvePendingSignIn()

        var components = URLComponents(string: Constants.maskoBaseURL + "/api/auth/desktop")!
        components.queryItems = [
            URLQueryItem(name: "device", value: deviceId),
            URLQueryItem(name: "state", value: pending.state),
            URLQueryItem(
                name: "code_challenge",
                value: Self.pkceChallenge(for: pending.verifier)
            ),
            URLQueryItem(name: "callback_scheme", value: Constants.maskoURLScheme),
            URLQueryItem(name: "app_version", value: DesktopClientMetadata.version),
            URLQueryItem(name: "app_build", value: DesktopClientMetadata.build)
        ]
        return components.url!
    }

    /// Validate the one-time callback and exchange it over HTTPS without
    /// mutating the current signed-in account.
    func evaluatePendingSession(
        fromCallback url: URL
    ) async -> Result<PendingSession, AuthCallbackFailure> {
        guard Self.isAcceptedCallbackScheme(url.scheme), url.host == "auth" else {
            return .failure(.invalidURL)
        }

        let queryItems = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard let code = queryItems.first(where: { $0.name == "code" })?.value,
              let state = queryItems.first(where: { $0.name == "state" })?.value else {
            print("[AuthService] callback missing code or state")
            return .failure(.missingCodeOrState)
        }

        let expectedState = pendingState ?? UserDefaults.app.string(forKey: UDKeys.pendingState)
        guard let expectedState, state == expectedState else {
            print("[AuthService] callback state mismatch — rejecting (CSRF defense)")
            return .failure(.stateMismatch)
        }

        guard let verifier = pendingCodeVerifier, let credential = pendingLoginCredential ?? credentialStore.readPendingLoginCredential()
        else {
            return .failure(.exchangeRejected)
        }

        let exchange: LoginExchangeResponse
        do {
            exchange = try await exchangeLoginCode(
                code,
                verifier: verifier,
                deviceId: DesktopDeviceIdentity.shared.id,
                credential: credential
            )
        } catch let failure as AuthCallbackFailure {
            return .failure(failure)
        } catch {
            return .failure(.networkUnavailable)
        }

        // Until the user accepts an account switch, this credential is
        // provisional. Queue it durably so a crash cannot orphan it; committing
        // the session removes it, while cancel makes it immediately revocable.
        guard enqueueCredentialRevocation(
            credential: credential,
            deviceId: DesktopDeviceIdentity.shared.id,
            delay: 30 * 60
        ) else {
            return .failure(.secureStorageUnavailable)
        }
        scheduleCredentialRevocationRetry()
        clearPendingSignInState()
        return .success(
            PendingSession(
                credential: credential,
                userId: exchange.profile.id,
                email: exchange.profile.email,
                name: exchange.profile.name
            )
        )
    }

    /// Commit a previously inspected callback session.
    @discardableResult
    private func commitPendingSession(_ session: PendingSession) -> Bool {
        let previousCredential = desktopCredential
        guard writeDesktopCredential(session.credential) else {
            print("[AuthService] could not persist Desktop credential")
            return false
        }
        guard removeCredentialRevocation(credential: session.credential) else {
            if let previousCredential {
                _ = writeDesktopCredential(previousCredential)
            } else {
                _ = clearDesktopCredential()
            }
            print("[AuthService] could not commit Desktop credential queue state")
            return false
        }
        userId = session.userId
        userEmail = session.email
        userName = session.name
        storeCachedProfile(userId: session.userId, email: session.email, name: session.name)
        isSignedIn = true
        sessionGeneration &+= 1
        print("[AuthService] signed in as \(userEmail ?? "?")")
        AnalyticsService.shared.linkToUser(userId: session.userId)
        NotificationCenter.default.post(name: .authDidSignIn, object: nil)
        return true
    }

    // MARK: - Account switching

    /// Replace the current local account after durably queuing the previous
    /// device credential for server revocation. A transport failure cannot
    /// strand the old credential because launch retries the queue.
    func switchAccount(to session: PendingSession) async -> Bool {
        await waitForProtectedOperations()
        let previousCredential = desktopCredential
        if let previousCredential,
           previousCredential != session.credential {
            guard enqueueCredentialRevocation(
                credential: previousCredential,
                deviceId: DesktopDeviceIdentity.shared.id
            ) else {
                return false
            }
        }

        guard commitPendingSession(session) else {
            if let previousCredential,
               previousCredential != session.credential {
                _ = removeCredentialRevocation(credential: previousCredential)
            }
            return false
        }
        scheduleCredentialRevocationRetry()
        await retryPendingCredentialRevocations()
        return true
    }

    func activatePendingSession(_ session: PendingSession) async -> Bool {
        await waitForProtectedOperations()
        return commitPendingSession(session)
    }

    /// Revoke a browser-created session that the user chose not to activate.
    func discardPendingSession(_ session: PendingSession) async {
        guard enqueueCredentialRevocation(
            credential: session.credential,
            deviceId: DesktopDeviceIdentity.shared.id
        ) else { return }
        scheduleCredentialRevocationRetry()
        await retryPendingCredentialRevocations()
    }

    func retryPendingCredentialRevocations() async {
        revocationRetryTask?.cancel()
        revocationRetryTask = nil
        await processPendingCredentialRevocations()
    }

    private func processPendingCredentialRevocations() async {
        let pendingAtStart = credentialStore.loadRevocations()
        var completedCredentials: Set<String> = []
        for revocation in pendingAtStart {
            if revocation.credential == desktopCredential {
                completedCredentials.insert(revocation.credential)
                continue
            }
            if let notBefore = revocation.notBefore, notBefore > Date() {
                continue
            }
            let revoked = await revokeDesktopCredential(
                credential: revocation.credential,
                deviceId: revocation.deviceId
            )
            if revoked { completedCredentials.insert(revocation.credential) }
        }
        let remaining = credentialStore.loadRevocations().filter {
            !completedCredentials.contains($0.credential)
        }
        guard credentialStore.saveRevocations(remaining) else {
            scheduleCredentialRevocationRetry(for: credentialStore.loadRevocations())
            return
        }
        scheduleCredentialRevocationRetry(for: remaining)
    }

    private func scheduleCredentialRevocationRetry(
        for pending: [PendingDesktopCredentialRevocation]? = nil
    ) {
        revocationRetryTask?.cancel()
        revocationRetryTask = nil
        let pending = pending ?? credentialStore.loadRevocations()
        guard !pending.isEmpty else { return }

        let now = Date()
        let hasDueRevocation = pending.contains { revocation in
            guard let notBefore = revocation.notBefore else { return true }
            return notBefore <= now
        }
        let delay: TimeInterval
        if hasDueRevocation {
            delay = 60
        } else {
            delay = max(
                1,
                pending.compactMap { $0.notBefore?.timeIntervalSince(now) }.min() ?? 60
            )
        }
        revocationRetryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.revocationRetryTask = nil
            await self?.processPendingCredentialRevocations()
        }
    }

    @discardableResult
    private func clearLocalSession() -> Bool {
        guard clearDesktopCredential() else { return false }
        clearPendingSignInState()
        isSignedIn = false
        sessionGeneration &+= 1
        userEmail = nil
        userName = nil
        userId = nil
        UserDefaults.app.removeObject(forKey: UDKeys.email)
        UserDefaults.app.removeObject(forKey: UDKeys.name)
        UserDefaults.app.removeObject(forKey: UDKeys.userId)
        AnalyticsService.shared.unlinkUser()
        NotificationCenter.default.post(name: .authDidSignOut, object: nil)
        return true
    }

    private func revokeDesktopCredential(credential: String, deviceId: String) async -> Bool {
        guard let url = URL(string: Constants.maskoBaseURL + "/api/desktop/pair/unpair") else {
            return false
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 8
        DesktopRequestAuthentication.apply(
            to: &request,
            credential: credential,
            deviceId: deviceId
        )
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: [
            "device_id": deviceId,
        ])

        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            guard let httpResponse = response as? HTTPURLResponse,
                  (200..<300).contains(httpResponse.statusCode) else {
                print("[AuthService] server sign-out was not confirmed")
                return false
            }
            print("[AuthService] Desktop credential revoked")
            return true
        } catch {
            // Local sign-out must remain possible while offline. A later
            // sign-in to this account on the same Mac rotates old credentials.
            print("[AuthService] server sign-out unavailable: \(error.localizedDescription)")
            return false
        }
    }

    // MARK: - Authenticated requests

    /// Attach the Authorization header if signed in. Returns nil if not signed in.
    func authorizedRequest(url: URL, method: String = "GET") -> URLRequest? {
        guard let context = authenticatedDesktopContext() else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = method
        DesktopRequestAuthentication.apply(
            to: &request,
            credential: context.credential,
            deviceId: context.deviceId
        )
        return request
    }

    // MARK: - Launch validation

    /// Verify the stored token against the server on launch. If the server
    /// explicitly rejects it (401/403) — e.g. the key was revoked or the backend
    /// was reset, leaving a token that points at data that no longer exists — we
    /// clear the stale session so the app shows "signed out" instead of looking
    /// signed in while every authenticated call silently fails.
    ///
    /// Network/offline and 5xx errors are deliberately ignored: a connectivity
    /// blip must never log the user out.
    func validateStoredSessionOnLaunch() async -> StoredSessionValidation {
        guard isSignedIn, let token = desktopCredential,
              let url = URL(string: Constants.maskoBaseURL + "/api/desktop/me") else {
            return .noSession
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        DesktopRequestAuthentication.apply(
            to: &request,
            credential: token,
            deviceId: DesktopDeviceIdentity.shared.id
        )
        request.timeoutInterval = 15

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return .offlineTrusted
            }

            if http.statusCode == 200 {
                if let profile = try? JSONDecoder().decode(Profile.self, from: data) {
                    applyProfile(profile)
                }
                return .validated
            }

            if [401, 403, 409].contains(http.statusCode) {
                print("[AuthService] stored credential rejected (\(http.statusCode)) on launch, clearing stale session")
                return clearLocalSession() ? .rejected : .offlineTrusted
            }
            // Any other status (5xx etc.) leaves the session intact.
            return .offlineTrusted
        } catch {
            // Offline / transport error: keep the session, do not sign out.
            print("[AuthService] launch session validation skipped (network): \(error)")
            return .offlineTrusted
        }
    }

    func authenticatedDesktopContext() -> AuthenticatedDesktopContext? {
        guard isSignedIn, let userId, let credential = desktopCredential else { return nil }
        return AuthenticatedDesktopContext(
            userId: userId,
            credential: credential,
            deviceId: DesktopDeviceIdentity.shared.id,
            generation: sessionGeneration
        )
    }

    func isCurrent(_ context: AuthenticatedDesktopContext) -> Bool {
        authenticatedDesktopContext() == context
    }

    func beginProtectedDesktopOperation() -> AuthenticatedDesktopContext? {
        guard let context = authenticatedDesktopContext() else { return nil }
        protectedOperationCount += 1
        return context
    }

    func endProtectedDesktopOperation() {
        precondition(protectedOperationCount > 0)
        protectedOperationCount -= 1
    }

    // MARK: - Credential storage

    private var desktopCredential: String? {
        if let cachedDesktopCredential { return cachedDesktopCredential }
        let stored = credentialStore.readActiveCredential()
        cachedDesktopCredential = stored
        return stored
    }

    private var cachedDesktopCredential: String?

    private func writeDesktopCredential(_ credential: String) -> Bool {
        guard credentialStore.writeActiveCredential(credential) else { return false }
        cachedDesktopCredential = credential
        return true
    }

    @discardableResult
    private func clearDesktopCredential() -> Bool {
        guard credentialStore.deleteActiveCredential() else { return false }
        cachedDesktopCredential = nil
        return true
    }

    @discardableResult
    private func enqueueCredentialRevocation(
        credential: String,
        deviceId: String,
        delay: TimeInterval = 0
    ) -> Bool {
        var pending = credentialStore.loadRevocations()
        pending.removeAll { $0.credential == credential }
        let revocation = PendingDesktopCredentialRevocation(
            credential: credential,
            deviceId: deviceId,
            notBefore: Date().addingTimeInterval(delay)
        )
        pending.append(revocation)
        return credentialStore.saveRevocations(Array(pending.suffix(8)))
    }

    @discardableResult
    private func removeCredentialRevocation(credential: String) -> Bool {
        let pending = credentialStore.loadRevocations().filter {
            $0.credential != credential
        }
        return credentialStore.saveRevocations(pending)
    }

    // MARK: - Helpers

    private static let pendingStateTTL: TimeInterval = 30 * 60

    private func resolvePendingSignIn() -> (
        state: String,
        verifier: String,
        credential: String
    ) {
        if let existing = pendingState ?? UserDefaults.app.string(forKey: UDKeys.pendingState),
           let verifier = pendingCodeVerifier,
           let credential = pendingLoginCredential ?? credentialStore.readPendingLoginCredential(),
           let startedAt = UserDefaults.app.object(forKey: UDKeys.pendingStateStartedAt) as? Date,
           Date().timeIntervalSince(startedAt) < Self.pendingStateTTL {
            pendingState = existing
            pendingLoginCredential = credential
            return (existing, verifier, credential)
        }

        let state = generateNonce()
        let verifier = generatePKCEVerifier()
        let credential = generateDesktopCredential()
        pendingState = state
        pendingLoginCredential = credential
        UserDefaults.app.set(state, forKey: UDKeys.pendingState)
        pendingCodeVerifier = verifier
        UserDefaults.app.set(Date(), forKey: UDKeys.pendingStateStartedAt)
        _ = credentialStore.writePendingLoginCredential(credential)
        return (state, verifier, credential)
    }

    private func clearPendingSignInState() {
        pendingState = nil
        pendingLoginCredential = nil
        pendingCodeVerifier = nil
        UserDefaults.app.removeObject(forKey: UDKeys.pendingState)
        UserDefaults.app.removeObject(forKey: UDKeys.pendingCodeVerifier)
        UserDefaults.app.removeObject(forKey: UDKeys.pendingStateStartedAt)
        if !credentialStore.deletePendingLoginCredential() {
            print("[AuthService] could not clear pending Desktop credential")
        }
    }

    private func generateNonce() -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "=", with: "")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "+", with: "-")
    }

    private func generatePKCEVerifier() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes).base64URLEncodedString()
    }

    private func generateDesktopCredential() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return "masko_" + bytes.map { String(format: "%02x", $0) }.joined()
    }

    private static func pkceChallenge(for verifier: String) -> String {
        Data(SHA256.hash(data: Data(verifier.utf8))).base64URLEncodedString()
    }

    private func exchangeLoginCode(
        _ code: String,
        verifier: String,
        deviceId: String,
        credential: String
    ) async throws -> LoginExchangeResponse {
        guard let url = URL(
            string: Constants.maskoBaseURL + "/api/desktop/auth/exchange"
        ) else {
            throw AuthCallbackFailure.exchangeRejected
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "code": code,
            "device_id": deviceId,
            "code_verifier": verifier,
            "credential": credential,
            "client_version": DesktopClientMetadata.version,
            "client_build": DesktopClientMetadata.build,
            "capabilities": DesktopClientMetadata.capabilities,
        ])

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw AuthCallbackFailure.networkUnavailable
            }
            guard http.statusCode == 200 else {
                throw AuthCallbackFailure.exchangeRejected
            }
            return try JSONDecoder().decode(LoginExchangeResponse.self, from: data)
        } catch let failure as AuthCallbackFailure {
            throw failure
        } catch is DecodingError {
            throw AuthCallbackFailure.exchangeRejected
        } catch {
            throw AuthCallbackFailure.networkUnavailable
        }
    }

    private func waitForProtectedOperations() async {
        while protectedOperationCount > 0 {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    private static func isAcceptedCallbackScheme(_ scheme: String?) -> Bool {
        scheme.map(Constants.acceptedURLSchemes.contains) ?? false
    }

    private func applyProfile(_ profile: Profile) {
        userId = profile.id
        userEmail = profile.email
        userName = profile.name
        storeCachedProfile(userId: profile.id, email: profile.email, name: profile.name)
    }

    private func storeCachedProfile(userId: String, email: String, name: String?) {
        UserDefaults.app.set(userId, forKey: UDKeys.userId)
        UserDefaults.app.set(email, forKey: UDKeys.email)
        if let name, !name.isEmpty {
            UserDefaults.app.set(name, forKey: UDKeys.name)
        } else {
            UserDefaults.app.removeObject(forKey: UDKeys.name)
        }
    }

    private enum UDKeys {
        static let userId = "auth_user_id"
        static let email = "auth_user_email"
        static let name = "auth_user_name"
        static let pendingState = "auth_pending_state"
        static let pendingCodeVerifier = "auth_pending_code_verifier"
        static let pendingStateStartedAt = "auth_pending_state_started_at"
    }
}

private extension Data {
    func base64URLEncodedString() -> String {
        base64EncodedString()
            .replacingOccurrences(of: "=", with: "")
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
    }
}

extension Notification.Name {
    /// Fired after a validated Desktop session is committed locally.
    static let authDidSignIn = Notification.Name("masko.auth.didSignIn")
    /// Fired when the stored session is cleared (the server rejected it at
    /// launch).
    static let authDidSignOut = Notification.Name("masko.auth.didSignOut")
}
