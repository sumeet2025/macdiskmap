import SwiftUI
import AppKit
import MacDiskMapKit

/// Detail view for the Android phone row (the phone icon and name in the sidebar):
/// the connection state, and what to do on the phone and the Mac when it can't be opened.
struct AndroidPhoneDetailView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var store: AndroidDeviceStore
    let phoneKey: String

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let phone = store.phone(phoneKey) {
                    header(phone)
                    if let note = phone.retryNote {
                        Label(note, systemImage: "arrow.clockwise")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    content(phone)
                } else {
                    Text("This phone isn't connected any more.")
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: 720, alignment: .leading)
            .padding(28)
            .frame(maxWidth: .infinity)
        }
    }

    private func header(_ phone: AndroidPhone) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 3) {
                Label(phone.name, systemImage: "candybarphone")
                    .font(.title2)
                Text(statusLine(phone))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if phone.state == .connecting {
                ProgressView().controlSize(.small)
            } else if phone.state != .unplugged {
                Button(phone.state == .ready ? "Read Again" : (phone.state == .released ? "Connect" : "Try Again")) {
                    store.connect(phone.key, userInitiated: true)
                }
            }
        }
    }

    private func statusLine(_ phone: AndroidPhone) -> String {
        switch phone.state {
        case .connecting: return "Connecting…"
        case .ready: return phone.photosOnly ? "Connected in photo transfer mode" : "Connected"
        case .locked: return "Connected, waiting for the phone to be unlocked"
        case .notInFileTransfer: return "Not in File Transfer mode"
        case .busy: return phone.heldByDriver ? "Held by a USB driver" : "In use by another app"
        case .failed: return "Couldn't open the phone"
        case .released: return "Disconnected so other apps can use it"
        case .unplugged: return "Not connected"
        }
    }

    @ViewBuilder
    private func content(_ phone: AndroidPhone) -> some View {
        switch phone.state {
        case .ready:
            box {
                Label("The phone is connected", systemImage: "checkmark.circle")
                    .font(.title3.weight(.semibold))
                Text("Choose a storage under the phone in the sidebar to see what's using space.")
                    .fixedSize(horizontal: false, vertical: true)
                storageButtons(phone)
            }
        case .connecting:
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("Opening \(phone.name)…")
            }
        case .busy where phone.heldByDriver:
            let owner = busyOwner(phone) ?? "A USB driver"
            box(warning: true) {
                Label("\(owner.prefix(1).uppercased() + owner.dropFirst()) is holding the phone", systemImage: "exclamationmark.triangle")
                    .font(.title3.weight(.semibold))
                steps("On the phone", PhoneConnectionHelp.phoneSteps)
                steps("On the Mac", PhoneConnectionHelp.driverSteps(owner: owner))
                Button(PhoneConnectionHelp.openSettingsButtonTitle) {
                    NSWorkspace.shared.open(PhoneConnectionHelp.driverExtensionsSettingsURL)
                }
                Text(PhoneConnectionHelp.otherAppsStep)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .busy:
            box(warning: true) {
                Label("Another app is using the phone", systemImage: "exclamationmark.triangle")
                    .font(.title3.weight(.semibold))
                Text(MTPError.deviceBusy(owner: busyOwner(phone)).localizedDescription)
                    .fixedSize(horizontal: false, vertical: true)
                steps("On the phone", PhoneConnectionHelp.phoneSteps)
            }
        case .notInFileTransfer:
            box(warning: true) {
                Label("The phone isn't offering File Transfer", systemImage: "cable.connector")
                    .font(.title3.weight(.semibold))
                steps("On the phone", PhoneConnectionHelp.phoneSteps)
                Text("Then click Check Again.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        case .locked:
            box(warning: true) {
                Label("Unlock your phone", systemImage: "lock")
                    .font(.title3.weight(.semibold))
                Text("Android doesn't share files until the phone is unlocked. MacDiskMap checks again every few seconds.")
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .failed(let message):
            box(warning: true) {
                Label("Couldn't open the phone", systemImage: "exclamationmark.triangle")
                    .font(.title3.weight(.semibold))
                Text(message)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                steps("On the phone", PhoneConnectionHelp.phoneSteps)
                steps("On the Mac", [
                    PhoneConnectionHelp.otherAppsStep,
                    "Unplug the phone and plug it back in, then click Try Again.",
                ])
            }
        case .released:
            box {
                Text("MacDiskMap let go of the phone so another app can use it. Click Connect to read it again.")
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .unplugged:
            box {
                Text("The phone isn't connected. Plug it in with a USB cable to read it again.")
                    .fixedSize(horizontal: false, vertical: true)
                storageButtons(phone)
            }
        }
    }

    private func busyOwner(_ phone: AndroidPhone) -> String? {
        if case .busy(let owner) = phone.state { return owner }
        return nil
    }

    @ViewBuilder
    private func storageButtons(_ phone: AndroidPhone) -> some View {
        if !phone.storages.isEmpty {
            HStack(spacing: 10) {
                ForEach(phone.storages, id: \.storageID) { storage in
                    Button(storage.displayName) {
                        model.sidebarSelection = .android(phone.ref(for: storage).sessionKey)
                    }
                }
            }
            .padding(.top, 4)
        }
    }

    private func steps(_ title: String, _ items: [String]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.headline)
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("\(index + 1).")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Text(item)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func box<Content: View>(warning: Bool = false, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background((warning ? Color.orange : Color.secondary).opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }
}
