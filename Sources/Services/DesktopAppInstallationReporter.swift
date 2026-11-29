import Foundation

/// Durable, account-scoped receipts for Desktop authorization completions and
/// the installed mascot inventory.
/// Performance: lifecycle-only JSON I/O plus one small HTTPS request; no timer
/// or background thread is added to the runtime hot path.
@MainActor
final class DesktopAppInstallationReporter {
    static let shared = DesktopAppInstallationReporter()

    private let client: DesktopAuthorizationClient
    private let ledger: DesktopAppInstallationReceiptLedger
    private var isFlushing = false
    private var flushRequested = false

    init(
        client: DesktopAuthorizationClient = DesktopAuthorizationClient(),
        ledger: DesktopAppInstallationReceiptLedger = DesktopAppInstallationReceiptLedger()
    ) {
        self.client = client
        self.ledger = ledger
    }

    @discardableResult
    func replaceMascotInventory(
        _ mascots: [DesktopInstalledMascotReport],
        userId: String
    ) -> Bool {
        let persisted = ledger.replaceMascotInventory(mascots, userId: userId)
        if !persisted {
            print("[masko-agent] could not persist Mascot inventory")
        }
        if isFlushing { flushRequested = true }
        return persisted
    }

    @discardableResult
    func recordAppliedAuthorization(
        authorizationId: String,
        mascotInventory: [DesktopInstalledMascotReport]?,
        userId: String
    ) -> Bool {
        let persisted = ledger.recordAppliedAuthorization(
            authorizationId: authorizationId,
            mascotInventory: mascotInventory,
            userId: userId
        )
        if !persisted {
            print("[masko-agent] could not persist applied authorization receipt")
        }
        if isFlushing { flushRequested = true }
        return persisted
    }

    func flushCurrentAccount() async {
        if isFlushing {
            flushRequested = true
            return
        }
        guard let authContext = AuthService.shared.beginProtectedDesktopOperation() else {
            return
        }

        isFlushing = true
        defer {
            isFlushing = false
            AuthService.shared.endProtectedDesktopOperation()
        }

        repeat {
            flushRequested = false
            let receipts = ledger.load(userId: authContext.userId)
            for receipt in receipts {
                do {
                    switch receipt.kind {
                    case .authorizationCompletion(let authorizationId):
                        try await client.complete(
                            authorizationId: authorizationId,
                            deviceId: authContext.deviceId,
                            apiKey: authContext.credential
                        )
                    case .inventory:
                        // App packages no longer exist; an old app inventory
                        // receipt is acknowledged without being sent.
                        break
                    case .mascotInventory(let mascots):
                        try await client.synchronizeInstalledMascots(
                            mascots,
                            deviceId: authContext.deviceId,
                            apiKey: authContext.credential
                        )
                    }
                    guard AuthService.shared.isCurrent(authContext) else { return }
                    if !ledger.acknowledge(
                        id: receipt.id,
                        userId: authContext.userId
                    ) {
                        print("[masko-agent] could not acknowledge installation receipt id=\(receipt.id)")
                        return
                    }
                } catch {
                    print("[masko-agent] app installation receipt retry pending id=\(receipt.id) error=\(error)")
                }
            }
        } while flushRequested
    }
}
