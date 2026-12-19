import Foundation

/// Elapsed and remaining time text for long-running work such as the duplicate search.
public enum DuplicateTiming {
    /// "0:18", "2:05" or "1:02:05".
    public static func elapsedString(_ seconds: TimeInterval) -> String {
        let total = seconds.isFinite ? max(0, Int(seconds)) : 0
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, s) }
        return String(format: "%d:%02d", m, s)
    }

    /// "Almost done", "About 25s left", "About 1 min left" or "About 2 hr left".
    public static func remainingString(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds >= 5 else { return "Almost done" }
        let roundedSeconds = Int((seconds / 5).rounded()) * 5
        if roundedSeconds < 60 { return "About \(roundedSeconds)s left" }
        if seconds < 3600 {
            let minutes = max(1, Int((seconds / 60).rounded()))
            return minutes == 1 ? "About 1 min left" : "About \(minutes) min left"
        }
        let hours = max(1, Int((seconds / 3600).rounded()))
        return hours == 1 ? "About 1 hr left" : "About \(hours) hr left"
    }
}
