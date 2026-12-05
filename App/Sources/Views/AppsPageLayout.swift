import SwiftUI

/// The Apps page for both iPhone and Android: a header bar (title, filter, storage breakdown),
/// the results (table + treemap), and a footer bar, in one VStack.
///
/// Two rules keep the sidebar visible and the page under the toolbar:
/// - The Table must sit inside its own view (the *ResultsSplit views), never as a direct child
///   of HSplitView or a loose group, or NavigationSplitView promotes it to a column.
/// - Nothing here may get taller as the window gets narrower without limit. A Text with
///   `.fixedSize(horizontal: false, vertical: true)` does exactly that: at the narrowest width
///   SwiftUI asks about, it wants one word per line, so the page's minimum height becomes huge.
///   The window can't fit it, so the split view drops the sidebar and the page overflows above
///   the window, hiding the header, the column headers and the treemap's labels. Use
///   `.lineLimit` with a `.help` tooltip for long text instead.
struct AppsPageLayout<Header: View, Results: View, Footer: View>: View {
    private let header: Header
    private let results: Results
    private let footer: Footer

    init(@ViewBuilder header: () -> Header, @ViewBuilder results: () -> Results, @ViewBuilder footer: () -> Footer) {
        self.header = header()
        self.results = results()
        self.footer = footer()
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                header
            }
            .padding(12)
            .background(.bar)

            results

            HStack {
                footer
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(2)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(.bar)
        }
    }
}

/// Title, subtitle, a segmented filter and Refresh: the first row of an Apps page.
struct AppsTitleRow<Filter: View>: View {
    let title: String
    let subtitle: String
    let refreshDisabled: Bool
    let onRefresh: () -> Void
    @ViewBuilder let filter: () -> Filter

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.title3.weight(.semibold))
                    .lineLimit(1)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            filter()
                .pickerStyle(.segmented)
                .fixedSize()
            Button(action: onRefresh) {
                Label("Refresh", systemImage: "arrow.clockwise")
            }
            .disabled(refreshDisabled)
        }
    }
}
