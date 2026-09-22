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
    public var url: URL { URL(fileURLWithPath: path) }
    public var name: String { url.lastPathComponent }
}
public enum PhotoSort: String, CaseIterable, Sendable { case filename, captureTime, modified, rating }
/// How far a query reaches. `parent_path` is indexed, so a subtree is a prefix
/// range over it rather than a recursive walk of the filesystem.
public enum PhotoScope: String, CaseIterable, Identifiable, Sendable {
    case folder, subtree, library
    public var id: String { rawValue }
    public var title: String {
        switch self { case .folder: "当前文件夹"; case .subtree: "包含子文件夹"; case .library: "整个资料库" }
    }
}
public struct PhotoQuery: Sendable {
    public var rootID: String?
    /// Nil allows library-wide queries; a value is the directory `scope` applies to.
    public var directory: String?
    public var scope: PhotoScope = .folder
    /// A content category from `PhotoClassifier`, matched against `asset_tags`.
    public var tag: String?
    public var search = ""
    public var minimumRating = 0
    public var flag: Int?
    public var label: Int?
    public var sort: PhotoSort = .filename
    public init() {}
}
public struct PhotoPage: Sendable { public var assets: [Asset]; public var total: Int }
/// How many photos in the current scope carry a category. The name is the id:
/// categories come from one fixed list, so there is nothing else to key them by.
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
}
public enum LibraryError: LocalizedError {
    case database(String), inaccessible(String), image(String)
    public var errorDescription: String? {
        switch self { case .database(let s), .inaccessible(let s), .image(let s): return s }
    }
}
