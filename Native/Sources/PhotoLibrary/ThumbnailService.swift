import Foundation
import ImageIO
import AppKit
import CoreImage
import UniformTypeIdentifiers

public protocol PhotoPreviewProvider: Sendable {
    func image(for asset: Asset, pixels: Int) async throws -> CGImage
}
/// Decoding runs off the actor, at most `decodeLimit` at a time. Serialized, a
/// screenful of cells queued behind one another for over a second (a 33 MP JPEG
/// takes ~110 ms); unbounded, a fast scroll would hold dozens of decodes in memory
/// at once. Throughput kept scaling up to 8 decodes on a 10-core machine, so the
/// default leaves two cores for the UI. Callers cancel obsolete cell requests, and
/// a cancelled request leaves the queue before it decodes. An `urgent` request —
/// the photo someone just opened — queues ahead of the grid: behind a folder of
/// 33 MP JPEGs still filling in, the viewer waited 1.5 s on a black screen.
public actor ThumbnailService: PhotoPreviewProvider {
    /// NSCache is thread-safe, which is what lets `cachedImage` answer without
    /// the actor hop — so a view can draw its first frame with the photo.
    private final class MemoryCache: @unchecked Sendable { let storage = NSCache<NSString, NSImage>() }
    private nonisolated let memory = MemoryCache()
    private var cache: NSCache<NSString, NSImage> { memory.storage }
    private let directory: URL
    private let diskBudget: Int = 2 * 1024 * 1024 * 1024
    private let decodeLimit: Int
    private var decoding = 0
    private var waiters: [(id: UUID, urgent: Bool, continuation: CheckedContinuation<Void, Error>)] = []
    private var writes = 0
    private var generation: UInt64 = 0
    /// Diagnostics for render scheduling; a running request may be invalidated
    /// while decoding, whereas queued requests can be discarded before decoding.
    public var workload: (running: Int, queued: Int) { (decoding,waiters.count) }
    public init(directory: URL, decodeLimit: Int = max(2,ProcessInfo.processInfo.activeProcessorCount - 2)) throws {
        self.directory = directory
        self.decodeLimit = max(1,decodeLimit)
        try FileManager.default.createDirectory(at: directory,withIntermediateDirectories:true)
        // A 4096 px preview is 33–45 MB; this holds the one on screen and the
        // neighbours prefetched either side of it, next to the grid's thumbnails.
        memory.storage.totalCostLimit = 320 * 1024 * 1024
        try Self.trim(directory: directory, budget: diskBudget)
    }
    public func image(for asset: Asset, pixels: Int) async throws -> CGImage {
        try await image(for:asset,pixels:pixels,urgent:false)
    }
    public func image(for asset: Asset, pixels: Int, urgent: Bool) async throws -> CGImage {
        try Task.checkCancellation()
        let pixels = PreviewCacheKey.pixels(pixels)
        let key = Self.key(asset,pixels:pixels)
        if let hit = cache.object(forKey:key as NSString)?.cgImage(forProposedRect:nil,context:nil,hints:nil) { return hit }
        let requestedGeneration = generation
        try await acquire(urgent:urgent)
        defer { release() }
        try Task.checkCancellation()
        guard generation == requestedGeneration else { throw CancellationError() }
        let disk = directory.appendingPathComponent(key).appendingPathExtension("jpg")
        let (image,temporary) = try await Self.render(asset,pixels:pixels,disk:disk,directory:directory)
        defer { if let temporary { try? FileManager.default.removeItem(at:temporary) } }
        try Task.checkCancellation()
        guard generation == requestedGeneration else { throw CancellationError() }
        // Publishing is actor-isolated. Clear/evict cannot race a stale worker's
        // rename; workers only stage temporary files, never write the final key.
        if let temporary { try? FileManager.default.moveItem(at:temporary,to:disk) }
        store(image,key:key)
        if temporary != nil { writes += 1; if writes % 100 == 0 { try? Self.trim(directory:directory,budget:diskBudget) } }
        return image
    }
    /// Nonisolated, so decodes overlap. Only the actor may publish the staged JPEG.
    private nonisolated static func render(_ asset: Asset,pixels: Int,disk: URL,directory: URL) async throws -> (CGImage,URL?) {
        // Decode the cached JPEG now rather than lazily at first draw on the main thread.
        if let source = CGImageSourceCreateWithURL(disk as CFURL,nil),
           let image = CGImageSourceCreateImageAtIndex(source,0,[kCGImageSourceShouldCacheImmediately:true] as CFDictionary) {
            return (image,nil)
        }
        guard !asset.missing, let source = CGImageSourceCreateWithURL(asset.url as CFURL,[kCGImageSourceShouldCache:false] as CFDictionary) else { throw LibraryError.image("原文件不可访问") }
        var options: [CFString:Any] = [kCGImageSourceThumbnailMaxPixelSize:pixels,kCGImageSourceCreateThumbnailWithTransform:true,kCGImageSourceShouldCacheImmediately:true,kCGImageSourceCreateThumbnailFromImageIfAbsent:false]
        // First ask for the embedded preview. ImageIO keeps its ICC color space.
        var image = CGImageSourceCreateThumbnailAtIndex(source,0,options as CFDictionary)
        let raw = rawExtensions.contains(asset.url.pathExtension.lowercased())
        if image == nil || (!raw && max(image!.width,image!.height) < min(pixels,max(asset.metadata.width,asset.metadata.height))) {
            guard !raw else { throw LibraryError.image("此 RAW 没有可用内嵌预览；完整 RAW 解码暂未用于浏览") }
            options[kCGImageSourceCreateThumbnailFromImageAlways] = true
            image = CGImageSourceCreateThumbnailAtIndex(source,0,options as CFDictionary)
        }
        guard var image else { throw LibraryError.image("无法生成预览") }
        // The embedded preview is 1616 px on the Sony bodies tried, which looks soft
        // at gallery size, so a larger request decodes the RAW itself.
        if raw, pixels > embeddedPreviewLimit, pixels > max(image.width,image.height), let decoded = decodeRAW(asset.url,pixels:pixels,above:max(image.width,image.height)) {
            try Task.checkCancellation()
            image = decoded
        }
        try Task.checkCancellation()
        let temporary = directory.appendingPathComponent(UUID().uuidString).appendingPathExtension("tmp")
        if let destination = CGImageDestinationCreateWithURL(temporary as CFURL,UTType.jpeg.identifier as CFString,1,nil) {
            CGImageDestinationAddImage(destination,image,[kCGImageDestinationLossyCompressionQuality:0.9] as CFDictionary)
            if CGImageDestinationFinalize(destination) { return (image,temporary) }
        }
        try? FileManager.default.removeItem(at:temporary)
        return (image,nil)
    }
    private static let rawContext = CIContext(options:[.workingColorSpace:CGColorSpace(name:CGColorSpace.extendedLinearSRGB)!,.cacheIntermediates:false])
    /// Apple's default rendering rather than the CLI's neutral one: a browsing
    /// preview should look like the camera's JPEG it replaces, not like a flat
    /// starting point for grading. Nil when the RAW is no larger than `above`, or
    /// when decoding fails, so the caller keeps the embedded preview.
    static func decodeRAW(_ url: URL,pixels: Int,above: Int) -> CGImage? {
        guard let raw = CIRAWFilter(imageURL:url) else { return nil }
        let native = max(raw.nativeSize.width,raw.nativeSize.height)
        guard native > CGFloat(above) else { return nil }
        raw.scaleFactor = Float(min(1,CGFloat(pixels) / native))
        guard let output = raw.outputImage,
              let decoded = rawContext.createCGImage(output,from:output.extent,format:.RGBA8,colorSpace:CGColorSpace(name:CGColorSpace.displayP3)!) else { return nil }
        return trimBlackEdges(decoded)
    }
    /// Apple's decoder leaves a black band (about 20 px right, 14 px bottom at
    /// 3504 px) on some Sony ILCE-7M4 files and not others, so it is measured per
    /// image: an edge is trimmed only while every sampled pixel on it is black,
    /// the band found is capped at 2% of that side, and its fringe goes with it.
    public static func trimBlackEdges(_ image: CGImage) -> CGImage {
        let width = image.width,height = image.height
        guard width > 2,height > 2,let space = CGColorSpace(name:CGColorSpace.sRGB),
              let context = CGContext(data:nil,width:width,height:height,bitsPerComponent:8,bytesPerRow:width * 4,space:space,bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue),
              let pixels = context.data?.assumingMemoryBound(to:UInt8.self) else { return image }
        context.draw(image,in:CGRect(x:0,y:0,width:width,height:height))
        // Rows here run top to bottom: CGContext memory starts at the image's top row.
        func black(_ x: Int,_ y: Int) -> Bool { let p = (y * width + x) * 4; return Int(pixels[p]) + Int(pixels[p+1]) + Int(pixels[p+2]) < 12 }
        func column(_ x: Int) -> Bool { stride(from:0,to:height,by:3).allSatisfy { black(x,$0) } }
        func row(_ y: Int) -> Bool { stride(from:0,to:width,by:3).allSatisfy { black($0,y) } }
        let maxX = width / 50,maxY = height / 50
        var left = 0,right = 0,top = 0,bottom = 0
        while left < maxX && column(left) { left += 1 }
        while right < maxX && column(width - 1 - right) { right += 1 }
        while top < maxY && row(top) { top += 1 }
        while bottom < maxY && row(height - 1 - bottom) { bottom += 1 }
        guard left + right + top + bottom > 0 else { return image }
        // Next to the band the demosaic leaves a colour fringe (green, ~5 px beside
        // a 20 px band) that is not black, so a third of the band goes with it.
        func fringe(_ band: Int) -> Int { band == 0 ? 0 : band + (band + 2) / 3 }
        left = fringe(left); right = fringe(right); top = fringe(top); bottom = fringe(bottom)
        return image.cropping(to:CGRect(x:left,y:top,width:width - left - right,height:height - top - bottom)) ?? image
    }
    /// Requests up to this size are served by a RAW's embedded preview; only a
    /// larger one decodes the sensor data.
    public static let embeddedPreviewLimit = 2048
    public static let rawExtensions: Set<String> = ["dng","arw","cr2","cr3","nef","orf","rw2"]
    /// The sizes to put up in turn while the large preview decodes, smallest first:
    /// the grid's thumbnail, then for a RAW its embedded preview (~16 ms), so what
    /// is on screen is never much softer than what replaces it.
    public nonisolated static func previewStages(for asset: Asset,final: Int = 4096) -> [Int] {
        rawExtensions.contains(asset.url.pathExtension.lowercased()) ? [512,embeddedPreviewLimit,final] : [512,final]
    }
    /// The memory cache only, synchronously; nil means ask `image(for:)`.
    public nonisolated func cachedImage(for asset: Asset, pixels: Int) -> CGImage? {
        memory.storage.object(forKey:Self.key(asset,pixels:PreviewCacheKey.pixels(pixels)) as NSString)?.cgImage(forProposedRect:nil,context:nil,hints:nil)
    }
    /// Every size the app asks for, so a deleted photo's images can be found again.
    public static let requestedSizes = [512,embeddedPreviewLimit,4096]
    /// Drops a photo's images from memory and disk, for a file that has left the
    /// library: its cache files would otherwise sit there until the size budget
    /// happened to trim them.
    public func evict(_ asset: Asset,sizes: [Int] = ThumbnailService.requestedSizes) {
        generation &+= 1
        for pixels in sizes {
            let key = Self.key(asset,pixels:PreviewCacheKey.pixels(pixels))
            cache.removeObject(forKey:key as NSString)
            try? FileManager.default.removeItem(at:directory.appendingPathComponent(key).appendingPathExtension("jpg"))
        }
    }
    /// In-flight requests from before this clear cannot repopulate either cache.
    public func clear() throws {
        generation &+= 1
        cache.removeAllObjects()
        for url in try FileManager.default.contentsOfDirectory(at:directory,includingPropertiesForKeys:nil) {
            try FileManager.default.removeItem(at:url)
        }
    }
    private static func key(_ asset: Asset,pixels: Int) -> String {
        PreviewCacheKey(asset:asset,pixels:pixels,renderer:.original,outputSpace:.source).digest
    }
    private func acquire(urgent: Bool) async throws {
        if decoding < decodeLimit { decoding += 1; return }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                // Cancelled before it could queue: the handler's hop may already have run.
                if Task.isCancelled { continuation.resume(throwing:CancellationError()); return }
                // Urgent requests keep their own order, ahead of every ordinary one.
                let index = urgent ? (waiters.firstIndex { !$0.urgent } ?? waiters.endIndex) : waiters.endIndex
                waiters.insert((id,urgent,continuation),at:index)
            }
        } onCancel: {
            Task { await self.dropWaiter(id) }
        }
    }
    /// A freed slot passes straight to the next waiter, so `decoding` is unchanged.
    private func release() {
        if waiters.isEmpty { decoding -= 1 } else { waiters.removeFirst().continuation.resume() }
    }
    private func dropWaiter(_ id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        waiters.remove(at:index).continuation.resume(throwing:CancellationError())
    }
    private func store(_ image: CGImage,key: String) { cache.setObject(NSImage(cgImage:image,size:.zero),forKey:key as NSString,cost:image.bytesPerRow * image.height) }
    private static func trim(directory: URL,budget: Int) throws {
        let files = try FileManager.default.contentsOfDirectory(at:directory,includingPropertiesForKeys:[.fileSizeKey,.contentModificationDateKey]).compactMap { url -> (URL,Int,Date)? in
            guard let v = try? url.resourceValues(forKeys:[.fileSizeKey,.contentModificationDateKey]) else { return nil }
            return (url,v.fileSize ?? 0,v.contentModificationDate ?? .distantPast)
        }.sorted { $0.2 < $1.2 }
        var size = files.reduce(0) { $0 + $1.1 }
        for file in files where size > budget { try FileManager.default.removeItem(at:file.0); size -= file.1 }
    }
}
