import Foundation

public struct BrowserFolder: Identifiable, Hashable, Sendable {
    public let rootID: String
    public let path: String
    public var id: String { "folder:" + rootID + ":" + path }
    public var url: URL { URL(fileURLWithPath:path,isDirectory:true) }
    public var name: String { url.lastPathComponent }
    public init(rootID: String,path: String) { self.rootID = rootID; self.path = path }
}

/// Enumerates one level on demand. No eager recursive tree traversal or symlink cycles.
public actor DirectoryBrowser {
    public init() {}
    public func children(of folder: BrowserFolder) throws -> [BrowserFolder] {
        let keys: Set<URLResourceKey> = [.isDirectoryKey,.isPackageKey,.isSymbolicLinkKey]
        return try FileManager.default.contentsOfDirectory(at:folder.url,includingPropertiesForKeys:Array(keys),options:.skipsHiddenFiles)
            .filter { url in
                let values = try url.resourceValues(forKeys:keys)
                return values.isDirectory == true && values.isPackage != true && values.isSymbolicLink != true
            }.map { BrowserFolder(rootID:folder.rootID,path:$0.path) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
