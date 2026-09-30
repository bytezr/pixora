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
    public init(repository: PhotoRepository) { self.repository = repository }
    public func scan(_ root: FolderRoot, progress: @Sendable (ScanProgress) async -> Void) async throws {
        let access = try FolderAccess(root: root)
        var current = root; current.path = access.url.path
        if let bookmark = access.refreshedBookmark { current.bookmark = bookmark }
        try await repository.updateRoot(current)
        let token = UUID().uuidString
        let keys: [URLResourceKey] = [.isRegularFileKey,.fileResourceIdentifierKey,.volumeUUIDStringKey,.fileSizeKey,.contentModificationDateKey,.creationDateKey]
        var traversalError: Error?
        guard let enumerator = FileManager.default.enumerator(at: access.url, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles,.skipsPackageDescendants], errorHandler: { _, error in traversalError = error; return false }) else {
            throw LibraryError.inaccessible("无法读取目录 \(access.url.path)")
        }
        var batch: [Asset] = []; var discovered = 0; var indexed = 0; var failed = 0
        while let url = enumerator.nextObject() as? URL {
            try Task.checkCancellation()
            guard Self.extensions.contains(url.pathExtension.lowercased()) else { continue }
            discovered += 1
            do {
                let asset = try Self.read(url, root: current)
                batch.append(asset)
            } catch { failed += 1 }
            if batch.count >= 64 {
                try await repository.ingest(batch,token:token); indexed += batch.count; batch.removeAll(keepingCapacity:true)
                await progress(ScanProgress(discovered:discovered,indexed:indexed,failed:failed,complete:false))
            }
        }
        try Task.checkCancellation()
        if let traversalError { throw traversalError }
        if !batch.isEmpty { try await repository.ingest(batch,token:token); indexed += batch.count }
        // A metadata failure must not convert a still-existing old asset into a missing file.
        if failed == 0 { try await repository.finishScan(rootID: root.id, token: token) }
        await progress(ScanProgress(discovered:discovered,indexed:indexed,failed:failed,complete:true))
        withExtendedLifetime(access) {}
    }
    public static func read(_ url: URL, root: FolderRoot) throws -> Asset {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey,.fileResourceIdentifierKey,.volumeUUIDStringKey,.fileSizeKey,.contentModificationDateKey,.creationDateKey])
        guard values.isRegularFile == true else { throw LibraryError.inaccessible("不是普通文件") }
        // Archive opaque resource identity rather than its unstable display description.
        guard let resource = values.fileResourceIdentifier, let volume = values.volumeUUIDString else {
            throw LibraryError.inaccessible("此卷未提供稳定文件身份")
        }
        let identity = volume + ":" + (try NSKeyedArchiver.archivedData(withRootObject: resource, requiringSecureCoding: false)).base64EncodedString()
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
        return Asset(id: UUID().uuidString,rootID:root.id,identity:identity,path:url.path,relativePath:String(url.path.dropFirst(root.path.count + 1)),size:Int64(values.fileSize ?? 0),modified:values.contentModificationDate?.timeIntervalSince1970 ?? 0,created:values.creationDate?.timeIntervalSince1970 ?? 0,metadata:metadata)
    }
}
