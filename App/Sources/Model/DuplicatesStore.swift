import Foundation
import SwiftUI
import AppKit
import MacDiskMapKit

/// Duplicate search for one scan: progress, results and which copies are picked for removal.
@MainActor
final class DuplicatesStore: ObservableObject {
    enum Phase {
        case idle
        case running(DuplicateProgress?)
        case finished
    }

    let sessionKey: String
    let rootName: String

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var report = DuplicateReport()
    @Published var filter: DuplicateFinder.Filter = .all
    /// Paths picked for removal.
    @Published var selected: Set<String> = []
    @Published var keepRule: DuplicateKeepRule = .oldest
    /// Shown when a pick was refused, such as selecting every copy in a group.
    @Published var notice: String?

    private var cancel: TransferCancel?
    /// When the current (or last) search started.
    @Published private(set) var startedAt: Date?
    /// When the search stopped, finished or was cancelled; nil while it runs.
    @Published private(set) var endedAt: Date?

    init(sessionKey: String, rootName: String) {
        self.sessionKey = sessionKey
        self.rootName = rootName
    }

    var isRunning: Bool {
        if case .running = phase { return true }
        return false
    }

    /// The latest progress of a running search.
    var progress: DuplicateProgress? {
        if case .running(let progress) = phase { return progress }
        return nil
    }

    /// Seconds the search has been running, frozen once it stops.
    func elapsed(at now: Date = Date()) -> TimeInterval {
        guard let startedAt else { return 0 }
        return max(0, (endedAt ?? now).timeIntervalSince(startedAt))
    }

    /// "Searching for duplicates…" with the elapsed time and, once it can be estimated,
    /// the time left in the current step. For places that show the search in the background.
    func runningStatus(at now: Date = Date()) -> String {
        var text = "Searching for duplicates… \(DuplicateTiming.elapsedString(elapsed(at: now)))"
        if let left = progress?.estimatedSecondsLeft(at: now) {
            text += " · \(DuplicateTiming.remainingString(left))"
        }
        return text
    }

    var hasResults: Bool {
        if case .finished = phase { return true }
        return false
    }

    /// Groups matching the filter, biggest waste first.
    var groups: [DuplicateGroup] {
        filter == .all ? report.groups : report.groups.filter(\.isPhotoOrVideo)
    }

    var wastedBytes: Int64 { groups.reduce(0) { $0 + $1.wastedBytes } }

    /// Every duplicate group regardless of the filter, for the reclaimable-space estimate.
    var totalWastedBytes: Int64 { report.wastedBytes }

    var selectedBytes: Int64 { DuplicateFinder.bytes(of: selected, in: report.groups) }

    func start(root: FileNode) {
        cancel?.set()
        let flag = TransferCancel()
        cancel = flag
        phase = .running(nil)
        startedAt = Date()
        endedAt = nil
        selected = []
        notice = nil
        Task { @MainActor [weak self] in
            let result = await Task.detached(priority: .userInitiated) { () -> DuplicateReport in
                var lastSent = Date.distantPast
                return DuplicateFinder().find(in: root, progress: { progress in
                    let now = Date()
                    guard now.timeIntervalSince(lastSent) > 0.1 || progress.fraction >= 1 else { return }
                    lastSent = now
                    Task { @MainActor [weak self] in
                        guard let self, self.cancel === flag, self.isRunning else { return }
                        self.phase = .running(progress)
                    }
                }, isCancelled: { flag.isSet })
            }.value
            guard let self, self.cancel === flag else { return }
            self.cancel = nil
            self.endedAt = Date()
            if result.cancelled {
                self.phase = .idle
            } else {
                self.report = result
                self.phase = .finished
            }
        }
    }

    func stop() {
        cancel?.set()
        cancel = nil
        if isRunning { endedAt = Date() }
        phase = report.groups.isEmpty ? .idle : .finished
    }

    /// Picks every copy but one in each visible group, never protected files.
    func autoSelect(rule: DuplicateKeepRule, isProtected: (String) -> Bool) {
        keepRule = rule
        selected = DuplicateFinder.autoSelect(groups, rule: rule, isProtected: isProtected)
        notice = nil
    }

    /// Toggles one copy, refusing to pick the last unpicked copy in its group.
    func toggle(_ file: DuplicateFile, in group: DuplicateGroup) {
        if selected.contains(file.path) {
            selected.remove(file.path)
            notice = nil
            return
        }
        let others = group.files.filter { $0.path != file.path }
        if others.allSatisfy({ selected.contains($0.path) }) {
            notice = "Keep at least one copy of “\(file.name)”."
            NSSound.beep()
            return
        }
        selected.insert(file.path)
        notice = nil
    }

    /// Drops removed files from the results; groups with one copy left disappear.
    func removeDeleted(_ paths: Set<String>) {
        guard !paths.isEmpty else { return }
        report.groups = report.groups.compactMap { group in
            let files = group.files.filter { !paths.contains($0.path) }
            return files.count > 1 ? DuplicateGroup(id: group.id, size: group.size, files: files) : nil
        }
        selected.subtract(paths)
    }
}
