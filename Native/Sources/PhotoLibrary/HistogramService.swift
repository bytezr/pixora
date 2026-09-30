import Foundation
import CoreGraphics
import ImageIO

public enum HistogramChannel: String, Sendable, CaseIterable {
    case red, green, blue, luma
}

/// 256 bins per channel, counted in display (sRGB) space so what the histogram
/// says matches what the screen shows.
public struct Histogram: Sendable, Equatable {
    public static let bins = 256
    public var red: [Int]
    public var green: [Int]
    public var blue: [Int]
    /// Rec. 709 luma of the gamma-encoded sRGB values — the "grey" curve.
    public var luma: [Int]
    /// Pixels actually counted, which is what the shares below divide by.
    public var counted: Int
    public func channel(_ channel: HistogramChannel) -> [Int] {
        switch channel {
        case .red: red
        case .green: green
        case .blue: blue
        case .luma: luma
        }
    }
    /// Scale for plotting. The first and last bins are left out: a large area of
    /// pure black or blown highlight would otherwise flatten the whole curve into
    /// the baseline. Values above the peak are clamped by the caller instead.
    public func peak(_ channels: [HistogramChannel]) -> Int {
        let interior = channels.flatMap { channel($0).dropFirst().dropLast() }.max() ?? 0
        if interior > 0 { return interior }
        return channels.flatMap { channel($0) }.max() ?? 0
    }
    /// Share of pixels sitting in the darkest and brightest luma bin.
    public var shadowClipping: Double { counted > 0 ? Double(luma.first ?? 0) / Double(counted) : 0 }
    public var highlightClipping: Double { counted > 0 ? Double(luma.last ?? 0) / Double(counted) : 0 }
    /// Luma split into thirds, for the spoken description of the graph.
    public var tonalShare: (shadows: Double, midtones: Double, highlights: Double) {
        guard counted > 0 else { return (0,0,0) }
        let total = Double(counted)
        let shadows = luma[0..<85].reduce(0,+), midtones = luma[85..<171].reduce(0,+)
        let highlights = luma[171..<Self.bins].reduce(0,+)
        return (Double(shadows)/total,Double(midtones)/total,Double(highlights)/total)
    }
}

/// Histograms are counted from the same cached preview the grid cells draw, so
/// opening a photo costs no extra decode and no extra disk. That makes the curve
/// an accurate reading of the preview rather than of every original pixel — good
/// enough to judge exposure by, and the only option for RAW files whose pixels
/// this app never decodes.
public actor HistogramService {
    private let provider: any PhotoPreviewProvider
    private let pixels: Int
    private var cache: [String: Histogram] = [:]
    private var order: [String] = []
    private let limit = 256
    public init(provider: any PhotoPreviewProvider, pixels: Int = 512) {
        self.provider = provider
        self.pixels = pixels
    }
    public func histogram(for asset: Asset) async throws -> Histogram {
        let key = "\(asset.id):\(asset.modified):\(asset.size)"
        if let hit = cache[key] { return hit }
        let image = try await provider.image(for:asset,pixels:pixels)
        try Task.checkCancellation()
        let histogram = try Self.count(image)
        cache[key] = histogram; order.append(key)
        if order.count > limit, let oldest = order.first { cache[oldest] = nil; order.removeFirst() }
        return histogram
    }
    /// Drawing into a fixed sRGB RGBX bitmap normalises away the source profile,
    /// the bit depth and the pixel layout, so one counting loop handles every
    /// format the library indexes.
    public static func count(_ image: CGImage, maxDimension: Int? = nil) throws -> Histogram {
        // Editing supplies a bound before color conversion/allocation, not merely
        // before counting. This avoids converting a multi-megapixel frame twice.
        let factor = maxDimension.map { min(1, Double(max(1,$0)) / Double(max(1,max(image.width,image.height)))) } ?? 1
        let width = max(1,Int(Double(image.width) * factor)), height = max(1,Int(Double(image.height) * factor))
        guard width > 0, height > 0 else { throw LibraryError.image("图像尺寸无效") }
        guard let space = CGColorSpace(name:CGColorSpace.sRGB),
              let context = CGContext(data:nil,width:width,height:height,bitsPerComponent:8,bytesPerRow:0,
                                      space:space,bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
              let base = context.data
        else { throw LibraryError.image("无法统计直方图") }
        context.draw(image,in:CGRect(x:0,y:0,width:width,height:height))
        let row = context.bytesPerRow
        let bytes = base.assumingMemoryBound(to:UInt8.self)
        // A preview is small, but never trust a decoder to honour the size request:
        // sampling on a stride keeps the cost fixed however large the image is.
        let step = max(1,Int((Double(width * height) / 400_000).squareRoot().rounded(.up)))
        var red = [Int](repeating:0,count:Histogram.bins)
        var green = red, blue = red, luma = red
        var counted = 0
        var y = 0
        while y < height {
            let line = bytes + y * row
            var x = 0
            while x < width {
                let pixel = line + x * 4
                let r = Int(pixel[0]), g = Int(pixel[1]), b = Int(pixel[2])
                red[r] += 1; green[g] += 1; blue[b] += 1
                luma[(r * 2126 + g * 7152 + b * 722 + 5000) / 10000] += 1
                counted += 1
                x += step
            }
            y += step
        }
        return Histogram(red:red,green:green,blue:blue,luma:luma,counted:counted)
    }
}
