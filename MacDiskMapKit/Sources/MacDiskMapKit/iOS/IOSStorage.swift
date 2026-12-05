import Foundation

/// Figures from lockdownd's `com.apple.disk_usage` (and `.factory`) domains. Not every iOS
/// version reports every key, so all are optional.
public struct IOSDiskUsage: Sendable, Equatable {
    /// Every integer value from both domains; `com.apple.disk_usage` wins over the factory domain.
    public var values: [String: Int64]

    public init(values: [String: Int64] = [:]) {
        self.values = values
    }

    public static func parse(usage: [String: Any], factory: [String: Any] = [:]) -> IOSDiskUsage {
        var values: [String: Int64] = [:]
        for source in [factory, usage] {
            for (key, value) in source where !(value is String) {
                if let number = Plist.int(value) { values[key] = number }
            }
        }
        return IOSDiskUsage(values: values)
    }

    private func positive(_ key: String) -> Int64? {
        guard let value = values[key], value > 0 else { return nil }
        return value
    }

    public var totalDiskCapacity: Int64? {
        positive("TotalDiskCapacity") ?? {
            guard let data = positive("TotalDataCapacity"), let system = positive("TotalSystemCapacity") else { return nil }
            return data + system
        }()
    }
    public var totalDataCapacity: Int64? { positive("TotalDataCapacity") }
    public var totalSystemCapacity: Int64? { positive("TotalSystemCapacity") }
    /// Free space as Settings shows it (AmountDataAvailable), else TotalDataAvailable.
    public var freeBytes: Int64? { values["AmountDataAvailable"] ?? values["TotalDataAvailable"] }
    public var photoUsage: Int64? { values["PhotoUsage"] }
    public var cameraUsage: Int64? { values["CameraUsage"] }
    public var mobileApplicationUsage: Int64? { positive("MobileApplicationUsage") }

    public var usedBytes: Int64? {
        guard let total = totalDiskCapacity, let free = freeBytes else { return nil }
        return max(0, total - free)
    }

    public var usedFraction: Double? {
        guard let total = totalDiskCapacity, total > 0, let used = usedBytes else { return nil }
        return min(1, Double(used) / Double(total))
    }
}

/// One installed app and the space it uses, from installation_proxy.
public struct IOSApp: Identifiable, Hashable, Sendable {
    public enum Kind: String, Sendable, Hashable {
        case user = "User"
        case system = "System"
        case other = "—"
    }

    public var bundleID: String
    public var name: String
    public var version: String?
    public var kind: Kind
    /// The app bundle (StaticDiskUsage).
    public var staticBytes: Int64
    /// Documents, data and caches (DynamicDiskUsage).
    public var dynamicBytes: Int64

    public init(bundleID: String, name: String, version: String? = nil, kind: Kind,
                staticBytes: Int64, dynamicBytes: Int64) {
        self.bundleID = bundleID
        self.name = name
        self.version = version
        self.kind = kind
        self.staticBytes = staticBytes
        self.dynamicBytes = dynamicBytes
    }

    public var id: String { bundleID }
    public var totalBytes: Int64 { staticBytes + dynamicBytes }
    public var kindLabel: String { kind.rawValue }
}

/// A slice of the device's used space.
public struct IOSStorageCategory: Identifiable, Hashable, Sendable {
    public enum Kind: String, Sendable, CaseIterable {
        case apps = "Apps"
        case appData = "App data"
        case photos = "Photos & videos"
        case system = "System"
        case other = "Other"
    }

    public var kind: Kind
    public var bytes: Int64
    public var detail: String

    public init(kind: Kind, bytes: Int64, detail: String) {
        self.kind = kind
        self.bytes = bytes
        self.detail = detail
    }

    public var id: String { kind.rawValue }
}

/// Total, used and free space and what the used space is made of.
public struct IOSStorageReport: Sendable, Equatable {
    public var totalBytes: Int64?
    public var usedBytes: Int64?
    public var freeBytes: Int64?
    public var categories: [IOSStorageCategory]
    public var notes: [String]

    public var categoriesTotal: Int64 { categories.reduce(0) { $0 + $1.bytes } }

    /// - Parameters:
    ///   - apps: per-app sizes from the Apps view, if they've been read.
    ///   - cameraRollBytes: total of a Camera Roll scan, used when iOS doesn't report photo usage.
    public static func build(usage: IOSDiskUsage, apps: [IOSApp]?, cameraRollBytes: Int64?) -> IOSStorageReport {
        var categories: [IOSStorageCategory] = []
        var notes: [String] = []

        if let apps, !apps.isEmpty {
            // Built-in apps live on the sealed system volume and count under System.
            let appBytes = apps.filter { $0.kind != .system }.reduce(Int64(0)) { $0 + $1.staticBytes }
            let dataBytes = apps.reduce(Int64(0)) { $0 + $1.dynamicBytes }
            categories.append(IOSStorageCategory(kind: .apps, bytes: appBytes, detail: "Installed apps (the app bundles)"))
            categories.append(IOSStorageCategory(kind: .appData, bytes: dataBytes,
                                                 detail: "What apps keep for themselves: documents, chats, offline media, caches"))
        } else if let appBytes = usage.mobileApplicationUsage {
            categories.append(IOSStorageCategory(kind: .apps, bytes: appBytes, detail: "Apps and their data, as iOS reports it"))
            notes.append("Open Apps to split this into each app's size and its data.")
        } else {
            notes.append("Open Apps to see how much space apps and their data use.")
        }

        let reportedPhotos = (usage.photoUsage ?? 0) + (usage.cameraUsage ?? 0)
        if reportedPhotos > 0 {
            categories.append(IOSStorageCategory(kind: .photos, bytes: reportedPhotos, detail: "Photos and videos, as iOS reports them"))
        } else if let cameraRollBytes, cameraRollBytes > 0 {
            categories.append(IOSStorageCategory(kind: .photos, bytes: cameraRollBytes,
                                                 detail: "Original photos and videos in the Camera Roll (DCIM), from the last scan"))
        } else {
            notes.append("Scan the Camera Roll to measure photos and videos.")
        }

        let total = usage.totalDiskCapacity
        if let system = usage.totalSystemCapacity
            ?? { () -> Int64? in
                guard let total, let data = usage.totalDataCapacity, total > data else { return nil }
                return total - data
            }() {
            categories.append(IOSStorageCategory(kind: .system, bytes: system, detail: "iOS itself (the system volume)"))
        }

        let used = usage.usedBytes
        if let used {
            let counted = categories.reduce(Int64(0)) { $0 + $1.bytes }
            if used > counted {
                categories.append(IOSStorageCategory(kind: .other, bytes: used - counted,
                                                     detail: "System data, caches, logs, Mail and Messages files, and anything not counted above"))
            } else if counted > used + (used / 50) {
                notes.append("The parts add up to more than the used space: iOS's figures overlap or are out of date.")
            }
        }

        return IOSStorageReport(totalBytes: total, usedBytes: used, freeBytes: usage.freeBytes,
                                categories: categories, notes: notes)
    }
}

