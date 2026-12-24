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
    private var generation: UInt64 = 0
    private var pendingTask: Task<Void, Never>?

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

    private func enqueue(priority: TaskPriority, _ work: @escaping @Sendable (Vault) -> (items: [VaultItem], errors: [String])) {
        generation &+= 1
        let gen = generation
        let previous = pendingTask
        let vault = self.vault
        pendingTask = Task { @MainActor [weak self] in
            await previous?.value
            let result = await Task.detached(priority: priority) { work(vault) }.value
            guard let self, self.generation == gen else { return }
            self.items = result.items
            if !result.errors.isEmpty {
                self.notice = result.errors.prefix(3).joined(separator: " ")
            }
        }
    }

    func refresh() {
        enqueue(priority: .utility) { vault in
            vault.itemsWithErrors()
        }
    }

    func purgeExpired() {
        let retention = self.retention
        enqueue(priority: .utility) { vault in
            vault.purgeExpired(retention: retention)
            return vault.itemsWithErrors()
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
        generation &+= 1
        let gen = generation
        let previous = pendingTask
        let vault = self.vault
        let task = Task { @MainActor [weak self] () -> [URL] in
            await previous?.value
            let (urls, failures, loaded) = await Task.detached(priority: .userInitiated) { () -> ([URL], [String], (items: [VaultItem], errors: [String])) in
                var urls: [URL] = []
                var failures: [String] = []
                for item in items {
                    do {
                        urls.append(try vault.restore(item, onConflict: keepBoth ? .keepBoth : .fail))
                    } catch {
                        failures.append(error.localizedDescription)
                    }
                }
                return (urls, failures, vault.itemsWithErrors())
            }.value
            guard let self else { return urls }
            let messages = failures + loaded.errors
            self.notice = messages.isEmpty ? nil : messages.prefix(3).joined(separator: " ")
            if self.generation == gen {
                self.items = loaded.items
            }
            return urls
        }
        pendingTask = Task { _ = await task.value }
        return await task.value
    }

    func restore(batch: UUID) async -> [URL] {
        let items = await Task.detached(priority: .userInitiated) { [vault] in vault.items(inBatch: batch) }.value
        return await restore(items, keepBoth: true)
    }

    func deleteNow(_ items: [VaultItem]) {
        enqueue(priority: .userInitiated) { vault in
            vault.purge(items)
            return vault.itemsWithErrors()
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
