import Foundation
import ImageIO
import AppKit
import CryptoKit
import UniformTypeIdentifiers

public protocol PhotoPreviewProvider: Sendable {
    func image(for asset: Asset, pixels: Int) async throws -> CGImage
}
/// Decoding runs off the actor, at most `decodeLimit` at a time. Serialized, a
/// screenful of cells queued behind one another for over a second (a 33 MP JPEG
/// takes ~110 ms); unbounded, a fast scroll would hold dozens of decodes in memory
/// at once. Throughput kept scaling up to 8 decodes on a 10-core machine, so the
/// default leaves two cores for the UI. Callers cancel obsolete cell requests, and
/// a cancelled request leaves the queue before it decodes.
public actor ThumbnailService: PhotoPreviewProvider {
    private let cache = NSCache<NSString, NSImage>()
    private let directory: URL
    private let diskBudget: Int = 2 * 1024 * 1024 * 1024
    private let decodeLimit: Int
    private var decoding = 0
    private var waiters: [(id: UUID, continuation: CheckedContinuation<Void, Error>)] = []
    private var writes = 0
    public init(directory: URL, decodeLimit: Int = max(2,ProcessInfo.processInfo.activeProcessorCount - 2)) throws {
        self.directory = directory
        self.decodeLimit = max(1,decodeLimit)
        try FileManager.default.createDirectory(at: directory,withIntermediateDirectories:true)
        cache.totalCostLimit = 192 * 1024 * 1024
        try Self.trim(directory: directory, budget: diskBudget)
    }
    public func image(for asset: Asset, pixels: Int) async throws -> CGImage {
        try Task.checkCancellation()
        let pixels = max(64,min(pixels,8192))
        let stamp = "v2:\(asset.id):\(asset.modified):\(asset.size):\(pixels)"
        let key = SHA256.hash(data:Data(stamp.utf8)).map { String(format:"%02x",$0) }.joined()
        if let hit = cache.object(forKey:key as NSString)?.cgImage(forProposedRect:nil,context:nil,hints:nil) { return hit }
        try await acquire()
        defer { release() }
        try Task.checkCancellation()
        let disk = directory.appendingPathComponent(key).appendingPathExtension("jpg")
        let (image,wrote) = try await Self.render(asset,pixels:pixels,disk:disk,directory:directory)
        store(image,key:key)
        if wrote { writes += 1; if writes % 100 == 0 { try? Self.trim(directory:directory,budget:diskBudget) } }
        return image
    }
    /// Nonisolated, so decodes in different slots overlap. Returns whether it wrote a new cache file.
    private nonisolated static func render(_ asset: Asset,pixels: Int,disk: URL,directory: URL) async throws -> (CGImage,Bool) {
        // Decode the cached JPEG now rather than lazily at first draw on the main thread.
        if let source = CGImageSourceCreateWithURL(disk as CFURL,nil),
           let image = CGImageSourceCreateImageAtIndex(source,0,[kCGImageSourceShouldCacheImmediately:true] as CFDictionary) {
            return (image,false)
        }
        guard !asset.missing, let source = CGImageSourceCreateWithURL(asset.url as CFURL,[kCGImageSourceShouldCache:false] as CFDictionary) else { throw LibraryError.image("原文件不可访问") }
        var options: [CFString:Any] = [kCGImageSourceThumbnailMaxPixelSize:pixels,kCGImageSourceCreateThumbnailWithTransform:true,kCGImageSourceShouldCacheImmediately:true,kCGImageSourceCreateThumbnailFromImageIfAbsent:false]
        // First ask for the embedded preview. ImageIO keeps its ICC color space.
        var image = CGImageSourceCreateThumbnailAtIndex(source,0,options as CFDictionary)
        let raw = ["dng","arw","cr2","cr3","nef","orf","rw2"].contains(asset.url.pathExtension.lowercased())
        if image == nil || (!raw && max(image!.width,image!.height) < min(pixels,max(asset.metadata.width,asset.metadata.height))) {
            guard !raw else { throw LibraryError.image("此 RAW 没有可用内嵌预览；完整 RAW 解码暂未用于浏览") }
            options[kCGImageSourceCreateThumbnailFromImageAlways] = true
            image = CGImageSourceCreateThumbnailAtIndex(source,0,options as CFDictionary)
        }
        guard let image else { throw LibraryError.image("无法生成预览") }
        try Task.checkCancellation()
        let temporary = directory.appendingPathComponent(UUID().uuidString).appendingPathExtension("tmp")
        if let destination = CGImageDestinationCreateWithURL(temporary as CFURL,UTType.jpeg.identifier as CFString,1,nil) {
            CGImageDestinationAddImage(destination,image,[kCGImageDestinationLossyCompressionQuality:0.9] as CFDictionary)
            if CGImageDestinationFinalize(destination) { try? FileManager.default.moveItem(at:temporary,to:disk) }
            try? FileManager.default.removeItem(at:temporary)
        }
        return (image,true)
    }
    private func acquire() async throws {
        if decoding < decodeLimit { decoding += 1; return }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                // Cancelled before it could queue: the handler's hop may already have run.
                if Task.isCancelled { continuation.resume(throwing:CancellationError()) } else { waiters.append((id,continuation)) }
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