/// installation_proxy: the list of installed apps with their sizes. Read-only: only `Browse` is sent.
public enum InstallationProxy {
    public static let serviceName = "com.apple.mobile.installation_proxy"
    public static let returnAttributes = [
        "CFBundleIdentifier", "CFBundleDisplayName", "CFBundleName", "CFBundleShortVersionString",
        "ApplicationType", "StaticDiskUsage", "DynamicDiskUsage",
    ]

    public static func browseRequest(applicationType: String = "Any") -> [String: Any] {
        [
            "Command": "Browse",
            "ClientOptions": [
                "ApplicationType": applicationType,
                "ReturnAttributes": returnAttributes,
            ] as [String: Any],
        ]
    }

    public static func parseApp(_ entry: [String: Any]) -> IOSApp? {
        guard let bundleID = Plist.string(entry["CFBundleIdentifier"]), !bundleID.isEmpty else { return nil }
        let display = Plist.string(entry["CFBundleDisplayName"]).flatMap { $0.isEmpty ? nil : $0 }
        let name = display ?? Plist.string(entry["CFBundleName"]).flatMap { $0.isEmpty ? nil : $0 } ?? bundleID
        let kind: IOSApp.Kind
        switch Plist.string(entry["ApplicationType"]) {
        case "User": kind = .user
        case nil: kind = .other
        default: kind = .system // System, Internal, Hidden
        }
        return IOSApp(bundleID: bundleID, name: name, version: Plist.string(entry["CFBundleShortVersionString"]),
                      kind: kind, staticBytes: max(0, Plist.int(entry["StaticDiskUsage"]) ?? 0),
                      dynamicBytes: max(0, Plist.int(entry["DynamicDiskUsage"]) ?? 0))
    }

    /// One reply to Browse: a batch of apps, and whether it was the last.
    public static func parseResponse(_ message: [String: Any]) throws -> (apps: [IOSApp], done: Bool) {
        if let error = Plist.string(message["Error"]) {
            let detail = Plist.string(message["ErrorDescription"]).map { "\(error): \($0)" } ?? error
            throw IOSDeviceError.lockdown(detail)
        }
        let apps = (Plist.array(message["CurrentList"]) ?? []).compactMap { Plist.dict($0).flatMap(parseApp) }
        let status = Plist.string(message["Status"])
        return (apps, status == "Complete")
    }

    /// Uninstalls one app (and with it all its documents and data).
    public static func uninstallRequest(bundleID: String) -> [String: Any] {
        [
            "Command": "Uninstall",
            "ApplicationIdentifier": bundleID,
            "ClientOptions": [String: Any](),
        ]
    }

    /// One progress message during Uninstall: its percentage, and whether it's the last.
    public static func parseProgress(_ message: [String: Any]) throws -> (percent: Int?, done: Bool) {
        if let error = Plist.string(message["Error"]) {
            let description = Plist.string(message["ErrorDescription"])
            throw IOSDeviceError.uninstallFailed(description.map { "\(error): \($0)" } ?? error)
        }
        let percent = Plist.int(message["PercentComplete"]).map { Int($0) }
        return (percent, Plist.string(message["Status"]) == "Complete")
    }

    /// Sends Uninstall and waits for Complete. `onProgress` gets iOS's percentage.
    public static func uninstall(_ connection: PlistStreamConnection, bundleID: String,
                                 onProgress: (Int) -> Void = { _ in }) throws {
        try connection.send(uninstallRequest(bundleID: bundleID))
        for _ in 0..<1_000 {
            let (percent, done) = try parseProgress(connection.receive())
            if let percent { onProgress(percent) }
            if done { return }
        }
        throw IOSDeviceError.protocolError("the uninstall never finished")
    }

    /// Sends Browse and collects every batch.
    public static func browse(_ connection: PlistStreamConnection) throws -> [IOSApp] {
        try connection.send(browseRequest())
        var apps: [IOSApp] = []
        var seen = Set<String>()
        for _ in 0..<10_000 {
            let (batch, done) = try parseResponse(connection.receive())
            for app in batch where seen.insert(app.bundleID).inserted { apps.append(app) }
            if done { return apps.sorted { $0.totalBytes > $1.totalBytes } }
        }
        throw IOSDeviceError.protocolError("the app list never finished")
    }
}
