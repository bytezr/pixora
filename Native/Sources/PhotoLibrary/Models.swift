import Foundation

public struct FolderRoot: Codable, Identifiable, Sendable {
    public var id: String
    public var path: String
    public var bookmark: Data
    public var name: String { URL(fileURLWithPath: path).lastPathComponent }
}
public struct PhotoMetadata: Codable, Sendable {
    public var width = 0
    public var height = 0
    public var orientation = 1
    public var camera = ""
    public var lens = ""
    public var captureTime = ""
    public var iso = ""
    public var aperture = ""
    public var shutter = ""
    public var focalLength = ""
    public var colorSpace = ""
    public var bitDepth = 0
    public var latitude: Double?
    public var longitude: Double?
}
public struct Asset: Codable, Identifiable, Sendable {
    public var id: String
    public var rootID: String
    public var identity: String
    public var path: String
    public var relativePath: String
    public var size: Int64
    public var modified: Double
    public var created: Double
    public var metadata: PhotoMetadata
    public var rating = 0
    public var flag = 0
    public var label = 0
    public var favorite = false
    public var missing = false
    /// Presentation-only revision; the repository never stores an edited bitmap.
    public var editVersion: String?
    public var editIssue: String?
    public var previewKey: String { "\(id):\(modified):\(size):\(editVersion ?? "original")" }
    public var url: URL { URL(fileURLWithPath: path) }
    public var name: String { url.lastPathComponent }
}
public enum PhotoSort: String, CaseIterable, Codable, Sendable { case filename, captureTime, modified, rating }
/// How far a query reaches. `parent_path` is indexed, so a subtree is a prefix
/// range over it rather than a recursive walk of the filesystem.
public enum PhotoScope: String, CaseIterable, Identifiable, Codable, Sendable {
    case folder, subtree, library
    public var id: String { rawValue }
    public var title: String {
        switch self { case .folder: "当前文件夹"; case .subtree: "包含子文件夹"; case .library: "整个资料库" }
    }
}
public enum PhotoAvailability: String, CaseIterable, Identifiable, Sendable {
    case all, available, missing
    public var id: String { rawValue }
    public var title: String {
        switch self { case .all: "全部"; case .available: "可用照片"; case .missing: "丢失文件" }
    }
}
public enum ExposureFilter: String, CaseIterable, Identifiable, Sendable {
    case all, overexposed, underexposed, normal, unanalyzed
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .all: "全部"
        case .overexposed: "疑似过曝"
        case .underexposed: "疑似欠曝"
        case .normal: "正常"
        case .unanalyzed: "未分析"
        }
    }
}
public enum PhotoFormat: String, CaseIterable, Identifiable, Sendable {
    case jpeg, png, heif, tiff, webp, raw
    public var id: String { rawValue }
    public var title: String { switch self { case .jpeg: "JPEG"; case .png: "PNG"; case .heif: "HEIC / HEIF"; case .tiff: "TIFF"; case .webp: "WebP"; case .raw: "RAW" } }
    var extensions: [String] {
        switch self {
        case .jpeg: ["jpg","jpeg"]; case .png: ["png"]; case .heif: ["heic","heif"]
        case .tiff: ["tif","tiff"]; case .webp: ["webp"]
        case .raw: ["dng","arw","cr2","cr3","nef","orf","rw2"]
        }
    }
}
public struct PhotoQuery: Sendable, Equatable {
    public var rootID: String?
    /// Nil allows library-wide queries; a value is the directory `scope` applies to.
    public var directory: String?
    public var scope: PhotoScope = .folder
    /// A manual keyword or automatic category, matched against either source.
    public var tag: String?
    public var search = ""
    public var minimumRating = 0
    public var flag: Int?
    public var label: Int?
    public var sort: PhotoSort = .filename
    public var availability: PhotoAvailability = .all
    public var exposure: ExposureFilter = .all
    public var camera = ""
    public var lens = ""
    public var format: PhotoFormat?
    /// Inclusive local capture dates, in canonical YYYY-MM-DD form (EXIF has no required timezone).
    public var captureDateFrom: String?
    public var captureDateThrough: String?
    private static func dateFormatter() -> DateFormatter {
        let formatter = DateFormatter(); formatter.locale = Locale(identifier:"en_US_POSIX")
        formatter.calendar = Calendar(identifier:.gregorian); formatter.dateFormat = "yyyy-MM-dd"; formatter.isLenient = false
        return formatter
    }
    public static func captureDate(_ date: Date) -> String { dateFormatter().string(from:date) }
    public static func date(from value: String) -> Date? {
        let formatter = dateFormatter()
        guard let date = formatter.date(from:value), formatter.string(from:date) == value else { return nil }
        return date
    }
    public var validDateRange: Bool {
        if let value = captureDateFrom, Self.date(from:value) == nil { return false }
        if let value = captureDateThrough, Self.date(from:value) == nil { return false }
        if let from = captureDateFrom, let through = captureDateThrough, from > through { return false }
        return true
    }
    public init() {}
}
public struct PhotoPage: Codable, Sendable { public var assets: [Asset]; public var total: Int }
/// How many distinct photos in the current scope carry this name.
public struct TagCount: Identifiable, Sendable, Equatable {
    public var name: String
    public var count: Int
    public var id: String { name }
    public init(name: String,count: Int) { self.name = name; self.count = count }
}
public struct ScanProgress: Sendable {
    public var discovered: Int
    public var indexed: Int
    public var failed: Int
    public var complete: Bool
    public var reused: Int = 0
}
public struct ScanIssue: Identifiable, Sendable, Equatable {
    public enum Kind: Sendable, Equatable { case file, directory }
    public let rootID: String
    public let path: String
    public let reason: String
    public let kind: Kind
    public var id: String { rootID + ":" + path }
}
public struct ScanReport: Sendable, Identifiable {
    public let id = UUID()
    public var issues: [ScanIssue] = []
    public var failed = 0
    public var reused = 0
    public var resolvedIssueIDs: Set<String> = []
    public init() {}
    mutating func record(rootID: String, path: String, error: Error, kind: ScanIssue.Kind = .file) {
        failed += 1
        if issues.count < 1000 { issues.append(ScanIssue(rootID:rootID,path:path,reason:error.localizedDescription,kind:kind)) }
    }
}
public enum LibraryError: LocalizedError {
    case database(String), inaccessible(String), image(String)
    public var errorDescription: String? {
        switch self { case .database(let s), .inaccessible(let s), .image(let s): return s }
    }
}
