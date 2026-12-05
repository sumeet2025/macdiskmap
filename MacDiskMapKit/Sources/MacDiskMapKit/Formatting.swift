import Foundation

/// Byte and percentage formatting. Uses decimal units (1 KB = 1,000 bytes), like Finder.
public enum SizeFormatter {
    private static let units = ["bytes", "KB", "MB", "GB", "TB", "PB"]

    public static func string(_ bytes: Int64) -> String {
        let negative = bytes < 0
        var value = Double(bytes.magnitude)
        var unit = 0
        while value >= 999.5 && unit < units.count - 1 {
            value /= 1000
            unit += 1
        }
        let sign = negative ? "-" : ""
        if unit == 0 {
            let n = Int(value.rounded())
            return "\(sign)\(n) \(n == 1 ? "byte" : "bytes")"
        }
        let digits = value < 10 ? 2 : (value < 100 ? 1 : 0)
        return "\(sign)\(String(format: "%.\(digits)f", value)) \(units[unit])"
    }

    /// "12.3%" style; "<0.1%" for tiny non-zero shares.
    public static func percent(_ fraction: Double) -> String {
        if fraction <= 0 { return "0%" }
        let pct = fraction * 100
        if pct < 0.1 { return "<0.1%" }
        if pct >= 99.95 && pct < 100 { return "99.9%" }
        return String(format: pct < 10 ? "%.1f%%" : "%.0f%%", pct)
    }
}
