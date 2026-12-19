import Foundation

/// How the duplicate groups are ordered in the list.
public enum DuplicateSortOrder: String, CaseIterable, Identifiable, Sendable {
    case wastedSpace
    case fileSize
    case fileType
    case name
    case copies

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .wastedSpace: return "Wasted space"
        case .fileSize: return "File size"
        case .fileType: return "File type"
        case .name: return "Name"
        case .copies: return "Most copies"
        }
    }

    /// The groups in this order. Ties fall back to the biggest waste, then the group id, so the
    /// order is stable.
    public func sorted(_ groups: [DuplicateGroup]) -> [DuplicateGroup] {
        func wasteTie(_ a: DuplicateGroup, _ b: DuplicateGroup) -> Bool? {
            if a.wastedBytes != b.wastedBytes { return a.wastedBytes > b.wastedBytes }
            if a.id != b.id { return a.id < b.id }
            return nil
        }
        return groups.sorted { a, b in
            switch self {
            case .wastedSpace:
                break
            case .fileSize:
                if a.size != b.size { return a.size > b.size }
            case .fileType:
                let ca = DuplicateFileCategory.of(a), cb = DuplicateFileCategory.of(b)
                if ca != cb { return ca.rawValue < cb.rawValue }
                let ea = DuplicateFileCategory.fileExtension(of: a), eb = DuplicateFileCategory.fileExtension(of: b)
                if ea != eb { return ea < eb }
            case .name:
                let na = a.files.first?.name ?? "", nb = b.files.first?.name ?? ""
                let order = na.localizedStandardCompare(nb)
                if order != .orderedSame { return order == .orderedAscending }
            case .copies:
                if a.files.count != b.files.count { return a.files.count > b.files.count }
            }
            return wasteTie(a, b) ?? false
        }
    }
}

/// The kind of file a duplicate group holds, for sorting and the stats strip.
public enum DuplicateFileCategory: Int, CaseIterable, Identifiable, Sendable {
    case pictures, videos, audio, documents, archives, other

    public var id: Int { rawValue }

    static let pictureExtensions: Set<String> = [
        "jpg", "jpeg", "png", "heic", "heif", "gif", "tif", "tiff", "bmp", "webp", "raw", "dng", "cr2", "cr3",
        "nef", "arw", "orf", "rw2", "raf", "psd", "svg", "ico",
    ]
    static let videoExtensions: Set<String> = [
        "mov", "mp4", "m4v", "avi", "mkv", "hevc", "3gp", "mts", "m2ts", "webm", "wmv", "flv", "mpg", "mpeg",
    ]
    static let audioExtensions: Set<String> = [
        "mp3", "m4a", "aac", "wav", "aiff", "aif", "flac", "ogg", "opus", "wma", "alac", "caf",
    ]
    static let documentExtensions: Set<String> = [
        "pdf", "doc", "docx", "pages", "txt", "rtf", "rtfd", "md", "odt", "xls", "xlsx", "numbers", "csv",
        "ppt", "pptx", "key", "epub",
    ]
    static let archiveExtensions: Set<String> = [
        "zip", "rar", "7z", "tar", "gz", "tgz", "bz2", "xz", "dmg", "pkg", "xip", "iso",
    ]

    public static func of(extension ext: String) -> DuplicateFileCategory {
        let ext = ext.lowercased()
        if pictureExtensions.contains(ext) { return .pictures }
        if videoExtensions.contains(ext) { return .videos }
        if audioExtensions.contains(ext) { return .audio }
        if documentExtensions.contains(ext) { return .documents }
        if archiveExtensions.contains(ext) { return .archives }
        return .other
    }

    public static func of(_ group: DuplicateGroup) -> DuplicateFileCategory {
        of(extension: fileExtension(of: group))
    }

    public static func fileExtension(of group: DuplicateGroup) -> String {
        ((group.files.first?.name ?? "") as NSString).pathExtension.lowercased()
    }

    /// "picture" / "pictures", and so on.
    public func label(count: Int) -> String {
        let singular: String
        let plural: String
        switch self {
        case .pictures: (singular, plural) = ("picture", "pictures")
        case .videos: (singular, plural) = ("video", "videos")
        case .audio: (singular, plural) = ("audio file", "audio files")
        case .documents: (singular, plural) = ("document", "documents")
        case .archives: (singular, plural) = ("archive", "archives")
        case .other: (singular, plural) = ("other file", "other files")
        }
        return count == 1 ? singular : plural
    }
}

/// Duplicates of one kind of file.
public struct DuplicateCategoryStat: Hashable, Sendable, Identifiable {
    public let category: DuplicateFileCategory
    /// Files in these groups, counting every copy.
    public let fileCount: Int
    /// Space freed by keeping one copy of each.
    public let wastedBytes: Int64

    public var id: Int { category.rawValue }

    public init(category: DuplicateFileCategory, fileCount: Int, wastedBytes: Int64) {
        self.category = category
        self.fileCount = fileCount
        self.wastedBytes = wastedBytes
    }

    /// "64 pictures · 64 MB"
    public var summary: String {
        "\(fileCount.formatted()) \(category.label(count: fileCount)) · \(SizeFormatter.string(wastedBytes))"
    }
}

public enum DuplicateStats {
    /// One entry per kind of file found, biggest wasted space first.
    public static func byCategory(_ groups: [DuplicateGroup]) -> [DuplicateCategoryStat] {
        var counts: [DuplicateFileCategory: (files: Int, wasted: Int64)] = [:]
        for group in groups {
            let category = DuplicateFileCategory.of(group)
            var entry = counts[category] ?? (0, 0)
            entry.files += group.files.count
            entry.wasted += group.wastedBytes
            counts[category] = entry
        }
        return counts.map { DuplicateCategoryStat(category: $0.key, fileCount: $0.value.files, wastedBytes: $0.value.wasted) }
            .sorted {
                if $0.wastedBytes != $1.wastedBytes { return $0.wastedBytes > $1.wastedBytes }
                return $0.category.rawValue < $1.category.rawValue
            }
    }

    /// Groups of one kind of file, or all groups when `category` is nil.
    public static func filter(_ groups: [DuplicateGroup], category: DuplicateFileCategory?) -> [DuplicateGroup] {
        guard let category else { return groups }
        return groups.filter { DuplicateFileCategory.of($0) == category }
    }

    /// Groups whose copies are at least `minimumSize` bytes.
    public static func filter(_ groups: [DuplicateGroup], minimumSize: Int64) -> [DuplicateGroup] {
        groups.filter { $0.size >= minimumSize }
    }
}
