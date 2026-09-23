import CoreImage
import CoreImage.CIFilterBuiltins
import CoreText
import Foundation
import XpixConfig

public struct Watermark: ImageOperation {
  public var text: String?
  public var imageURL: URL?
  public var position: String
  public var opacity: CGFloat
  public var configuration: Configuration.Watermark
  public init(
    text: String? = nil, imageURL: URL? = nil, position: String = "bottom-center",
    opacity: Double = 0.5, configuration: Configuration.Watermark = .init()
  ) {
    self.text = text
    self.imageURL = imageURL
    self.position = position
    self.opacity = CGFloat(opacity)
    self.configuration = configuration
  }
  public static func anchor(in rect: CGRect, position: String, margin: CGFloat) -> CGPoint {
    let x =
      position.hasSuffix("left")
      ? rect.minX + margin : position.hasSuffix("right") ? rect.maxX - margin : rect.midX
    let y =
      position.hasPrefix("top")
      ? rect.maxY - margin : position.hasPrefix("bottom") ? rect.minY + margin : rect.midY
    return CGPoint(x: x, y: y)
  }
  /// Where the mark's bottom-left corner goes, which is not the anchor: an edge
  /// position tucks the mark inside by the margin, only a centred axis centres
  /// it. The text path used to centre the mark on the anchor whatever the
  /// position was, so a `bottom-right` watermark hung half of itself off the
  /// right edge whenever the text was wider than twice the margin, while the
  /// image path did tuck it in — two placements for one setting.
  public static func origin(
    markSize: CGSize, in rect: CGRect, position: String, margin: CGFloat
  ) -> CGPoint {
    let x =
      position.hasSuffix("left")
      ? rect.minX + margin
      : position.hasSuffix("right")
        ? rect.maxX - margin - markSize.width : rect.midX - markSize.width / 2
    let y =
      position.hasPrefix("top")
      ? rect.maxY - margin - markSize.height
      : position.hasPrefix("bottom") ? rect.minY + margin : rect.midY - markSize.height / 2
    return CGPoint(x: x, y: y)
  }
  /// The origin with the free offset applied: the named position is the anchor,
  /// the offset is how far the mark was dragged away from it, as a fraction of
  /// the frame in view orientation — x right, y **down**, because that is the
  /// orientation it is set in. A drag that would push the mark out of the photo
  /// is clamped rather than honoured.
  public static func placement(
    markSize: CGSize, in rect: CGRect, position: String, margin: CGFloat, offset: CGPoint
  ) -> CGPoint {
    var point = origin(markSize: markSize, in: rect, position: position, margin: margin)
    point.x += offset.x * rect.width
    point.y -= offset.y * rect.height
    point.x = min(max(rect.minX, point.x), max(rect.minX, rect.maxX - markSize.width))
    point.y = min(max(rect.minY, point.y), max(rect.minY, rect.maxY - markSize.height))
    return point
  }
  /// `#RRGGBB` as the configuration writes it, with an alpha of its own.
  static func color(_ hex: String, alpha: CGFloat) -> CGColor {
    let value = UInt32(hex.dropFirst(), radix: 16) ?? 0xFFFFFF
    return CGColor(
      colorSpace: Pipeline.outputColorSpace,
      components: [
        CGFloat((value >> 16) & 255) / 255, CGFloat((value >> 8) & 255) / 255,
        CGFloat(value & 255) / 255, alpha,
      ])!
  }
  private var offset: CGPoint { CGPoint(x: configuration.offsetX, y: configuration.offsetY) }
  public func apply(to image: CIImage) throws -> CIImage {
    guard Configuration.positions.contains(position), opacity.isFinite, (0...1).contains(opacity)
    else { throw XpixError("水印位置或透明度无效") }
    if opacity == 0 { return image }
    let mark: CIImage
    let origin: CGPoint
    if let text, !text.isEmpty {
      let size = max(1, image.extent.width * configuration.fontSize)
      let font = CTFontCreateWithName(configuration.fontName as CFString, size, nil)
      let color = Self.color(configuration.color, alpha: 1)
      let attributes: [NSAttributedString.Key: Any] = [
        NSAttributedString.Key(kCTFontAttributeName as String): font,
        NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
      ]
      let line = CTLineCreateWithAttributedString(
        NSAttributedString(string: text, attributes: attributes))
      var ascent: CGFloat = 0
      var descent: CGFloat = 0
      var leading: CGFloat = 0
      let width = CTLineGetTypographicBounds(line, &ascent, &descent, &leading)
      let text = CTLineGetBoundsWithOptions(line, [.useGlyphPathBounds]).union(
        CGRect(x: 0, y: -descent, width: width, height: ascent + descent)
      ).integral.insetBy(dx: -2, dy: -2)
      // The plate grows the layer around the text on every side; without one the
      // layer is the text and nothing changes.
      let padding = configuration.plate ? max(0, size * configuration.platePadding) : 0
      let bounds = text.insetBy(dx: -padding, dy: -padding)
      guard bounds.width <= 32768, bounds.height <= 32768,
        bounds.width * bounds.height <= 64_000_000
      else { throw XpixError("水印文字过大") }
      guard
        let ctx = CGContext(
          data: nil, width: max(1, Int(bounds.width)), height: max(1, Int(bounds.height)),
          bitsPerComponent: 8, bytesPerRow: 0, space: Pipeline.outputColorSpace,
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      else { throw XpixError("无法创建文字图层") }
      if configuration.plate {
        let slab = CGRect(origin: .zero, size: bounds.size)
        // The radius is relative to the short side, so 1 is a pill at any size.
        let radius = min(slab.width, slab.height) / 2 * CGFloat(configuration.plateRadius)
        ctx.addPath(
          CGPath(
            roundedRect: slab, cornerWidth: radius, cornerHeight: radius, transform: nil))
        ctx.setFillColor(
          Self.color(configuration.plateColor, alpha: CGFloat(configuration.plateOpacity)))
        ctx.fillPath()
      }
      ctx.textPosition = CGPoint(x: -text.minX + padding, y: -text.minY + padding)
      CTLineDraw(line, ctx)
      guard let cg = ctx.makeImage() else { throw XpixError("文字渲染失败") }
      mark = CIImage(cgImage: cg)
      origin = Self.placement(
        markSize: bounds.size, in: image.extent, position: position,
        margin: CGFloat(configuration.margin), offset: offset)
    } else if let imageURL {
      guard let decoded = CIImage(contentsOf: imageURL, options: [.applyOrientationProperty: true])
      else { throw XpixError("无法读取水印图片") }
      var resized = Pipeline.normalized(decoded)
      if resized.extent.width > image.extent.width / 5 {
        resized = try Resize(width: max(1, Int(image.extent.width / 5)), height: 0).apply(
          to: resized)
      }
      mark = resized
      // The same margin as the text path: it is one setting, so 20 pt of its own
      // was one more way for the two paths to disagree.
      origin = Self.placement(
        markSize: mark.extent.size, in: image.extent, position: position,
        margin: CGFloat(configuration.margin), offset: offset)
    } else {
      throw XpixError("请指定文字水印 (--text) 或图片水印 (--image)")
    }
    let alpha = CIFilter.colorMatrix()
    alpha.inputImage = mark
    alpha.aVector = CIVector(x: 0, y: 0, z: 0, w: opacity)
    let positioned = try output(alpha).transformed(
      by: CGAffineTransform(translationX: origin.x, y: origin.y))
    return positioned.composited(over: image).cropped(to: image.extent)
  }
}
