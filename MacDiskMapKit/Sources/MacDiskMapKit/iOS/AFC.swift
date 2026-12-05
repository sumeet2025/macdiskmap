import Foundation

/// Apple File Conduit (`com.apple.afc`): read access to the device's media area (/DCIM and
/// friends). Only ReadDirectory and GetFileInfo are used, so nothing on the device can change.
///
/// Packet: 40-byte little-endian header ("CFA6LPAA", entire length, header+parameters length,
/// packet number, operation), then parameters, then data.
public enum AFC {
    public static let serviceName = "com.apple.afc"
    public static let magic = Data("CFA6LPAA".utf8)
    public static let headerSize = 40

    public enum Operation: UInt64 {
        case status = 0x01
        case data = 0x02
        case readDirectory = 0x03
        case getFileInfo = 0x0A
        case getDeviceInfo = 0x0B
    }

    public static let objectNotFound: UInt64 = 8
    public static let permissionDenied: UInt64 = 10

    static func describe(_ code: UInt64) -> String {
        switch code {
        case 7: return "invalid argument"
        case 8: return "not found"
        case 10: return "permission denied"
        case 11: return "service not connected"
        case 12: return "timed out"
        case 17: return "busy"
        default: return "AFC error \(code)"
        }
    }
}

public struct AFCPacket: Equatable {
    public var operation: UInt64
    public var packetNumber: UInt64
    /// Parameters (for requests: the NUL-terminated path).
    public var parameters: Data
    public var payload: Data

    public init(operation: UInt64, packetNumber: UInt64, parameters: Data = Data(), payload: Data = Data()) {
        self.operation = operation
        self.packetNumber = packetNumber
        self.parameters = parameters
        self.payload = payload
    }

    public func encode() -> Data {
        var data = AFC.magic
        let thisLength = UInt64(AFC.headerSize + parameters.count)
        data.appendLE(thisLength + UInt64(payload.count))
        data.appendLE(thisLength)
        data.appendLE(packetNumber)
        data.appendLE(operation)
        data.append(parameters)
        data.append(payload)
        return data
    }

    public struct Header: Equatable {
        public var entireLength: UInt64
        public var thisLength: UInt64
        public var packetNumber: UInt64
        public var operation: UInt64
    }

    public static func decodeHeader(_ data: Data) throws -> Header {
        guard data.count >= AFC.headerSize, data.prefix(8) == AFC.magic else {
            throw IOSDeviceError.protocolError("bad AFC header")
        }
        let header = Header(entireLength: data.readLE(UInt64.self, at: 8), thisLength: data.readLE(UInt64.self, at: 16),
                            packetNumber: data.readLE(UInt64.self, at: 24), operation: data.readLE(UInt64.self, at: 32))
        guard header.thisLength >= UInt64(AFC.headerSize), header.entireLength >= header.thisLength,
              header.entireLength < (64 << 20) else {
            throw IOSDeviceError.protocolError("bad AFC lengths")
        }
        return header
    }

    /// Reads one packet from a stream.
    public static func read(from stream: ByteStream) throws -> AFCPacket {
        let header = try decodeHeader(stream.read(exactly: AFC.headerSize))
        let rest = try stream.read(exactly: Int(header.entireLength) - AFC.headerSize)
        let split = Int(header.thisLength) - AFC.headerSize
        return AFCPacket(operation: header.operation, packetNumber: header.packetNumber,
                         parameters: Data(rest.prefix(split)), payload: Data(rest.dropFirst(split)))
    }

    /// Strings separated by NULs (directory listings, key/value file info).
    public static func strings(_ data: Data) -> [String] {
        data.split(separator: 0, omittingEmptySubsequences: false).dropLast(data.last == 0 ? 1 : 0)
            .map { String(decoding: $0, as: UTF8.self) }
    }
}

/// What GetFileInfo returns for one path.
public struct AFCFileInfo: Equatable, Sendable {
    public var size: Int64
    /// 512-byte blocks allocated, when the device says.
    public var blocks: Int64?
    public var kind: ItemKind
    public var modified: Date?

    public init(size: Int64, blocks: Int64? = nil, kind: ItemKind, modified: Date? = nil) {
        self.size = size
        self.blocks = blocks
        self.kind = kind
        self.modified = modified
    }

    public var allocatedBytes: Int64 { blocks.map { $0 * 512 } ?? size }

    public static func parse(_ data: Data) -> AFCFileInfo {
        let items = AFCPacket.strings(data)
        var values: [String: String] = [:]
        var index = 0
        while index + 1 < items.count {
            values[items[index]] = items[index + 1]
            index += 2
        }
        let kind: ItemKind
        switch values["st_ifmt"] {
        case "S_IFDIR": kind = .directory
        case "S_IFREG": kind = .file
        case "S_IFLNK": kind = .symbolicLink
        default: kind = .other
        }
        // st_mtime is nanoseconds since 1970.
        let modified = values["st_mtime"].flatMap { UInt64($0) }.map { Date(timeIntervalSince1970: Double($0) / 1_000_000_000) }
        return AFCFileInfo(size: values["st_size"].flatMap { Int64($0) } ?? 0,
                           blocks: values["st_blocks"].flatMap { Int64($0) },
                           kind: kind, modified: modified)
    }
}

/// A read-only AFC session on one service connection.
public final class AFCClient {
    public let stream: ByteStream
    private var packetNumber: UInt64 = 0

