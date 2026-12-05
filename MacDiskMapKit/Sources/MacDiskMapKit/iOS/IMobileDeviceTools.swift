import Foundation

/// Optional fallback through libimobiledevice's command-line tools (`brew install
/// libimobiledevice ideviceinstaller`), used only if the built-in connection can't do TLS on this
/// Mac. MacDiskMap doesn't bundle or link them; it runs them if they're installed.
public struct IMobileDeviceTools: Sendable {
    public let ideviceinfo: URL
    public let ideviceinstaller: URL?

    public init(ideviceinfo: URL, ideviceinstaller: URL?) {
        self.ideviceinfo = ideviceinfo
        self.ideviceinstaller = ideviceinstaller
    }

    public var sourceName: String { "libimobiledevice (\(ideviceinfo.deletingLastPathComponent().path))" }

    public static func candidateDirectories(environment: [String: String] = ProcessInfo.processInfo.environment) -> [String] {
        var directories = ["/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin"]
        directories += (environment["PATH"] ?? "").split(separator: ":").map(String.init)
        var seen = Set<String>()
        return directories.filter { seen.insert($0).inserted }
    }

    public static func locate(environment: [String: String] = ProcessInfo.processInfo.environment) -> IMobileDeviceTools? {
        for directory in candidateDirectories(environment: environment) {
            let info = directory + "/ideviceinfo"
            guard FileManager.default.isExecutableFile(atPath: info) else { continue }
            let installer = directory + "/ideviceinstaller"
            return IMobileDeviceTools(ideviceinfo: URL(fileURLWithPath: info),
                                      ideviceinstaller: FileManager.default.isExecutableFile(atPath: installer)
                                          ? URL(fileURLWithPath: installer) : nil)
        }
        return nil
    }

    private func run(_ executable: URL, _ arguments: [String], timeout: TimeInterval = 60) throws -> Data {
        let result: ADBCommandLine.RunResult
        do {
            result = try ADBCommandLine.run(executable, arguments: arguments, timeout: timeout)
        } catch ADBError.timeout {
            throw IOSDeviceError.timeout
        } catch {
            throw IOSDeviceError.tool("Couldn't run \(executable.lastPathComponent): \(error.localizedDescription)")
        }
        guard result.status == 0 else {
            throw Self.error(from: result.stderr.isEmpty ? result.stdout : result.stderr, tool: executable.lastPathComponent)
        }
        return Data(result.stdout.utf8)
    }

    /// Maps the tools' error text.
    public static func error(from text: String, tool: String) -> IOSDeviceError {
        let lower = text.lowercased()
        if lower.contains("password protected") || lower.contains("passcode") { return .locked }
        if lower.contains("pairing dialog response pending") { return .pairingPending }
        if lower.contains("user denied") { return .pairingDenied }
        if lower.contains("invalid hostid") || lower.contains("not paired") || lower.contains("invalid host id") { return .invalidHostID }
        if lower.contains("no device found") || lower.contains("device not found") { return .notConnected }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return .tool("\(tool) failed: \(trimmed.isEmpty ? "no details" : trimmed)")
    }

    public func readOverview(udid: String) throws -> IOSDeviceOverview {
        let general = try run(ideviceinfo, ["-u", udid, "-x"])
        let usage = try run(ideviceinfo, ["-u", udid, "-q", "com.apple.disk_usage", "-x"])
        let factory = try? run(ideviceinfo, ["-u", udid, "-q", "com.apple.disk_usage.factory", "-x"])
        return try Self.parseOverview(general: general, usage: usage, factory: factory)
    }

    public static func parseOverview(general: Data, usage: Data, factory: Data?) throws -> IOSDeviceOverview {
        IOSDeviceOverview.parse(general: try Plist.decodeDictionary(general),
                                usage: try Plist.decodeDictionary(usage),
                                factory: factory.flatMap { try? Plist.decodeDictionary($0) } ?? [:])
    }

    public func readApps(udid: String) throws -> [IOSApp] {
        guard let installer = ideviceinstaller else {
            throw IOSDeviceError.tool("ideviceinstaller isn't installed (brew install ideviceinstaller).")
        }
        let attributes = InstallationProxy.returnAttributes.flatMap { ["-a", $0] }
        // Newer ideviceinstaller uses subcommands; older versions use -l -o options.
        let attempts: [[String]] = [
            ["-u", udid, "list", "--all", "--xml"] + attributes,
            ["-u", udid, "-l", "-o", "xml", "-o", "list_all"],
        ]
        var lastError: Error = IOSDeviceError.tool("ideviceinstaller didn't list any apps")
        for arguments in attempts {
            do {
                let output = try run(installer, arguments, timeout: 300)
                return try Self.parseAppList(output)
            } catch let error as IOSDeviceError where !error.needsTrust && error != .locked && error != .notConnected {
                lastError = error
            }
        }
        throw lastError
    }

    /// `ideviceinstaller -U <id>` (older) or `ideviceinstaller uninstall <id>` (newer).
    public func uninstall(udid: String, bundleID: String) throws {
        guard let installer = ideviceinstaller else {
            throw IOSDeviceError.tool("ideviceinstaller isn't installed (brew install ideviceinstaller).")
        }
        guard !bundleID.isEmpty, !bundleID.hasPrefix("-") else { throw IOSDeviceError.uninstallFailed("invalid app ID") }
        let attempts: [[String]] = [
            ["-u", udid, "-U", bundleID],
            ["-u", udid, "uninstall", bundleID],
        ]
        var lastError: Error = IOSDeviceError.tool("ideviceinstaller couldn't uninstall \(bundleID)")
        for arguments in attempts {
            do {
                let output = String(decoding: try run(installer, arguments, timeout: 300), as: UTF8.self)
                try Self.checkUninstallOutput(output)
                return
            } catch let error as IOSDeviceError {
                if case .uninstallFailed = error { throw error }
                if error.needsTrust || error == .locked || error == .notConnected { throw error }
                lastError = error
            }
        }
        throw lastError
    }

    /// ideviceinstaller prints "Uninstall: Complete" on success and "ERROR: ..." on failure,
    /// sometimes with a zero exit status.
    public static func checkUninstallOutput(_ output: String) throws {
        let lines = output.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        if let error = lines.first(where: { $0.uppercased().hasPrefix("ERROR") }) {
            throw IOSDeviceError.uninstallFailed(error)
        }
    }

    /// `ideviceinstaller ... --xml` prints a plist array of app dictionaries.
    public static func parseAppList(_ data: Data) throws -> [IOSApp] {
        // Skip anything printed before the plist.
        let start = data.range(of: Data("<?xml".utf8))?.lowerBound ?? data.startIndex
        let list = try Plist.decodeArray(Data(data[start...]))
        return list.compactMap { Plist.dict($0).flatMap(InstallationProxy.parseApp) }
            .sorted { $0.totalBytes > $1.totalBytes }
    }
}
