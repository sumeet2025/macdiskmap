import SwiftUI
import MacDiskMapKit

/// "Android" sidebar section: each phone, then a row per storage (internal, SD card).
struct AndroidSidebarSection: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var store: AndroidDeviceStore

    var body: some View {
        if !store.phones.isEmpty {
            Section("Android") {
                ForEach(store.phones) { phone in
                    AndroidPhoneHeader(phone: phone)
                        .tag(SidebarItem.androidPhone(phone.key))
                        .contextMenu { phoneMenu(phone) }
                    ForEach(visibleStorages(of: phone), id: \.storageID) { storage in
                        let key = phone.ref(for: storage).sessionKey
                        HStack {
                            PhoneStorageRow(storage: storage, connected: phone.state == .ready)
                            Spacer(minLength: 4)
                            ScanStateBadge(session: model.sessions[key])
                        }
                        .tag(SidebarItem.android(key))
                        .contextMenu { phoneMenu(phone) }
                    }
                    if phone.state != .unplugged || store.appsState(phone.key).report != nil {
                        PhoneAppsRow(state: store.appsState(phone.key), connected: phone.state != .unplugged)
                            .tag(SidebarItem.androidApps(phone.key))
                            .contextMenu { phoneMenu(phone) }
                    }
                }
            }
        }
    }

    /// While connected, every storage; otherwise only those with a scan to show.
    private func visibleStorages(of phone: AndroidPhone) -> [MTPStorageInfo] {
        if phone.state == .ready { return phone.storages }
        return phone.storages.filter { model.sessions[phone.ref(for: $0).sessionKey] != nil }
    }

    @ViewBuilder
    private func phoneMenu(_ phone: AndroidPhone) -> some View {
        switch phone.state {
        case .ready, .locked, .connecting:
            Button("Disconnect (Let Other Apps Use the Phone)") { store.release(phone.key) }
        case .unplugged:
            Button("Remove from Sidebar") { model.forgetPhone(phone.key) }
        case .notInFileTransfer:
            Button("Check Again") { store.refresh() }
        case .busy, .failed, .released:
            Button("Connect") { store.connect(phone.key, userInitiated: true) }
        }
    }
}

struct AndroidPhoneHeader: View {
    @EnvironmentObject private var model: AppModel
    let phone: AndroidPhone

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "candybarphone")
                .font(.title2)
                .foregroundStyle(.secondary)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(phone.name)
                        .lineLimit(1)
                    if phone.state == .connecting {
                        ProgressView().controlSize(.mini)
                    }
                }
                if !caption.isEmpty {
                    Text(caption)
                        .font(.caption)
                        .foregroundStyle(captionIsWarning ? AnyShapeStyle(Color.orange) : AnyShapeStyle(HierarchicalShapeStyle.secondary))
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let note = phone.retryNote, phone.state != .connecting {
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if phone.state.canConnect {
                    Button(phone.state == .released ? "Connect" : "Try Again") {
                        model.android.connect(phone.key, userInitiated: true)
                    }
                    .controlSize(.small)
                }
            }
        }
        .padding(.vertical, 3)
        .help(help)
    }

    private var caption: String {
        if case .busy(let owner) = phone.state {
            if phone.heldByDriver {
                return "Held by \(owner ?? "a USB driver"). Click the phone for what to do."
            }
            return "In use by \(owner ?? "another app"). Quit it, then click Try Again."
        }
        if case .failed = phone.state {
            return "\(phone.state.caption) Click the phone for what to do."
        }
        if phone.state == .ready && phone.photosOnly {
            return "Photo transfer mode: only photos are visible. Choose File Transfer on the phone to see everything."
        }
        return phone.state.caption
    }

    private var captionIsWarning: Bool {
        switch phone.state {
        case .busy, .failed, .locked, .notInFileTransfer: return true
        case .ready: return phone.photosOnly
        default: return false
        }
    }

    private var help: String {
        switch phone.state {
        case .busy(let owner):
            if phone.heldByDriver {
                return MTPError.deviceHeldByDriver(owner: owner ?? "A USB driver").localizedDescription
            }
            return MTPError.deviceBusy(owner: owner).localizedDescription
        case .notInFileTransfer:
            return MTPError.interfaceNotFound.localizedDescription
        case .locked:
            return "Android doesn't share files until the phone is unlocked. MacDiskMap checks again every few seconds."
        default:
            return phone.name
        }
    }
}

struct PhoneStorageRow: View {
    let storage: MTPStorageInfo
    let connected: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: storage.isRemovable ? "sdcard" : "internaldrive")
                .foregroundStyle(.secondary)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 3) {
                Text(storage.displayName)
                    .lineLimit(1)
                if let fraction = storage.usedFraction {
                    ProgressView(value: fraction)
                        .progressViewStyle(.linear)
                        .tint(fraction > 0.9 ? .red : .accentColor)
                    Text("\(SizeFormatter.string(Int64(clamping: storage.usedBytes))) used of \(SizeFormatter.string(Int64(clamping: storage.maxCapacity)))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 2)
        .padding(.leading, 12)
        .opacity(connected ? 1 : 0.6)
    }
}

extension AppModel {
    /// Capacity of the phone storage being shown, if the current scan is of a phone.
    var currentPhoneStorage: MTPStorageInfo? {
        currentSession?.phone.flatMap { android.storage($0) }
    }

    var isShowingPhone: Bool { currentSession?.phone != nil }
}
