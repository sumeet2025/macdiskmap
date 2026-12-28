import Foundation

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Thin wrappers over POSIX calls so the scanner behaves the same on macOS and Linux.
enum POSIX {
    /// `lstat`: never follows symbolic links.
    static func lstatPath(_ path: String) -> (status: Int32, info: stat) {
        var info = stat()
        let status = path.withCString { lstat($0, &info) }
        return (status, info)
    }

    /// `stat`: follows symbolic links.
    static func statPath(_ path: String) -> (status: Int32, info: stat) {
        var info = stat()
        let status = path.withCString { stat($0, &info) }
        return (status, info)
    }

    static func kind(of mode: mode_t) -> ItemKind {
        switch mode & S_IFMT {
        case S_IFDIR: return .directory
        case S_IFREG: return .file
        case S_IFLNK: return .symbolicLink
        default: return .other
        }
    }

    static func allocatedBytes(_ info: stat) -> Int64 {
        // st_blocks counts 512-byte units on both macOS and Linux.
        let blocks = max(0, Int64(info.st_blocks))
        let (bytes, overflow) = blocks.multipliedReportingOverflow(by: 512)
        return overflow ? Int64.max : bytes
    }

    /// True when the file is a dataless / evicted cloud placeholder (macOS `SF_DATALESS` or zero
    /// allocated blocks with positive logical size). Opening such a file on macOS triggers a download.
    static func isDataless(_ info: stat) -> Bool {
        #if os(macOS)
        if (info.st_flags & UInt32(SF_DATALESS)) != 0 { return true }
        #endif
        return info.st_blocks == 0 && info.st_size > 0
    }

    static func isDatalessPath(_ path: String) -> Bool {
        let (status, info) = lstatPath(path)
        guard status == 0 else { return false }
        return isDataless(info)
    }

    /// The item's device ID as an unsigned value. On macOS `st_dev` is a signed 32-bit number, and
    /// some volumes (network, FUSE and system mounts) report IDs with the top bit set, which would
    /// trap in a plain `UInt64(...)` conversion. Reading the bits keeps every ID distinct.
    static func deviceID(_ info: stat) -> UInt64 {
        UInt64(truncatingIfNeeded: info.st_dev.magnitudeBits)
    }

    static func modificationDate(_ info: stat) -> Date {
        #if canImport(Darwin)
        let t = info.st_mtimespec
        #else
        let t = info.st_mtim
        #endif
        return Date(timeIntervalSince1970: TimeInterval(t.tv_sec) + TimeInterval(t.tv_nsec) / 1_000_000_000)
    }

    static var currentErrno: Int32 { errno }

    static func errorDescription(_ code: Int32) -> String {
        String(cString: strerror(code))
    }

    /// Entry names in a directory (excluding "." and ".."), or the errno on failure.
    static func directoryEntryNames(_ path: String) -> Result<[String], POSIXErrorCode> {
        guard let dir = path.withCString({ opendir($0) }) else {
            return .failure(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        defer { closedir(dir) }
        var names: [String] = []
        while let entry = readdir(dir) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) { ptr -> String in
                ptr.withMemoryRebound(to: CChar.self, capacity: 1024) {
                    String(cString: $0)
                }
            }
            if name == "." || name == ".." { continue }
            names.append(name)
        }
        return .success(names)
    }
}

/// Permission-style errors that mean "the user (or Full Disk Access) would need to allow this".
enum POSIXErrorCode: Int32, Error {
    case EPERM = 1
    case ENOENT = 2
    case EACCES = 13
    case EIO = 5

    var isPermission: Bool { self == .EPERM || self == .EACCES }
}

extension Int32 {
    var isPermissionErrno: Bool { self == EPERM || self == EACCES }
}


extension BinaryInteger {
    /// The value's bit pattern as an unsigned 64-bit number, without trapping on negatives.
    var magnitudeBits: UInt64 {
        if Self.isSigned && bitWidth < 64 {
            // Sign-extension would turn -1 into 0xFFFF…; mask to the type's own width instead.
            let mask: UInt64 = (1 << UInt64(bitWidth)) - 1
            return UInt64(truncatingIfNeeded: self) & mask
        }
        return UInt64(truncatingIfNeeded: self)
    }
}
