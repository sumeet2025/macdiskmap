import Foundation

/// Runs shell commands through an installed `adb` (Android platform tools), for when an adb server
/// already holds the phone's debugging interface. MacDiskMap doesn't bundle adb.
public final class ADBCommandLine: ADBShell {
    public let executable: URL
    public let serial: String?

    public init(executable: URL, serial: String?) {
        self.executable = executable
        self.serial = serial
    }

    /// Places adb is usually installed. Apps started from the Finder don't get the shell's PATH,
    /// so look in the usual places explicitly.
    public static func candidatePaths(environment: [String: String] = ProcessInfo.processInfo.environment,
                                      home: String = NSHomeDirectory()) -> [String] {
        var paths: [String] = []
        for key in ["ANDROID_HOME", "ANDROID_SDK_ROOT"] {
            if let sdk = environment[key], !sdk.isEmpty { paths.append(sdk + "/platform-tools/adb") }
        }
        paths += [
            "/opt/homebrew/bin/adb",                    // Homebrew on Apple silicon
            "/usr/local/bin/adb",                       // Homebrew on Intel
            home + "/Library/Android/sdk/platform-tools/adb", // Android Studio
            "/opt/homebrew/share/android-commandlinetools/platform-tools/adb",
        ]
        for directory in (environment["PATH"] ?? "").split(separator: ":") {
            paths.append(String(directory) + "/adb")
        }
        var seen = Set<String>()
        return paths.filter { seen.insert($0).inserted }
    }

    public static func locate(environment: [String: String] = ProcessInfo.processInfo.environment,
                              home: String = NSHomeDirectory()) -> URL? {
        candidatePaths(environment: environment, home: home)
            .first { FileManager.default.isExecutableFile(atPath: $0) }
            .map { URL(fileURLWithPath: $0) }
    }

    public func shell(_ command: String, timeout: TimeInterval = 30) throws -> String {
        var arguments: [String] = []
        if let serial, !serial.isEmpty { arguments += ["-s", serial] }
        arguments += ["shell", command]
        let result = try Self.run(executable, arguments: arguments, timeout: timeout)
        if result.status != 0 {
            throw Self.error(from: result.stderr.isEmpty ? result.stdout : result.stderr)
        }
        return result.stdout
    }

    /// Maps adb's error text to an ADBError.
    static func error(from message: String) -> ADBError {
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = text.lowercased()
        if lower.contains("unauthorized") { return .unauthorized }
        if lower.contains("no devices") || lower.contains("not found") || lower.contains("offline") {
            return .adbTool("adb doesn't list this phone (\(text)). Unplug it, plug it back in, and check that USB debugging is on.")
        }
        return .adbTool(text.isEmpty ? "failed" : text)
    }

    struct RunResult {
        var status: Int32
        var stdout: String
        var stderr: String
    }

    static func run(_ executable: URL, arguments: [String], timeout: TimeInterval) throws -> RunResult {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        let out = Pipe()
        let err = Pipe()
        process.standardOutput = out
        process.standardError = err
        process.standardInput = FileHandle.nullDevice

        // Drain both pipes while the process runs so a large output can't fill a pipe and stall it.
        let group = DispatchGroup()
        let collected = Collected()
        for (pipe, isError) in [(out, false), (err, true)] {
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                collected.set(data, isError: isError)
                group.leave()
            }
        }
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        do {
            try process.run()
        } catch {
            // Close our ends so the drain threads finish.
            try? out.fileHandleForWriting.close()
            try? err.fileHandleForWriting.close()
            throw ADBError.adbTool("couldn't start \(executable.path): \(error.localizedDescription)")
        }
        if finished.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            _ = group.wait(timeout: .now() + 2)
            throw ADBError.timeout
        }
        _ = group.wait(timeout: .now() + 5)
        return RunResult(status: process.terminationStatus,
                         stdout: String(decoding: collected.stdout, as: UTF8.self),
                         stderr: String(decoding: collected.stderr, as: UTF8.self))
    }

    private final class Collected: @unchecked Sendable {
        private let lock = NSLock()
        private var out = Data()
        private var err = Data()
        func set(_ data: Data, isError: Bool) {
            lock.lock(); if isError { err = data } else { out = data }; lock.unlock()
        }
        var stdout: Data { lock.lock(); defer { lock.unlock() }; return out }
        var stderr: Data { lock.lock(); defer { lock.unlock() }; return err }
    }
}
