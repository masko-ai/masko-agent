import Foundation

enum DesktopAppInstallationReceiptKind: Codable, Equatable {
    case authorizationCompletion(String)
    /// App package inventory from earlier builds. Still decoded so a receipt
    /// file holding one keeps its mascot receipts; it is dropped unsent.
    case inventory([DesktopInstalledAppReport])
    case mascotInventory([DesktopInstalledMascotReport])
}

struct DesktopAppInstallationReceipt: Codable, Equatable, Identifiable {
    let id: UUID
    let createdAt: Date
    let kind: DesktopAppInstallationReceiptKind
}

/// Durable account-scoped outbox for Desktop installation lifecycle reports.
/// Every mutation reloads current storage and writes a verified atomic snapshot,
/// preventing an awaited network flush from overwriting receipts added later.
final class DesktopAppInstallationReceiptLedger {
    private let filename: String

    init(filename: String = "desktop-app-installation-receipts.json") {
        self.filename = filename
    }

    /// Persist the completion receipt and its resulting inventory snapshot in
    /// one atomic file replacement. The caller must not acknowledge the deep
    /// link unless this succeeds.
    @discardableResult
    func recordAppliedAuthorization(
        authorizationId: String,
        mascotInventory: [DesktopInstalledMascotReport]?,
        userId: String
    ) -> Bool {
        var receipts = load(userId: userId)
        if !receipts.contains(where: { receipt in
            guard case let .authorizationCompletion(existingId) = receipt.kind else {
                return false
            }
            return existingId == authorizationId
        }) {
            receipts.append(
                DesktopAppInstallationReceipt(
                    id: UUID(),
                    createdAt: Date(),
                    kind: .authorizationCompletion(authorizationId)
                )
            )
        }

        if let mascotInventory {
            receipts.removeAll {
                if case .mascotInventory = $0.kind { return true }
                return false
            }
            receipts.append(
                DesktopAppInstallationReceipt(
                    id: UUID(),
                    createdAt: Date(),
                    kind: .mascotInventory(mascotInventory)
                )
            )
        }
        return save(receipts, userId: userId)
    }

    @discardableResult
    func replaceMascotInventory(
        _ mascots: [DesktopInstalledMascotReport],
        userId: String
    ) -> Bool {
        var receipts = load(userId: userId)
        receipts.removeAll {
            if case .mascotInventory = $0.kind { return true }
            return false
        }
        receipts.append(
            DesktopAppInstallationReceipt(
                id: UUID(),
                createdAt: Date(),
                kind: .mascotInventory(mascots)
            )
        )
        return save(receipts, userId: userId)
    }

    func load(userId: String) -> [DesktopAppInstallationReceipt] {
        let url = storageURL(userId: userId)
        guard let data = try? Data(contentsOf: url) else { return [] }
        do {
            return try JSONDecoder().decode(
                [DesktopAppInstallationReceipt].self,
                from: data
            )
        } catch {
            print("[masko-agent] installation receipt decode failed: \(error)")
            return []
        }
    }

    @discardableResult
    func acknowledge(id: UUID, userId: String) -> Bool {
        var latest = load(userId: userId)
        latest.removeAll { $0.id == id }
        return save(latest, userId: userId)
    }

    private func storageURL(userId: String) -> URL {
        LocalStorage.userScopedDir(for: userId).appendingPathComponent(filename)
    }

    private func save(
        _ receipts: [DesktopAppInstallationReceipt],
        userId: String
    ) -> Bool {
        let url = storageURL(userId: userId)
        do {
            let data = try JSONEncoder().encode(receipts)
            try data.write(to: url, options: .atomic)
            let verified = try Data(contentsOf: url)
            return try JSONDecoder().decode(
                [DesktopAppInstallationReceipt].self,
                from: verified
            ) == receipts
        } catch {
            print("[masko-agent] installation receipt save failed: \(error)")
            return false
        }
    }
}
