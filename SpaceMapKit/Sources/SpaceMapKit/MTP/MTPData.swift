import Foundation

/// Little-endian reader for PTP/MTP datasets.
struct MTPReader {
    let bytes: [UInt8]
    private(set) var offset: Int

    init(_ bytes: [UInt8], offset: Int = 0) {
        self.bytes = bytes
        self.offset = offset
    }

    var remaining: Int { bytes.count - offset }
    var isAtEnd: Bool { offset >= bytes.count }

    private mutating func take(_ count: Int, _ what: String) throws -> ArraySlice<UInt8> {
        guard count >= 0, remaining >= count else {
            throw MTPError.malformed("\(what): needs \(count) bytes, \(max(0, remaining)) left")
        }
        let slice = bytes[offset..<(offset + count)]
        offset += count
        return slice
    }

    mutating func skip(_ count: Int) throws {
        _ = try take(count, "skip")
    }

    mutating func u8() throws -> UInt8 {
        try take(1, "UINT8").first!
    }

    mutating func u16() throws -> UInt16 {
        let s = try take(2, "UINT16")
        return UInt16(s[s.startIndex]) | UInt16(s[s.startIndex + 1]) << 8
    }

    mutating func u32() throws -> UInt32 {
        let s = try take(4, "UINT32")
        var value: UInt32 = 0
        for (i, byte) in s.enumerated() { value |= UInt32(byte) << (8 * UInt32(i)) }
        return value
    }

    mutating func u64() throws -> UInt64 {
        let s = try take(8, "UINT64")
        var value: UInt64 = 0
        for (i, byte) in s.enumerated() { value |= UInt64(byte) << (8 * UInt64(i)) }
        return value
    }

    mutating func raw(_ count: Int) throws -> [UInt8] {
        Array(try take(count, "bytes"))
    }

    /// PTP string: a UINT8 count of UTF-16LE code units including the terminating NUL, then the units.
    mutating func string() throws -> String {
        let count = Int(try u8())
        if count == 0 { return "" }
        var units: [UInt16] = []
        units.reserveCapacity(count)
        for _ in 0..<count { units.append(try u16()) }
        while let last = units.last, last == 0 { units.removeLast() }
        return String(decoding: units, as: UTF16.self)
    }

    /// PTP array: a UINT32 element count, then the elements.
    mutating func array<T>(elementSize: Int, _ read: (inout MTPReader) throws -> T) throws -> [T] {
        let count = Int(try u32())
        // Refuse counts the remaining bytes can't possibly hold, so a corrupt length can't allocate gigabytes.
        guard elementSize <= 0 || count <= remaining / max(1, elementSize) else {
            throw MTPError.malformed("array of \(count) elements in \(remaining) bytes")
        }
        var result: [T] = []
        result.reserveCapacity(count)
        for _ in 0..<count { result.append(try read(&self)) }
        return result
    }

    mutating func u16Array() throws -> [UInt16] { try array(elementSize: 2) { try $0.u16() } }
    mutating func u32Array() throws -> [UInt32] { try array(elementSize: 4) { try $0.u32() } }
}

/// Little-endian writer, used for commands and by tests to build device responses.
public struct MTPWriter {
    public private(set) var bytes: [UInt8] = []

    public init() {}

    public mutating func u8(_ v: UInt8) { bytes.append(v) }
    public mutating func u16(_ v: UInt16) { bytes.append(UInt8(v & 0xFF)); bytes.append(UInt8(v >> 8)) }
    public mutating func u32(_ v: UInt32) { for i in 0..<4 { bytes.append(UInt8((v >> (8 * UInt32(i))) & 0xFF)) } }
    public mutating func u64(_ v: UInt64) { for i in 0..<8 { bytes.append(UInt8((v >> (8 * UInt64(i))) & 0xFF)) } }
    public mutating func raw(_ v: [UInt8]) { bytes.append(contentsOf: v) }

    /// Writes a PTP string. Longer than 254 UTF-16 units is truncated (the count is one byte).
    public mutating func string(_ s: String) {
        if s.isEmpty { u8(0); return }
        var units = Array(s.utf16.prefix(254))
        units.append(0)
        u8(UInt8(units.count))
        for unit in units { u16(unit) }
    }

    public mutating func u16Array(_ values: [UInt16]) { u32(UInt32(values.count)); values.forEach { u16($0) } }
    public mutating func u32Array(_ values: [UInt32]) { u32(UInt32(values.count)); values.forEach { u32($0) } }
}

/// PTP DateTime strings: "YYYYMMDDThhmmss", optionally ".s" tenths, then "Z" or "+hhmm"/"-hhmm".
public enum MTPDateTime {
    /// "YYYYMMDDThhmmss" in `timeZone` (the Mac's by default, matching how `parse` reads zoneless dates).
    public static func format(_ date: Date, timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        func two(_ v: Int?) -> String { String(format: "%02d", v ?? 0) }
        return String(format: "%04d", c.year ?? 1970) + two(c.month) + two(c.day) + "T" + two(c.hour) + two(c.minute) + two(c.second)
    }

    /// Parses a PTP date. Without a zone the string is local time on the device, which for a phone
    /// on the user's desk is the Mac's own zone, so `defaultTimeZone` is the Mac's by default.
    public static func parse(_ string: String, defaultTimeZone: TimeZone = .current) -> Date? {
        let chars = Array(string.utf8)
        guard chars.count >= 15, chars[8] == UInt8(ascii: "T") else { return nil }
        func number(_ range: Range<Int>) -> Int? {
            var value = 0
            for i in range {
                let c = chars[i]
                guard c >= 48, c <= 57 else { return nil }
                value = value * 10 + Int(c - 48)
            }
            return value
        }
        guard let year = number(0..<4), let month = number(4..<6), let day = number(6..<8),
              let hour = number(9..<11), let minute = number(11..<13), let second = number(13..<15),
              year >= 1970, (1...12).contains(month), (1...31).contains(day),
              hour < 24, minute < 60, second < 61 else { return nil }

        var index = 15
        var tenths = 0
        if index < chars.count, chars[index] == UInt8(ascii: ".") {
            index += 1
            if index < chars.count, let t = number(index..<(index + 1)) { tenths = t; index += 1 }
            // Ignore any further fraction digits.
            while index < chars.count, chars[index] >= 48, chars[index] <= 57 { index += 1 }
        }

        var zone = defaultTimeZone
        if index < chars.count {
            let c = chars[index]
            if c == UInt8(ascii: "Z") {
                zone = TimeZone(secondsFromGMT: 0)!
            } else if (c == UInt8(ascii: "+") || c == UInt8(ascii: "-")), chars.count >= index + 5,
                      let hh = number((index + 1)..<(index + 3)), let mm = number((index + 3)..<(index + 5)) {
                let seconds = (hh * 3600 + mm * 60) * (c == UInt8(ascii: "-") ? -1 : 1)
                zone = TimeZone(secondsFromGMT: seconds) ?? defaultTimeZone
            }
        }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        components.hour = hour
        components.minute = minute
        components.second = min(second, 59)
        guard let date = calendar.date(from: components) else { return nil }
        return date.addingTimeInterval(Double(tenths) / 10)
    }
}
