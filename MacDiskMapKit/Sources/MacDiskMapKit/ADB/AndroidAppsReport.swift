import Foundation

/// What `dumpsys diskstats` reports. Free-space lines are measured live; the size figures come
/// from a cache Android refreshes about once a day while the phone is idle and charging, and are
/// missing entirely if that job has never run.
public struct DiskStats: Equatable, Sendable {
    public struct FreeSpace: Equatable, Sendable {
        public var freeBytes: Int64
        public var totalBytes: Int64
        public var usedBytes: Int64 { max(0, totalBytes - freeBytes) }
    }

    public struct AppEntry: Equatable, Sendable {
        public var packageName: String
        public var appBytes: Int64
        /// Includes the cache, as Android's StorageStats.getDataBytes() does.
        public var dataBytes: Int64
        public var cacheBytes: Int64
    }

    /// "Data", "Cache", "System", "Metadata" → free space.
    public var freeSpace: [String: FreeSpace] = [:]
    public var appSize: Int64?
    public var appDataSize: Int64?
    public var appCacheSize: Int64?
    public var photosSize: Int64?
    public var videosSize: Int64?
    public var audioSize: Int64?
    public var downloadsSize: Int64?
    public var systemSize: Int64?
    public var otherSize: Int64?
    public var apps: [AppEntry] = []
    /// Why per-app sizes are missing or were discarded, if they are.
    public var appListProblem: String?

    public init() {}

    public var hasCachedSizes: Bool { appSize != nil || !apps.isEmpty }

    public static func parse(_ text: String) -> DiskStats {
        var stats = DiskStats()
        var names: [String]?
        var appSizes: [Int64]?
        var dataSizes: [Int64]?
        var cacheSizes: [Int64]?

        for rawLine in text.split(whereSeparator: { $0.isNewline }) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)

            if key.hasSuffix("-Free") {
                if let space = parseFreeSpace(value) { stats.freeSpace[String(key.dropLast(5))] = space }
                continue
            }
            switch key {
            case "App Size": stats.appSize = Int64(value)
            case "App Data Size": stats.appDataSize = Int64(value)
            case "App Cache Size": stats.appCacheSize = Int64(value)
            case "Photos Size": stats.photosSize = Int64(value)
            case "Videos Size": stats.videosSize = Int64(value)
            case "Audio Size": stats.audioSize = Int64(value)
            case "Downloads Size": stats.downloadsSize = Int64(value)
            case "System Size": stats.systemSize = Int64(value)
            case "Other Size": stats.otherSize = Int64(value)
            case "Package Names": names = parseStringArray(value)
            case "App Sizes": appSizes = parseNumberArray(value)
            case "App Data Sizes": dataSizes = parseNumberArray(value)
            case "Cache Sizes": cacheSizes = parseNumberArray(value)
            default: break
            }
        }

        if let names {
            let counts = [appSizes?.count, dataSizes?.count, cacheSizes?.count]
            if counts.contains(where: { $0 != names.count }) {
                // The arrays only line up by index; if their lengths differ, nothing can be trusted.
                stats.appListProblem = "Android's per-app size lists don't line up, so they were left out."
            } else if let appSizes, let dataSizes, let cacheSizes {
                var merged: [String: Int] = [:]
                for i in names.indices {
                    let entry = AppEntry(packageName: names[i], appBytes: max(0, appSizes[i]),
                                         dataBytes: max(0, dataSizes[i]), cacheBytes: max(0, cacheSizes[i]))
                    // Some builds list a package once per user (e.g. MIUI's Second space or Dual apps).
                    if let index = merged[entry.packageName] {
                        stats.apps[index].appBytes = max(stats.apps[index].appBytes, entry.appBytes)
                        stats.apps[index].dataBytes += entry.dataBytes
                        stats.apps[index].cacheBytes += entry.cacheBytes
                    } else {
                        merged[entry.packageName] = stats.apps.count
                        stats.apps.append(entry)
                    }
                }
            }
        } else if stats.appSize == nil {
            stats.appListProblem = "Android hasn't worked out app sizes yet. It does this about once a day while the phone is charging and not in use."
        } else {
            stats.appListProblem = "This phone doesn't list sizes for each app."
        }
        return stats
    }

    /// "49420560K / 110715184K total = 44% free"
    static func parseFreeSpace(_ value: String) -> FreeSpace? {
        let parts = value.split(separator: " ")
        guard parts.count >= 3, parts[0].hasSuffix("K"), parts[1] == "/", parts[2].hasSuffix("K"),
              let free = Int64(parts[0].dropLast()), let total = Int64(parts[2].dropLast()), total > 0 else { return nil }
        return FreeSpace(freeBytes: free * 1024, totalBytes: total * 1024)
    }

    /// `["com.a","com.b"]` (org.json formatting; tolerant of spaces and escaped slashes).
    static func parseStringArray(_ value: String) -> [String]? {
        guard let data = value.data(using: .utf8),
              let array = try? JSONSerialization.jsonObject(with: data) as? [Any] else { return nil }
        return array.map { "\($0)" }
    }

    static func parseNumberArray(_ value: String) -> [Int64]? {
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("["), trimmed.hasSuffix("]") else { return nil }
        let inner = trimmed.dropFirst().dropLast()
        if inner.trimmingCharacters(in: .whitespaces).isEmpty { return [] }
        var result: [Int64] = []
        for item in inner.split(separator: ",") {
            guard let number = Int64(item.trimmingCharacters(in: .whitespaces)) else { return nil }
            result.append(number)
        }
        return result
    }
}

