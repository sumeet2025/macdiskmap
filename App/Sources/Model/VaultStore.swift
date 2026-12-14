import Foundation
import SwiftUI
import MacDiskMapKit

/// The Undo banner shown right after a delete into the vault.
struct UndoDeletion: Identifiable, Equatable {
    let id = UUID()
    let batchID: UUID
    let count: Int
    let bytes: Int64
    let firstName: String
}

/// What's in the vault, the retention setting, and the hourly purge.
@MainActor
final class VaultStore: ObservableObject {
    let vault: Vault

    @Published private(set) var items: [VaultItem] = []
    @Published var notice: String?
    @Published var retention: VaultRetention = VaultStore.readRetention() {
        didSet {
            UserDefaults.standard.set(retention.rawValue, forKey: VaultStore.retentionKey)
            if retention != oldValue { purgeExpired() }
        }
    }

    var totalBytes: Int64 { items.reduce(0) { $0 + $1.size } }

    private static let retentionKey = "MacDiskMap.vaultRetentionDays"
    private var timer: Timer?

    init(vault: Vault = Vault()) {
        self.vault = vault
    }

    /// Purges expired items now and then every hour, and loads the list.
    func start() {
        purgeExpired()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.purgeExpired() }
        }
    }

    func refresh() {
        let vault = self.vault
        Task { @MainActor [weak self] in
            let list = await Task.detached(priority: .utility) { vault.items() }.value
            self?.items = list
        }
    }

    func purgeExpired() {
        let vault = self.vault
        let retention = self.retention
        Task { @MainActor [weak self] in
            let list = await Task.detached(priority: .utility) { () -> [VaultItem] in
                vault.purgeExpired(retention: retention)
                return vault.items()
            }.value
            self?.items = list
        }
    }

    func daysLeft(_ item: VaultItem) -> Int? {
        item.daysLeft(retention, now: Date())
    }

    func isTaken(_ item: VaultItem) -> Bool {
        vault.originalPathIsTaken(item)
    }

    /// Restores items; `keepBoth` restores a renamed copy when the original path is taken.
    /// Returns the URLs that were put back.
    func restore(_ items: [VaultItem], keepBoth: Bool) async -> [URL] {
        let vault = self.vault
        let (urls, failures) = await Task.detached(priority: .userInitiated) { () -> ([URL], [String]) in
            var urls: [URL] = []
            var failures: [String] = []
            for item in items {
                do {
                    urls.append(try vault.restore(item, onConflict: keepBoth ? .keepBoth : .fail))
                } catch {
                    failures.append(error.localizedDescription)
                }
            }
            return (urls, failures)
        }.value
        notice = failures.isEmpty ? nil : failures.prefix(3).joined(separator: " ")
        refresh()
        return urls
    }

    func restore(batch: UUID) async -> [URL] {
        let items = await Task.detached(priority: .userInitiated) { [vault] in vault.items(inBatch: batch) }.value
        return await restore(items, keepBoth: true)
    }

    func deleteNow(_ items: [VaultItem]) {
        let vault = self.vault
        Task { @MainActor [weak self] in
            let list = await Task.detached(priority: .userInitiated) { () -> [VaultItem] in
                vault.purge(items)
                return vault.items()
            }.value
            self?.items = list
        }
    }

    func empty() {
        deleteNow(items)
    }

    private static func readRetention() -> VaultRetention {
        guard UserDefaults.standard.object(forKey: retentionKey) != nil else { return .standard }
        return VaultRetention(rawValue: UserDefaults.standard.integer(forKey: retentionKey)) ?? .standard
    }
}
