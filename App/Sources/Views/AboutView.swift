import SwiftUI
import AppKit

enum AboutInfo {
    static let npub = "npub19dfd7w8zxfdfywqmqxpt92wq6tx4p0mvfqv6yuyg0cv9d7duj4uskuccks"
    static let primalURL = "https://primal.net/s"
    static let primalDisplay = "primal.net/s"
    static let lightningAddress = "s@primal.net"
    /// Wallet apps recognise a Lightning address when the QR carries the "lightning:" scheme.
    static let zapPayload = "lightning:s@primal.net"
    static let githubURL = "https://github.com/sumeet2025/macdiskmap"
    static let githubDisplay = "github.com/sumeet2025/macdiskmap"
    static let bugIssueURL = "https://github.com/sumeet2025/macdiskmap/issues/new?template=bug_report.md"
    static let featureIssueURL = "https://github.com/sumeet2025/macdiskmap/issues/new?template=feature_request.md"
    static let xHandle = "@5um33t"
    static let xURL = "https://x.com/5um33t"
    /// First name only — never a full legal name in the UI.
    static let authorFirstName = "Sumeet"

    /// Marketing version plus build, e.g. "0.2.0 (21)".
    static var versionString: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        return "\(short) (\(build))"
    }
}

struct AboutView: View {
    var body: some View {
        VStack(spacing: 16) {
            HStack(spacing: 12) {
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable()
                    .frame(width: 64, height: 64)
                VStack(alignment: .leading, spacing: 2) {
                    Text("MacDiskMap")
                        .font(.title.weight(.semibold))
                    Text("Version \(AboutInfo.versionString)")
                        .foregroundStyle(.secondary)
                    Text("See what's using space on your drives, with a folder tree and treemap.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }

            Divider()

            VStack(alignment: .leading, spacing: 10) {
                Text("MacDiskMap is free and open source. If it saved you some space or time, please consider sending a zap ⚡ to support development.")
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)

                if let url = URL(string: AboutInfo.githubURL) {
                    Link(destination: url) {
                        Label("Source code & releases", systemImage: "chevron.left.forwardslash.chevron.right")
                    }
                    .help(AboutInfo.githubDisplay)
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("Feedback and feature requests are welcome.")
                        .font(.callout)
                    HStack(spacing: 8) {
                        if let url = URL(string: AboutInfo.bugIssueURL) {
                            Link(destination: url) {
                                Label("Report a bug", systemImage: "exclamationmark.bubble")
                            }
                            .buttonStyle(.bordered)
                        }
                        if let url = URL(string: AboutInfo.featureIssueURL) {
                            Link(destination: url) {
                                Label("Request a feature", systemImage: "lightbulb")
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                    HStack(spacing: 0) {
                        Text("or message me on ")
                            .foregroundStyle(.secondary)
                        if let url = URL(string: AboutInfo.primalURL) {
                            Link("Nostr", destination: url)
                        }
                        Text(" or ")
                            .foregroundStyle(.secondary)
                        if let url = URL(string: AboutInfo.xURL) {
                            Link("X (\(AboutInfo.xHandle))", destination: url)
                        }
                    }
                    .font(.callout)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Divider()

            VStack(alignment: .leading, spacing: 6) {
                Text("Nostr")
                    .font(.headline)
                HStack(spacing: 8) {
                    Text(AboutInfo.npub)
                        .font(.system(.callout, design: .monospaced))
                        .textSelection(.enabled)
                        .lineLimit(2)
                    Button {
                        copy(AboutInfo.npub)
                    } label: {
                        Image(systemName: "doc.on.doc")
                    }
                    .buttonStyle(.borderless)
                    .help("Copy npub")
                }
                if let url = URL(string: AboutInfo.xURL) {
                    Link(destination: url) {
                        Text("X: \(AboutInfo.xHandle)")
                    }
                    .font(.callout)
                    .help(AboutInfo.xURL)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(alignment: .top, spacing: 32) {
                VStack(spacing: 8) {
                    QRCodeView(content: AboutInfo.primalURL)
                    Text("Follow on Primal")
                        .font(.headline)
                    if let url = URL(string: AboutInfo.primalURL) {
                        Link(AboutInfo.primalDisplay, destination: url)
                            .font(.callout)
                    }
                }
                VStack(spacing: 8) {
                    QRCodeView(content: AboutInfo.zapPayload)
                    Text("⚡ Send a Zap")
                        .font(.headline)
                    Button {
                        copy(AboutInfo.lightningAddress)
                    } label: {
                        Text(AboutInfo.lightningAddress)
                            .font(.callout)
                    }
                    .buttonStyle(.link)
                    .help("Copy Lightning address")
                }
            }

            Text("Open source under the MIT License.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .padding(24)
        .frame(width: 540)
    }

    private func copy(_ string: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
    }
}
