import Foundation
import AppKit
import CoreImage
import CryptoKit
import PhotoLibrary
import XpixCore

public enum AssetVersionChoice: String, CaseIterable, Identifiable, Sendable {
    case current, original
    public var id: String { rawValue }
    public var title: String { self == .current ? "当前编辑版本" : "原始照片" }
}

/// The same asset revision drives grid, viewer, histogram and export.
public actor AssetPreviewService: PhotoPreviewProvider {
    private final class Memory: @unchecked Sendable { let images = NSCache<NSString,NSImage>() }
    private nonisolated let memory = Memory()
    public nonisolated let originals: ThumbnailService
    private let session: EditSession
    private let pipeline = Pipeline()
    private var generation: UInt64 = 0
    public init(originals: ThumbnailService, session: EditSession) {
        self.originals = originals; self.session = session
        memory.images.totalCostLimit = 192 * 1024 * 1024
    }
    private static func revision(_ grade: ColorGrade) throws -> String {
        let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
        return SHA256.hash(data:try encoder.encode(grade)).map { String(format:"%02x",$0) }.joined()
    }
    public func versions(of assets: [Asset], choice: AssetVersionChoice) async -> [Asset] {
        var result: [Asset] = []
        for var asset in assets {
            asset.editVersion = nil; asset.editIssue = nil
            if choice == .current {
                do {
                    if let grade = try await session.restore(asset), !grade.isNeutral {
                        asset.editVersion = try Self.revision(grade)
                    }
                } catch {
                    asset.editVersion = "unavailable"
                    asset.editIssue = error.localizedDescription
                }
            }
            result.append(asset)
        }
        return result
    }
    public func snapshot(for asset: Asset) async throws -> EditSnapshot? {
        if let issue = asset.editIssue { throw XpixError(issue) }
        guard let revision = asset.editVersion else { return nil }
        guard let grade = try await session.restore(asset), try Self.revision(grade) == revision else {
            throw XpixError("编辑版本已变化，请刷新后重试")
        }
        return EditSnapshot(asset:asset,grade:grade)
    }
    public func image(for asset: Asset,pixels: Int) async throws -> CGImage {
        try await image(for:asset,pixels:pixels,urgent:false)
    }
    public func image(for asset: Asset,pixels: Int,urgent: Bool) async throws -> CGImage {
        guard asset.editVersion != nil else { return try await originals.image(for:asset,pixels:pixels,urgent:urgent) }
        let requestedGeneration = generation
        let snapshot = try await snapshot(for:asset)
        try Task.checkCancellation()
        guard generation == requestedGeneration else { throw CancellationError() }
        if let hit = cachedImage(for:asset,pixels:pixels) { return hit }
        guard let snapshot else { throw XpixError("编辑版本不可用") }
        let document = try PhotoEditService.edited(asset,grade:snapshot.grade,pipeline:pipeline)
        let edge = CGFloat(PreviewCacheKey.pixels(pixels))
        let factor = min(1,edge / max(document.image.extent.width,document.image.extent.height))
        let image = document.image.transformed(by:CGAffineTransform(scaleX:factor,y:factor))
        guard let cg = pipeline.context.createCGImage(image,from:image.extent,format:.RGBA8,colorSpace:CGColorSpace(name:CGColorSpace.displayP3)) else {
            throw XpixError("无法生成编辑预览")
        }
        try Task.checkCancellation()
        memory.images.setObject(NSImage(cgImage:cg,size:.zero),forKey:Self.key(asset,pixels:pixels) as NSString,cost:cg.bytesPerRow * cg.height)
        return cg
    }
    public nonisolated func cachedImage(for asset: Asset,pixels: Int) -> CGImage? {
        guard asset.editVersion != nil else { return originals.cachedImage(for:asset,pixels:pixels) }
        return memory.images.object(forKey:Self.key(asset,pixels:pixels) as NSString)?.cgImage(forProposedRect:nil,context:nil,hints:nil)
    }
    private nonisolated static func key(_ asset: Asset,pixels: Int) -> String {
        PreviewCacheKey(asset:asset,pixels:pixels,renderer:.edited,outputSpace:.displayP3).digest
    }
    public func evict(_ asset: Asset) async { clear(); await originals.evict(asset) }
    /// Clears edited previews. The original preview provider owns its own disk cache.
    public func clear() { generation &+= 1; memory.images.removeAllObjects() }
}
