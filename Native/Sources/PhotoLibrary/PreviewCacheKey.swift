import Foundation
import CryptoKit

/// Bump the appropriate renderer version whenever its pixels change for the same
/// input recipe. Cache format is deliberately independent of catalog schema.
public struct PreviewCacheKey: Hashable, Sendable {
    public enum Renderer: String, Sendable { case original, edited }
    public enum OutputSpace: String, Sendable { case source, displayP3 }
    public static let originalRendererVersion = 4
    public static let editedRendererVersion = 1
    public static func pixels(_ requested: Int) -> Int { max(64,min(requested,8192)) }

    public let digest: String
    public init(asset: Asset, pixels: Int, renderer: Renderer, outputSpace: OutputSpace,
                rendererVersion: Int? = nil) {
        // Length-prefixed fields avoid delimiter collisions. The path is excluded:
        // renaming the same source must not invalidate its cached pixels.
        let version = rendererVersion ?? (renderer == .original ? Self.originalRendererVersion : Self.editedRendererVersion)
        let fields = ["preview-key-1", renderer.rawValue, String(version), asset.id, asset.identity,
                      String(asset.modified.bitPattern), String(asset.size),
                      renderer == .edited ? (asset.editVersion ?? "original") : "original",
                      String(Self.pixels(pixels)), outputSpace.rawValue]
        let stamp = fields.map { "\($0.utf8.count):\($0)" }.joined()
        digest = SHA256.hash(data:Data(stamp.utf8)).map { String(format:"%02x",$0) }.joined()
    }
}
