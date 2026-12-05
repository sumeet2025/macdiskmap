import SwiftUI
import SpaceMapKit

/// Side-by-side comparison of two folders.
struct CompareView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var session: CompareSession

    var body: some View {
        VStack(spacing: 0) {
            CompareHeader(session: session)
            Divider()
            switch session.phase {
            case .idle, .comparing:
                if session.result == nil {
                    CompareProgressView(session: session)
                } else {
                    CompareOutline(session: session)
                }
            case .cancelled:
                compareMessage(title: "Comparison cancelled", detail: "")
            case .failed(let reason):
                compareMessage(title: "Couldn't compare", detail: reason)
            case .finished:
                CompareOutline(session: session)
            }
            Divider()
            CompareStatusBar(session: session)
        }
    }

    private func compareMessage(title: String, detail: String) -> some View {
        VStack(spacing: 12) {
            Text(title).font(.title2)
            if !detail.isEmpty {
                Text(detail).foregroundStyle(.secondary)
            }
            Button("Compare Again") { model.runComparison(session) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct CompareHeader: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var session: CompareSession

    var body: some View {
        HStack(spacing: 12) {
            sideLabel("Left", url: session.leftURL, systemImage: "folder")
            Button {
                model.swapComparisonSides(session)
            } label: {
                Image(systemName: "arrow.left.arrow.right")
            }
            .help("Swap sides")
            sideLabel("Right", url: session.rightURL, systemImage: "folder")
            Spacer()
            Picker("Show", selection: $session.filter) {
                ForEach(CompareFilter.allCases) { filter in
                    Text(filter.rawValue).tag(filter)
                }
            }
            .frame(width: 190)
            .onChange(of: session.filter) { _, _ in
                Task { @MainActor in
                    session.rebuildDisplayTree()
                }
            }
            Toggle("Compare contents", isOn: $session.options.compareContents)
                .toggleStyle(.checkbox)
                .help("Also compare file contents with SHA-256 (slower)")
            if session.isRunning {
                Button("Cancel") { model.cancelComparison(session) }
            } else {
                Button("Compare Again") { model.runComparison(session) }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }

    private func sideLabel(_ title: String, url: URL, systemImage: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Label(url.path, systemImage: systemImage)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(url.path)
        }
        .frame(maxWidth: 320, alignment: .leading)
    }
}

private struct CompareProgressView: View {
    @ObservedObject var session: CompareSession

    var body: some View {
        VStack(spacing: 12) {
            ProgressView()
                .controlSize(.large)
            Text("Comparing…").font(.headline)
            Text("\(session.progress.itemsCompared.formatted()) items")
                .monospacedDigit()
            Text(session.progress.currentPath)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 420)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct CompareOutline: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var session: CompareSession

    var body: some View {
        if session.displayRoots.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "checkmark.circle")
                    .font(.largeTitle)
                    .foregroundStyle(.green)
                Text(session.filter == .all ? "Nothing to show" : "No items match “\(session.filter.rawValue)”")
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            Table(session.displayRoots, children: \.outlineChildren, selection: deferredBinding($session.selectedIDs)) {
                TableColumn("Name") { node in
                    HStack(spacing: 6) {
                        Image(systemName: node.isDirectory ? "folder.fill" : "doc")
                            .foregroundStyle(node.isDirectory ? Color.accentColor : Color.secondary)
                        Text(node.name)
                            .lineLimit(1)
                    }
                }
                .width(min: 180, ideal: 280)

                TableColumn("Status") { node in
                    Label(node.status.title, systemImage: CompareStatusStyle.symbol(node.status))
                        .foregroundStyle(CompareStatusStyle.color(node.status))
                        .lineLimit(1)
                }
                .width(min: 120, ideal: 160)

                TableColumn("Left Size") { node in
                    sizeText(node.left)
                }
                .width(min: 80, ideal: 100)

                TableColumn("Right Size") { node in
                    sizeText(node.right)
                }
                .width(min: 80, ideal: 100)

                TableColumn("Left Modified") { node in
                    dateText(node.left)
                }
                .width(min: 110, ideal: 150)

                TableColumn("Right Modified") { node in
                    dateText(node.right)
                }
                .width(min: 110, ideal: 150)
            }
            .contextMenu(forSelectionType: String.self) { ids in
                if let id = ids.first, let node = session.node(withID: id) {
                    if let left = node.left {
                        Button("Reveal Left in Finder") { model.revealInFinder(url: left.url) }
                    }
                    if let right = node.right {
                        Button("Reveal Right in Finder") { model.revealInFinder(url: right.url) }
                    }
                }
            }
        }
    }

    private func sizeText(_ side: CompareSide?) -> some View {
        Text(side.map { $0.kind == .directory ? "" : SizeFormatter.string($0.logicalSize) } ?? "—")
            .monospacedDigit()
            .foregroundStyle(side == nil ? .tertiary : .primary)
            .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private func dateText(_ side: CompareSide?) -> some View {
        Text(side?.modificationDate.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "—")
            .foregroundStyle(.secondary)
            .lineLimit(1)
    }
}

private struct CompareStatusBar: View {
    @ObservedObject var session: CompareSession

    var body: some View {
        HStack(spacing: 14) {
            if let summary = session.result?.summary {
                Text("\(summary.differenceCount.formatted()) differences")
                    .fontWeight(.medium)
                legend("Only in left", count: summary[.onlyInLeft], status: .onlyInLeft)
                legend("Only in right", count: summary[.onlyInRight], status: .onlyInRight)
                legend("Changed", count: summary[.differentSize] + summary[.differentDate] + summary[.differentContent] + summary[.typeMismatch], status: .differentSize)
                legend("Identical", count: summary[.identical], status: .identical)
            } else if session.isRunning {
                Text("Comparing…")
            }
            Spacer()
            if let node = session.selectedNode {
                Text(node.id)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(.secondary)
            }
        }
        .font(.caption)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(.bar)
    }

    private func legend(_ title: String, count: Int, status: CompareStatus) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(CompareStatusStyle.color(status))
                .frame(width: 7, height: 7)
            Text("\(title): \(count.formatted())")
                .foregroundStyle(.secondary)
        }
    }
}

enum CompareStatusStyle {
    static func color(_ status: CompareStatus) -> Color {
        switch status {
        case .identical, .folderIdentical: return .green
        case .onlyInLeft: return .blue
        case .onlyInRight: return .purple
        case .differentSize, .differentDate, .differentContent: return .orange
        case .typeMismatch: return .red
        case .folderWithDifferences: return .orange
        case .unreadable: return .gray
        }
    }

    static func symbol(_ status: CompareStatus) -> String {
        switch status {
        case .identical, .folderIdentical: return "equal.circle"
        case .onlyInLeft: return "arrow.left.circle"
        case .onlyInRight: return "arrow.right.circle"
        case .differentSize: return "arrow.up.arrow.down.circle"
        case .differentDate: return "clock.badge.exclamationmark"
        case .differentContent: return "exclamationmark.circle"
        case .typeMismatch: return "xmark.octagon"
        case .folderWithDifferences: return "folder.badge.gearshape"
        case .unreadable: return "lock.circle"
        }
    }
}