/// `pm list packages` output: "package:com.whatsapp" or, with -f,
/// "package:/data/app/~~x==/com.whatsapp-y==/base.apk=com.whatsapp".
public enum PackageList {
    public static func parse(_ text: String) -> [String] {
        var result: [String] = []
        for rawLine in text.split(whereSeparator: { $0.isNewline }) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("package:") else { continue }
            var rest = line.dropFirst("package:".count)
            if rest.hasPrefix("/"), let equals = rest.lastIndex(of: "=") {
                rest = rest[rest.index(after: equals)...]
            }
            // Newer pm can append " installer=..." or " uid:..." after the name.
            let name = rest.split(separator: " ").first.map(String.init) ?? ""
            if !name.isEmpty { result.append(name) }
        }
        return result
    }
}

/// One installed app and the space it uses.
public struct AndroidAppUsage: Identifiable, Hashable, Sendable {
    public enum Kind: String, Sendable, Hashable {
        case user = "User"
        case system = "System"
        case unknown = "—"
    }

    public var packageName: String
    public var name: String
    public var kind: Kind
    public var appBytes: Int64
    /// Data not counting the cache.
    public var dataBytes: Int64
    public var cacheBytes: Int64

    public var id: String { packageName }
    public var totalBytes: Int64 { appBytes + dataBytes + cacheBytes }
    public var kindLabel: String { kind.rawValue }
}

/// A slice of the phone's used storage.
public struct StorageCategory: Identifiable, Hashable, Sendable {
    public enum Kind: String, Sendable, CaseIterable {
        case apps = "Apps"
        case appData = "App data"
        case cache = "Cache"
        case media = "Media & files"
        case system = "System"
        case other = "Other"
    }

    public var kind: Kind
    public var bytes: Int64
    public var detail: String

    public var id: String { kind.rawValue }
}

/// Everything the Apps view shows for one phone.
public struct AndroidAppsReport: Sendable {
    public var apps: [AndroidAppUsage]
    public var categories: [StorageCategory]
    /// Used space in the shared /data storage, the figure the sidebar shows.
    public var sharedStorageUsed: Int64?
    public var sharedStorageTotal: Int64?
    public var diskStats: DiskStats
    public var model: String?
    public var androidVersion: String?
    public var notes: [String]

    public var userAppCount: Int { apps.filter { $0.kind == .user }.count }
    public var systemAppCount: Int { apps.filter { $0.kind == .system }.count }
    public var categoriesTotal: Int64 { categories.reduce(0) { $0 + $1.bytes } }
}

/// Context from MTP that helps explain the phone's used space.
public struct PhoneStorageContext: Sendable, Equatable {
    /// Used and total bytes of internal storage as MTP reports them.
    public var usedBytes: Int64?
    public var totalBytes: Int64?
    /// Total size of the files a scan of internal storage found, if there is one.
    public var scannedFilesBytes: Int64?

    public init(usedBytes: Int64? = nil, totalBytes: Int64? = nil, scannedFilesBytes: Int64? = nil) {
        self.usedBytes = usedBytes
        self.totalBytes = totalBytes
        self.scannedFilesBytes = scannedFilesBytes
    }
}

