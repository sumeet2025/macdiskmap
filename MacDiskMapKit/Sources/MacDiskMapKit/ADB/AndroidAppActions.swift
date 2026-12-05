import Foundation

/// The only two commands that change anything on an Android phone from the Apps view, and how
/// their output is read. Both are offered for user-installed apps only.
public enum AndroidAppAction: String, Sendable, Hashable {
    /// `pm uninstall <package>`: removes the app and all its data.
    case uninstall
    /// `pm clear <package>`: keeps the app but deletes its data and cache, like a fresh install.
    case clearData
}

public enum AndroidAppActionError: Error, LocalizedError, Equatable, Sendable {
    /// The phone blocks the command until a security setting is turned on (Xiaomi's
    /// "USB debugging (Security settings)").
    case needsSecuritySetting(String)
    case failed(String)
    case invalidPackage(String)

    public var errorDescription: String? {
        switch self {
        case .needsSecuritySetting(let detail):
            return "The phone refused (\(detail)). On Xiaomi/Redmi phones turn on Settings › Additional settings › Developer options › USB debugging (Security settings) (it needs a Mi account and a SIM), then try again. Other phones may have a similar \"Disable permission monitoring\" switch in Developer options."
        case .failed(let detail):
            return detail
        case .invalidPackage(let name):
            return "\"\(name)\" isn't a valid package name."
        }
    }
}

public enum AndroidAppActions {
    static let exitMarker = "MDM_EXIT:"

    /// Package names are letters, digits, underscores and dots; anything else is refused so it
    /// can never reach the shell.
    public static func isValidPackage(_ name: String) -> Bool {
        !name.isEmpty && name.count <= 255 && !name.hasPrefix(".")
            && name.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "_" || $0 == ".") }
    }

    /// The shell command. stderr is folded in and the exit status appended, so the result reads
    /// the same over USB debugging and through an adb binary.
    public static func command(_ action: AndroidAppAction, package: String) throws -> String {
        guard isValidPackage(package) else { throw AndroidAppActionError.invalidPackage(package) }
        let base: String
        switch action {
        case .uninstall: base = "pm uninstall \(package)"
        case .clearData: base = "pm clear \(package)"
        }
        return "\(base) 2>&1; echo \(exitMarker)$?"
    }

    /// Reads `pm`'s answer: "Success" on success; "Failure [DELETE_FAILED_…]" or a
    /// SecurityException when something stops it.
    public static func parse(_ output: String, action: AndroidAppAction) throws {
        var lines = output.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        var exitStatus: Int?
        if let index = lines.lastIndex(where: { $0.hasPrefix(exitMarker) }) {
            exitStatus = Int(lines[index].dropFirst(exitMarker.count))
            lines.remove(at: index)
        }
        if lines.contains("Success") && (exitStatus ?? 0) == 0 { return }
        let text = lines.joined(separator: " ")
        let lower = text.lowercased()
        if lower.contains("securityexception") || lower.contains("permission denial")
            || lower.contains("delete_failed_user_restricted") || lower.contains("not allowed")
            || lower.contains("does not have permission") {
            throw AndroidAppActionError.needsSecuritySetting(shorten(firstMatch(lines, ["SecurityException", "Permission", "DELETE_FAILED", "not allowed"]) ?? text))
        }
        if let failure = lines.first(where: { $0.hasPrefix("Failure") }) {
            if failure.contains("DELETE_FAILED_INTERNAL_ERROR") {
                // MIUI reports a blocked uninstall this way when the security setting is off.
                throw AndroidAppActionError.needsSecuritySetting(failure)
            }
            if failure.contains("DELETE_FAILED") {
                throw AndroidAppActionError.needsSecuritySetting(failure)
            }
            throw AndroidAppActionError.failed("Android said: \(failure)")
        }
        if lines.contains("Failed") || lower.contains("unknown package") {
            throw AndroidAppActionError.failed("Android couldn't \(action == .uninstall ? "uninstall" : "clear") it (\(shorten(text.isEmpty ? "Failed" : text))).")
        }
        if text.isEmpty && exitStatus == 0 { return }
        throw AndroidAppActionError.failed("Unexpected answer from the phone: \(shorten(text.isEmpty ? "no output" : text))")
    }

    /// Runs one action through a shell (USB debugging or an adb binary).
    public static func perform(_ action: AndroidAppAction, package: String, shell: ADBShell) throws {
        let command = try command(action, package: package)
        let output: String
        do {
            output = try shell.shell(command, timeout: 120)
        } catch ADBError.adbTool(let text) {
            output = text
        }
        try parse(output, action: action)
    }

    private static func firstMatch(_ lines: [String], _ needles: [String]) -> String? {
        lines.first { line in needles.contains { line.localizedCaseInsensitiveContains($0) } }
    }

    private static func shorten(_ text: String) -> String {
        text.count > 200 ? String(text.prefix(200)) + "…" : text
    }
}
