import Foundation

/// What the centre status gutter shows for one compared row.
public enum CompareGutterMarker: String, Sendable, Hashable {
    /// Item exists only on the left; arrow points left.
    case onlyLeft
    /// Item exists only on the right; arrow points right.
    case onlyRight
    /// Both sides match.
    case identical
    /// A difference with no larger/newer side (content, type, or a folder that contains differences).
    case different
    /// Size or date differs, and the left side is larger or newer; arrow points left.
    case pointsLeft
    /// Size or date differs, and the right side is larger or newer; arrow points right.
    case pointsRight
    case unreadable
    /// Hidden by the ignore list.
    case ignored
}

/// Symbol choice and a spoken tooltip for the Compare status gutter.
public struct CompareGutterInfo: Sendable, Equatable {
    public let marker: CompareGutterMarker
    public let tooltip: String
    public let status: CompareStatus

    public init(marker: CompareGutterMarker, tooltip: String, status: CompareStatus) {
        self.marker = marker
        self.tooltip = tooltip
        self.status = status
    }
}

public enum CompareGutter {
    /// Describes the centre gutter for a row pair. Folders use their aggregate status.
    public static func info(for node: CompareNode) -> CompareGutterInfo {
        switch node.status {
        case .onlyInLeft:
            return CompareGutterInfo(marker: .onlyLeft, tooltip: "Only on left", status: node.status)
        case .onlyInRight:
            return CompareGutterInfo(marker: .onlyRight, tooltip: "Only on right", status: node.status)
        case .identical:
            return CompareGutterInfo(marker: .identical, tooltip: "Identical", status: node.status)
        case .folderIdentical:
            return CompareGutterInfo(marker: .identical, tooltip: "Identical folder", status: node.status)
        case .folderWithDifferences:
            return CompareGutterInfo(marker: .different, tooltip: "Folder contains differences", status: node.status)
        case .differentSize:
            let left = node.left?.displaySize ?? 0
            let right = node.right?.displaySize ?? 0
            let tooltip = "Sizes differ: \(SizeFormatter.string(left)) vs \(SizeFormatter.string(right))"
            let marker: CompareGutterMarker
            if left > right { marker = .pointsLeft }
            else if right > left { marker = .pointsRight }
            else { marker = .different }
            return CompareGutterInfo(marker: marker, tooltip: tooltip, status: node.status)
        case .differentDate:
            return dateInfo(node)
        case .differentContent:
            return CompareGutterInfo(marker: .different, tooltip: "Content differs", status: node.status)
        case .typeMismatch:
            let left = kindWord(node.left?.kind)
            let right = kindWord(node.right?.kind)
            return CompareGutterInfo(
                marker: .different,
                tooltip: "Different types (\(left) vs \(right))",
                status: node.status
            )
        case .unreadable:
            return CompareGutterInfo(marker: .unreadable, tooltip: "Couldn't be read", status: node.status)
        case .ignored:
            return CompareGutterInfo(marker: .ignored, tooltip: "Ignored (\(node.name))", status: node.status)
        }
    }

    private static func dateInfo(_ node: CompareNode) -> CompareGutterInfo {
        let left = node.left?.modificationDate
        let right = node.right?.modificationDate
        guard let left, let right, left != right else {
            return CompareGutterInfo(marker: .different, tooltip: "Dates differ", status: node.status)
        }
        let leftNewer = left > right
        let phrase = durationPhrase(from: min(left, right), to: max(left, right))
        let tooltip = leftNewer
            ? "Left is newer by \(phrase)"
            : "Right is newer by \(phrase)"
        return CompareGutterInfo(
            marker: leftNewer ? .pointsLeft : .pointsRight,
            tooltip: tooltip,
            status: node.status
        )
    }

    /// "3 days", "2 hours", "1 minute", "5 seconds".
    public static func durationPhrase(from older: Date, to newer: Date) -> String {
        let seconds = max(1, Int(newer.timeIntervalSince(older).rounded()))
        let units: [(Int, String)] = [
            (86_400, "day"),
            (3_600, "hour"),
            (60, "minute"),
        ]
        for (size, name) in units {
            if seconds >= size {
                let count = seconds / size
                return count == 1 ? "1 \(name)" : "\(count) \(name)s"
            }
        }
        return seconds == 1 ? "1 second" : "\(seconds) seconds"
    }

    private static func kindWord(_ kind: ItemKind?) -> String {
        switch kind {
        case .directory: return "folder"
        case .file: return "file"
        case .symbolicLink: return "symbolic link"
        case .other: return "item"
        case nil: return "missing"
        }
    }
}
