import Foundation
import ImageIO

public final class FolderAccess: @unchecked Sendable {
    public let url: URL
    public let refreshedBookmark: Data?
    private let scoped: Bool
    public init(root: FolderRoot) throws {
        var stale = false
        url = try URL(resolvingBookmarkData: root.bookmark, options: [.withSecurityScope, .withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale)
        scoped = url.startAccessingSecurityScopedResource()
        refreshedBookmark = stale ? try url.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil) : nil
        guard FileManager.default.isReadableFile(atPath: url.path) else { if scoped { url.stopAccessingSecurityScopedResource() }; throw LibraryError.inaccessible("无法访问 \(root.name)，请重新授权目录") }
    }
    deinit { if scoped { url.stopAccessingSecurityScopedResource() } }
}

/// Runs on its own executor. A failed/cancelled traversal never marks unseen files missing.
public actor PhotoIndexer {
    public static let extensions: Set<String> = ["jpg","jpeg","png","webp","heic","heif","tif","tiff","dng","arw","cr2","cr3","nef","orf","rw2"]
    private let repository: PhotoRepository
    public private(set) var lastReport = ScanReport()
    public init(repository: PhotoRepository) { self.repository = repository }
    public func scan(_ root: FolderRoot, rereadMetadata: Bool = false, progress: @Sendable (ScanProgress) async -> Void) async throws {
        lastReport = ScanReport()
        let access: FolderAccess
        do { access = try FolderAccess(root:root) }
        catch { lastReport.record(rootID:root.id,path:root.path,error:error,kind:.directory); throw error }
        var current = root; current.path = access.url.path
        if let bookmark = access.refreshedBookmark { current.bookmark = bookmark }
        try await repository.updateRoot(current)
        let token = UUID().uuidString
        let keys: [URLResourceKey] = [.isRegularFileKey,.fileResourceIdentifierKey,.volumeUUIDStringKey,.fileSizeKey,.contentModificationDateKey,.creationDateKey]
        var traversalError: (URL,Error)?
        guard let enumerator = FileManager.default.enumerator(at: access.url, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles,.skipsPackageDescendants], errorHandler: { url, error in traversalError = (url,error); return false }) else {
            lastReport.record(rootID:root.id,path:access.url.path,error:LibraryError.inaccessible("无法读取目录"),kind:.directory)
            throw LibraryError.inaccessible("无法读取目录 \(access.url.path)")
        }
        var batch: [Asset] = []; var discovered = 0; var indexed = 0; var failed = 0
        while let url = enumerator.nextObject() as? URL {
            try Task.checkCancellation()
            guard Self.extensions.contains(url.pathExtension.lowercased()) else { continue }
            discovered += 1
            do {
                let facts = try Self.facts(url)
                let asset: Asset
                if !rereadMetadata, let cached = try await repository.asset(identity:facts.identity),
                   cached.rootID == current.id, cached.path == url.path,
                   cached.modified == facts.modified, cached.size == facts.size, cached.created == facts.created {
                    asset = cached; lastReport.reused += 1
                } else { asset = try Self.read(url,root:current,facts:facts) }
                batch.append(asset)
            } catch { failed += 1; lastReport.record(rootID:root.id,path:url.path,error:error) }
            if discovered % 64 == 0 {
                if !batch.isEmpty { try await repository.ingest(batch,token:token); indexed += batch.count; batch.removeAll(keepingCapacity:true) }
                await progress(ScanProgress(discovered:discovered,indexed:indexed,failed:failed,complete:false,reused:lastReport.reused))
            }
        }
        try Task.checkCancellation()
        if let (url,error) = traversalError { lastReport.record(rootID:root.id,path:url.path,error:error,kind:.directory); throw error }
        if !batch.isEmpty { try await repository.ingest(batch,token:token); indexed += batch.count }
        // A metadata failure must not convert a still-existing old asset into a missing file.
        if failed == 0 { try await repository.finishScan(rootID: root.id, token: token) }
        await progress(ScanProgress(discovered:discovered,indexed:indexed,failed:failed,complete:true,reused:lastReport.reused))
        withExtendedLifetime(access) {}
    }
    /// Retry only listed files. A partial pass never marks unrelated records missing.
    public func retry(_ issues: [ScanIssue], roots: [FolderRoot], progress: @Sendable (ScanProgress) async -> Void) async throws {
        lastReport = ScanReport()
        var scopes: [String:FolderAccess] = [:]
        var indexed = 0, discovered = 0
        for issue in issues where issue.kind == .file {
            try Task.checkCancellation(); discovered += 1
            do {
                guard var root = roots.first(where:{ $0.id == issue.rootID }) else { throw LibraryError.inaccessible("照片目录已移除") }
                let scope: FolderAccess
                if let existing = scopes[root.id] { scope = existing }
                else { scope = try FolderAccess(root:root); scopes[root.id] = scope }
                root.path = scope.url.path
                let url = URL(fileURLWithPath:issue.path)
                let normalizedRoot = scope.url.resolvingSymlinksInPath().standardizedFileURL.path
                guard url.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(normalizedRoot + "/") else { throw LibraryError.inaccessible("文件位置已变化，请重新扫描目录") }
                let asset = try Self.read(url,root:root)
                try await repository.ingest([asset],token:"retry-\(UUID())"); indexed += 1
                lastReport.resolvedIssueIDs.insert(issue.id)
            } catch { lastReport.record(rootID:issue.rootID,path:issue.path,error:error) }
            if discovered % 64 == 0 { await progress(ScanProgress(discovered:discovered,indexed:indexed,failed:lastReport.failed,complete:false)) }
        }
        await progress(ScanProgress(discovered:discovered,indexed:indexed,failed:lastReport.failed,complete:true))
        withExtendedLifetime(scopes) {}
    }
    private struct FileFacts {
        let identity: String
        let size: Int64
        let modified: Double
        let created: Double
    }
    private static func facts(_ url: URL) throws -> FileFacts {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey,.fileResourceIdentifierKey,.volumeUUIDStringKey,.fileSizeKey,.contentModificationDateKey,.creationDateKey])
        guard values.isRegularFile == true else { throw LibraryError.inaccessible("不是普通文件") }
        guard let resource = values.fileResourceIdentifier, let volume = values.volumeUUIDString else { throw LibraryError.inaccessible("此卷未提供稳定文件身份") }
        let identity = volume + ":" + (try NSKeyedArchiver.archivedData(withRootObject:resource,requiringSecureCoding:false)).base64EncodedString()
        return FileFacts(identity:identity,size:Int64(values.fileSize ?? 0),modified:values.contentModificationDate?.timeIntervalSince1970 ?? 0,created:values.creationDate?.timeIntervalSince1970 ?? 0)
    }
    public static func validate(_ asset: Asset, at url: URL? = nil) throws {
        let current = try facts(url ?? asset.url)
        guard current.identity == asset.identity, current.modified == asset.modified, current.size == asset.size else {
            throw LibraryError.inaccessible("照片文件已变化，请重新扫描后再操作：\(asset.name)")
        }
    }
    public static func read(_ url: URL, root: FolderRoot) throws -> Asset {
        try read(url,root:root,facts:facts(url))
    }
    private static func read(_ url: URL, root: FolderRoot, facts: FileFacts) throws -> Asset {
        guard let source = CGImageSourceCreateWithURL(url as CFURL,[kCGImageSourceShouldCache:false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [String:Any] else { throw LibraryError.image("无法读取图片信息") }
        let exif = properties[kCGImagePropertyExifDictionary as String] as? [String:Any] ?? [:]
        let tiff = properties[kCGImagePropertyTIFFDictionary as String] as? [String:Any] ?? [:]
        let gps = properties[kCGImagePropertyGPSDictionary as String] as? [String:Any] ?? [:]
        func text(_ dict: [String:Any], _ key: CFString) -> String { dict[key as String].map { String(describing:$0) } ?? "" }
        var metadata = PhotoMetadata()
        metadata.width = properties[kCGImagePropertyPixelWidth as String] as? Int ?? 0
        metadata.height = properties[kCGImagePropertyPixelHeight as String] as? Int ?? 0
        metadata.orientation = properties[kCGImagePropertyOrientation as String] as? Int ?? 1
        metadata.camera = [text(tiff,kCGImagePropertyTIFFMake),text(tiff,kCGImagePropertyTIFFModel)].filter { !$0.isEmpty }.joined(separator:" ")
        metadata.lens = text(exif,kCGImagePropertyExifLensModel)
        metadata.captureTime = text(exif,kCGImagePropertyExifDateTimeOriginal)
        metadata.iso = (exif[kCGImagePropertyExifISOSpeedRatings as String] as? [NSNumber])?.first?.stringValue ?? ""
        metadata.aperture = text(exif,kCGImagePropertyExifFNumber)
        metadata.shutter = text(exif,kCGImagePropertyExifExposureTime)
        metadata.focalLength = text(exif,kCGImagePropertyExifFocalLength)
        metadata.colorSpace = text(properties,kCGImagePropertyProfileName)
        metadata.bitDepth = properties[kCGImagePropertyDepth as String] as? Int ?? 0
        if let lat = gps[kCGImagePropertyGPSLatitude as String] as? Double { metadata.latitude = text(gps,kCGImagePropertyGPSLatitudeRef) == "S" ? -lat : lat }
        if let lon = gps[kCGImagePropertyGPSLongitude as String] as? Double { metadata.longitude = text(gps,kCGImagePropertyGPSLongitudeRef) == "W" ? -lon : lon }
        let normalizedPath = url.resolvingSymlinksInPath().standardizedFileURL.path
        let normalizedRoot = URL(fileURLWithPath:root.path).resolvingSymlinksInPath().standardizedFileURL.path
        return Asset(id: UUID().uuidString,rootID:root.id,identity:facts.identity,path:url.path,relativePath:String(normalizedPath.dropFirst(normalizedRoot.count + 1)),size:facts.size,modified:facts.modified,created:facts.created,metadata:metadata)
    }
}
