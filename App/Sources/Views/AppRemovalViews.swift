import SwiftUI
import MacDiskMapKit

/// Confirmation before uninstalling apps or clearing their data. Lists what will go and how much
/// space it frees; the destructive button is never the default, so Return doesn't trigger it.
struct AppRemovalConfirmSheet: View {
    let pending: PendingAppRemoval
    let warning: String
    let onConfirm: () -> Void
    let onCancel: () -> Void

    private static let listedLimit = 12

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: pending.action == .uninstall ? "trash" : "eraser")
                    .font(.system(size: 28))
                    .foregroundStyle(.red)
                VStack(alignment: .leading, spacing: 6) {
                    Text(headline).font(.headline)
                    Text(warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            VStack(alignment: .leading, spacing: 3) {
                ForEach(pending.items.prefix(Self.listedLimit)) { item in
                    HStack {
                        Text(item.name).lineLimit(1)
                        Spacer(minLength: 12)
                        Text(SizeFormatter.string(item.bytes))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    .help(item.id)
                }
                if pending.items.count > Self.listedLimit {
                    Text("and \(pending.items.count - Self.listedLimit) more")
                        .foregroundStyle(.secondary)
                }
                Divider()
                HStack {
                    Text("Total").fontWeight(.semibold)
                    Spacer()
                    Text(SizeFormatter.string(pending.totalBytes))
                        .monospacedDigit()
                        .fontWeight(.semibold)
                }
            }
            .font(.callout)
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.08)))

            if pending.skippedSystemApps > 0 {
                Label("\(pending.skippedSystemApps) built-in \(pending.skippedSystemApps == 1 ? "app is" : "apps are") selected too and will be left alone.",
                      systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button(role: .destructive, action: onConfirm) {
                    Text(confirmTitle)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
            }
        }
        .padding(20)
        .frame(width: 440)
    }

    private var headline: String {
        let count = pending.items.count
        let what = count == 1 ? "“\(pending.items[0].name)”" : "\(count) apps"
        return pending.action == .uninstall ? "Uninstall \(what)?" : "Clear the data of \(what)?"
    }

    private var confirmTitle: String {
        let count = pending.items.count
        let suffix = count == 1 ? "" : " \(count) Apps"
        return pending.action == .uninstall ? "Uninstall\(suffix)" : "Clear Data\(suffix)"
    }
}

/// Progress while apps are being removed, then the result until dismissed.
struct AppRemovalStrip: View {
    let progress: AppRemovalProgress
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                if progress.isRunning {
                    ProgressView(value: Double(progress.completed), total: Double(max(1, progress.items.count)))
                        .frame(width: 120)
                    Text(runningText)
                } else {
                    Image(systemName: progress.failures.isEmpty && progress.abortMessage == nil
                          ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(progress.failures.isEmpty && progress.abortMessage == nil ? Color.green : Color.orange)
                    Text(doneText)
                }
                Spacer()
                if !progress.isRunning {
                    Button("Dismiss", action: onDismiss)
                        .controlSize(.small)
                }
            }
            if let abort = progress.abortMessage {
                Text(abort)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            // lineLimit, never fixedSize(vertical:): this strip sits above the Apps page (see AppsPageLayout).
            ForEach(progress.failures.prefix(4)) { failure in
                Text("\(failure.name): \(failure.message)")
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .lineLimit(2)
                    .help(failure.message)
            }
            if progress.failures.count > 4 {
                Text("and \(progress.failures.count - 4) more")
                    .foregroundStyle(.secondary)
            }
        }
        .font(.callout)
        .lineLimit(3)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background((progress.failures.isEmpty ? Color.accentColor : Color.orange).opacity(0.10))
    }

    private var runningText: String {
        let position = "\(min(progress.completed + 1, progress.items.count)) of \(progress.items.count)"
        if let current = progress.current {
            return "\(progress.action.progressVerb) \(current)… (\(position))"
        }
        return "\(progress.action.progressVerb) apps… (\(position))"
    }

    private var doneText: String {
        let ok = progress.succeeded
        var text = "\(progress.action.doneVerb) \(ok) \(ok == 1 ? "app" : "apps")"
        if !progress.failures.isEmpty { text += ", \(progress.failures.count) failed" }
        let notRun = progress.items.count - progress.completed
        if notRun > 0 { text += ", \(notRun) not attempted" }
        return text + "."
    }
}