extension AndroidAppsReport {
    public static func build(diskStats: DiskStats, userPackages: [String], systemPackages: [String],
                             context: PhoneStorageContext, model: String? = nil, androidVersion: String? = nil) -> AndroidAppsReport {
        let user = Set(userPackages)
        let system = Set(systemPackages)
        var notes: [String] = []

        // diskstats comes from a cache Android refreshes about once a day, so it can still list
        // apps that were uninstalled since. Once pm has answered (every phone has system
        // packages), anything in neither list is gone and is left out.
        let packagesKnown = !system.isEmpty
        let installed = diskStats.apps.filter { !packagesKnown || user.contains($0.packageName) || system.contains($0.packageName) }
        let apps = installed.map { entry -> AndroidAppUsage in
            let kind: AndroidAppUsage.Kind = user.contains(entry.packageName) ? .user
                : system.contains(entry.packageName) ? .system : .unknown
            let cache = min(entry.cacheBytes, entry.dataBytes)
            return AndroidAppUsage(packageName: entry.packageName, name: AppNames.displayName(for: entry.packageName),
                                   kind: kind, appBytes: entry.appBytes, dataBytes: entry.dataBytes - cache, cacheBytes: cache)
        }.sorted { $0.totalBytes > $1.totalBytes }

        if let problem = diskStats.appListProblem { notes.append(problem) }

        // Totals: prefer Android's own aggregates, fall back to summing the per-app lists.
        let appTotal = diskStats.appSize ?? (apps.isEmpty ? nil : apps.reduce(0) { $0 + $1.appBytes })
        let cacheTotal = diskStats.appCacheSize ?? (apps.isEmpty ? nil : apps.reduce(0) { $0 + $1.cacheBytes })
        let dataWithCache = diskStats.appDataSize ?? (apps.isEmpty ? nil : apps.reduce(0) { $0 + $1.dataBytes + $1.cacheBytes })

        let data = diskStats.freeSpace["Data"]
        let used = context.usedBytes ?? data?.usedBytes
        let total = context.totalBytes ?? data?.totalBytes

        var categories: [StorageCategory] = []
        if let appTotal {
            categories.append(StorageCategory(kind: .apps, bytes: appTotal, detail: "Installed apps (APKs and their code)"))
        }
        if let dataWithCache {
            let cache = min(cacheTotal ?? 0, dataWithCache)
            categories.append(StorageCategory(kind: .appData, bytes: dataWithCache - cache,
                                              detail: "Data apps keep for themselves: chats, offline media, databases, settings"))
            if cache > 0 {
                categories.append(StorageCategory(kind: .cache, bytes: cache, detail: "Temporary files apps can rebuild"))
            }
        }
        var mediaBytes: Int64?
        if let scanned = context.scannedFilesBytes {
            mediaBytes = scanned
            categories.append(StorageCategory(kind: .media, bytes: scanned,
                                              detail: "Photos, videos, downloads and other files, from the File Transfer scan"))
        } else {
            let parts = [diskStats.photosSize, diskStats.videosSize, diskStats.audioSize, diskStats.downloadsSize, diskStats.otherSize]
            if parts.contains(where: { $0 != nil }) {
                let sum = parts.reduce(Int64(0)) { $0 + max(0, $1 ?? 0) }
                mediaBytes = sum
                categories.append(StorageCategory(kind: .media, bytes: sum,
                                                  detail: "Photos, videos, audio, downloads and other files, as Android last measured them. Scan the phone's storage for an exact figure."))
            }
        }
        if let used {
            let accounted = categories.reduce(Int64(0)) { $0 + $1.bytes }
            let other = used - accounted
            if other > 0 {
                categories.append(StorageCategory(kind: .other, bytes: other,
                                                  detail: "Used space Android doesn't attribute: temporary system files, other users, the space files waste between blocks, and anything that changed since Android last measured"))
            } else if other < 0, -other > used / 50 {
                notes.append("Apps, app data and files add up to a little more than the used space. Android measures app sizes about once a day and some app files are also visible over File Transfer, so they can be counted twice.")
            }
        }
        if let system = diskStats.systemSize, system > 0 {
            categories.append(StorageCategory(kind: .system, bytes: system,
                                              detail: "Android itself, on its own partitions. Not part of the shared storage the sidebar shows, but Settings counts it as used."))
        }
        if mediaBytes == nil && context.scannedFilesBytes == nil {
            notes.append("Scan the phone's internal storage to include its files in this breakdown.")
        }

        return AndroidAppsReport(apps: apps, categories: categories, sharedStorageUsed: used, sharedStorageTotal: total,
                                 diskStats: diskStats, model: model, androidVersion: androidVersion, notes: notes)
    }
}

/// Runs the read-only commands and builds the report.
public enum AndroidAppsLoader {
    /// Everything here only reads: dumpsys, pm list and getprop.
    public static let commands = (
        diskStats: "dumpsys diskstats",
        userPackages: "pm list packages -3",
        systemPackages: "pm list packages -s",
        properties: "getprop ro.product.model; getprop ro.build.version.release"
    )