    public init(stream: ByteStream) {
        self.stream = stream
    }

    private func perform(_ operation: AFC.Operation, path: String) throws -> Data {
        var parameters = Data(path.utf8)
        parameters.append(0)
        let request = AFCPacket(operation: operation.rawValue, packetNumber: packetNumber, parameters: parameters)
        packetNumber &+= 1
        try stream.write(request.encode())
        let reply = try AFCPacket.read(from: stream)
        let body = reply.parameters + reply.payload
        if reply.operation == AFC.Operation.status.rawValue {
            let code = body.count >= 8 ? body.readLE(UInt64.self, at: 0) : 0
            if code != 0 { throw IOSDeviceError.afc(code: code, path: path) }
            return Data()
        }
        guard reply.operation == AFC.Operation.data.rawValue else {
            throw IOSDeviceError.protocolError("AFC operation \(reply.operation)")
        }
        return body
    }

    /// Names in a directory, without "." and "..".
    public func readDirectory(_ path: String) throws -> [String] {
        try AFCPacket.strings(perform(.readDirectory, path: path)).filter { $0 != "." && $0 != ".." && !$0.isEmpty }
    }

    public func fileInfo(_ path: String) throws -> AFCFileInfo {
        AFCFileInfo.parse(try perform(.getFileInfo, path: path))
    }

    public func close() { stream.close() }
}

/// URLs for iPhone scan results. Their own scheme keeps `isFileURL` false, so Reveal in Finder
/// and Move to Trash never apply to them.
public enum IOSLocation {
    public static let scheme = "macdiskmap-ios"

    public static func url(deviceKey: String, name: String) -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = MTPLocation.sanitizedHost(deviceKey)
        components.path = "/" + name.replacingOccurrences(of: "/", with: "∕")
        return components.url ?? URL(string: "\(scheme)://device/media")!
    }

    public static func isIOS(_ url: URL) -> Bool { url.scheme == scheme }
}

/// Walks a folder on the device over AFC and builds the same `FileNode` tree as `DiskScanner`.
public struct AFCScanner {
    public init() {}

    public func scan(client: AFCClient, rootPath: String, rootURL: URL, rootName: String,
                     isCancelled: () -> Bool = { false },
                     progress: ((ScanProgress) -> Void)? = nil) throws -> ScanResult {
        let start = Date()
        var scanProgress = ScanProgress()
        var lastReport = Date.distantPast
        var unreadablePaths: [String] = []
        var nextID: UInt64 = 1

        func report(force: Bool) {
            guard let progress else { return }
            let now = Date()
            if force || now.timeIntervalSince(lastReport) > 0.1 {
                lastReport = now
                progress(scanProgress)
            }
        }

        let rootInfo: AFCFileInfo
        do {
            rootInfo = try client.fileInfo(rootPath)
        } catch IOSDeviceError.afc(let code, _) where code == AFC.objectNotFound {
            throw IOSDeviceError.protocolError("there's no \(rootPath) folder on this device")
        }
        guard rootInfo.kind == .directory else {
            throw IOSDeviceError.protocolError("\(rootPath) isn't a folder")
        }

        let root = FileNode(url: rootURL, name: rootName, kind: .directory, deviceID: 0, inode: 0)
        root.modificationDate = rootInfo.modified
        var stack: [(node: FileNode, path: String, depth: Int)] = [(root, rootPath, 0)]

        while let folder = stack.popLast() {
            if isCancelled() { throw CancellationError() }
            let names: [String]
            do {
                names = try client.readDirectory(folder.path)
            } catch IOSDeviceError.afc(let code, _) {
                folder.node.isReadable = false
                scanProgress.unreadableItems += 1
                if unreadablePaths.count < 500 { unreadablePaths.append("\(folder.path) (\(AFC.describe(code)))") }
                continue
            }
            for name in names.sorted() {
                if isCancelled() { throw CancellationError() }
                let path = folder.path == "/" ? "/" + name : folder.path + "/" + name
                let info: AFCFileInfo
                do {
                    info = try client.fileInfo(path)
                } catch IOSDeviceError.afc(let code, _) {
                    scanProgress.unreadableItems += 1
                    if unreadablePaths.count < 500 { unreadablePaths.append("\(path) (\(AFC.describe(code)))") }
                    continue
                }
                let node = FileNode(url: folder.node.url.appendingPathComponent(name), name: name,
                                    kind: info.kind, deviceID: 0, inode: nextID)
                nextID += 1
                node.modificationDate = info.modified
                folder.node.append(child: node)
                if info.kind == .directory {
                    if folder.depth < 64 { stack.append((node, path, folder.depth + 1)) }
                } else {
                    node.ownLogicalSize = info.size
                    node.ownAllocatedSize = info.allocatedBytes
                    if info.kind == .file { scanProgress.filesScanned += 1 }
                    scanProgress.logicalBytes += info.size
                    scanProgress.allocatedBytes += info.allocatedBytes
                }
            }
            scanProgress.directoriesScanned += 1
            scanProgress.currentPath = folder.path
            report(force: false)
        }

        root.aggregate()
        report(force: true)
        return ScanResult(root: root, progress: scanProgress, duration: Date().timeIntervalSince(start),
                          unreadablePaths: unreadablePaths, permissionDeniedCount: 0)
    }
}
