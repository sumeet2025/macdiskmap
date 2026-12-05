import SwiftUI
import AppKit

enum AboutInfo {
    static let npub = "npub19dfd7w8zxfdfywqmqxpt92wq6tx4p0mvfqv6yuyg0cv9d7duj4uskuccks"
    static let primalURL = "https://primal.net/s"
    static let primalDisplay = "primal.net/s"
    static let lightningAddress = "s@primal.net"
    /// Wallet apps recognise a Lightning address when the QR carries the "lightning:" scheme.
    static let zapPayload = "lightning:s@primal.net"
}

struct AboutView: View {
    var body: some View {
        VStack(spacing: 18) {
            HStack(spacing: 12) {
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable()
                    .frame(width: 64, height: 64)
                VStack(alignment: .leading, spacing: 2) {
                    Text("MacDiskMap")
                        .font(.title.weight(.semibold))
                    Text("Version \(version)")
                        .foregroundStyle(.secondary)
                    Text("See what's using space on your drives, with a folder tree and treemap.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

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

            Spacer(minLength: 0)

            Text("Open source under the MIT License.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .padding(24)
        .frame(width: 520, height: 520)
    }

    private var version: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        return "\(short) (\(build))"
    }

    private func copy(_ string: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
    }
}