    public static func load(shell: ADBShell, context: PhoneStorageContext) throws -> AndroidAppsReport {
        let diskText = try shell.shell(commands.diskStats, timeout: 60)
        if diskText.contains("Permission Denial") {
            throw ADBError.commandFailed("Android refused to report storage statistics (\(diskText.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160))).")
        }
        let stats = DiskStats.parse(diskText)
        let user = PackageList.parse((try? shell.shell(commands.userPackages, timeout: 30)) ?? "")
        let system = PackageList.parse((try? shell.shell(commands.systemPackages, timeout: 30)) ?? "")
        let props = ((try? shell.shell(commands.properties, timeout: 10)) ?? "")
            .split(whereSeparator: { $0.isNewline })
            .map { $0.trimmingCharacters(in: .whitespaces) }
        let model = props.first.flatMap { $0.isEmpty ? nil : $0 }
        let version = props.count > 1 && !props[1].isEmpty ? props[1] : nil
        return AndroidAppsReport.build(diskStats: stats, userPackages: user, systemPackages: system,
                                       context: context, model: model, androidVersion: version)
    }
}

/// Readable names for package IDs. Real app labels live in each APK's resources, which can't be
/// read cheaply over adb, so well-known apps are named here and others get a name from their ID.
public enum AppNames {
    static let known: [String: String] = [
        "com.whatsapp": "WhatsApp", "com.whatsapp.w4b": "WhatsApp Business",
        "com.google.android.youtube": "YouTube", "com.android.chrome": "Chrome",
        "com.google.android.gms": "Google Play services", "com.android.vending": "Google Play Store",
        "com.google.android.apps.photos": "Google Photos", "com.google.android.gm": "Gmail",
        "com.google.android.apps.maps": "Google Maps", "com.google.android.googlequicksearchbox": "Google",
        "com.google.android.apps.youtube.music": "YouTube Music", "com.google.android.apps.docs": "Google Drive",
        "com.google.android.calendar": "Google Calendar", "com.google.android.keep": "Google Keep",
        "com.google.android.apps.messaging": "Messages", "com.google.android.dialer": "Phone",
        "com.google.android.contacts": "Contacts", "com.google.android.inputmethod.latin": "Gboard",
        "com.google.android.webview": "Android System WebView", "com.google.android.tts": "Speech Services by Google",
        "com.google.android.apps.translate": "Google Translate", "com.google.android.apps.nbu.paisa.user": "Google Pay",
        "com.instagram.android": "Instagram", "com.facebook.katana": "Facebook", "com.facebook.orca": "Messenger",
        "com.facebook.lite": "Facebook Lite", "org.telegram.messenger": "Telegram", "org.thoughtcrime.securesms": "Signal",
        "com.snapchat.android": "Snapchat", "com.zhiliaoapp.musically": "TikTok", "com.ss.android.ugc.trill": "TikTok",
        "com.twitter.android": "X", "com.spotify.music": "Spotify", "com.netflix.mediaclient": "Netflix",
        "com.amazon.mShop.android.shopping": "Amazon Shopping", "in.amazon.mShop.android.shopping": "Amazon India",
        "com.amazon.avod.thirdpartyclient": "Prime Video", "com.linkedin.android": "LinkedIn",
        "com.microsoft.teams": "Microsoft Teams", "com.microsoft.office.outlook": "Outlook",
        "us.zoom.videomeetings": "Zoom", "com.skype.raider": "Skype", "com.discord": "Discord",
        "com.reddit.frontpage": "Reddit", "com.pinterest": "Pinterest", "com.viber.voip": "Viber",
        "com.truecaller": "Truecaller", "com.phonepe.app": "PhonePe", "net.one97.paytm": "Paytm",
        "com.miui.gallery": "Gallery", "com.miui.securitycenter": "Security", "com.miui.cleanmaster": "Cleaner",
        "com.miui.videoplayer": "Mi Video", "com.miui.player": "Mi Music", "com.miui.weather2": "Weather",
        "com.miui.notes": "Notes", "com.miui.home": "System launcher", "com.mi.android.globallauncher": "POCO Launcher",
        "com.android.thememanager": "Themes", "com.xiaomi.midrop": "ShareMe", "com.mi.globalbrowser": "Mi Browser",
        "com.miui.android.fashiongallery": "Wallpaper Carousel", "com.android.camera": "Camera",
        "com.android.providers.media": "Media Storage", "com.android.providers.media.module": "Media Storage",
        "com.android.providers.downloads": "Download Manager", "com.android.systemui": "System UI",
        "com.android.settings": "Settings", "android": "Android System",
        "com.sec.android.gallery3d": "Samsung Gallery", "com.samsung.android.messaging": "Samsung Messages",
    ]

    private static let generic: Set<String> = ["android", "app", "apps", "mobile", "client", "lite", "main", "user",
                                                "free", "pro", "global", "launcher", "activity", "phone", "prod"]

    public static func displayName(for packageName: String) -> String {
        if let name = known[packageName] { return name }
        let parts = packageName.split(separator: ".").map(String.init)
        guard var candidate = parts.last else { return packageName }
        for part in parts.reversed() where !generic.contains(part.lowercased()) && part.count > 1 {
            candidate = part
            break
        }
        return candidate.prefix(1).uppercased() + candidate.dropFirst()
    }
}
