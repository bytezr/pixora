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
  public func apply(to image: CIImage) throws -> CIImage {
    guard Configuration.positions.contains(position), opacity.isFinite, (0...1).contains(opacity)
    else { throw XpixError("水印位置或透明度无效") }
    if opacity == 0 { return image }
    let mark: CIImage
    let origin: CGPoint
    if let text, !text.isEmpty {
      let size = max(1, image.extent.width * configuration.fontSize)
      let font = CTFontCreateWithName(configuration.fontName as CFString, size, nil)
      let hex = UInt32(configuration.color.dropFirst(), radix: 16) ?? 0xFFFFFF
      let color = CGColor(
        colorSpace: Pipeline.outputColorSpace,
        components: [
          CGFloat((hex >> 16) & 255) / 255, CGFloat((hex >> 8) & 255) / 255,
          CGFloat(hex & 255) / 255, 1,
        ])!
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
      let bounds = CTLineGetBoundsWithOptions(line, [.useGlyphPathBounds]).union(
        CGRect(x: 0, y: -descent, width: width, height: ascent + descent)
      ).integral.insetBy(dx: -2, dy: -2)
      guard bounds.width <= 32768, bounds.height <= 32768,
        bounds.width * bounds.height <= 64_000_000
      else { throw XpixError("水印文字过大") }
      guard
        let ctx = CGContext(
          data: nil, width: max(1, Int(bounds.width)), height: max(1, Int(bounds.height)),
          bitsPerComponent: 8, bytesPerRow: 0, space: Pipeline.outputColorSpace,
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      else { throw XpixError("无法创建文字图层") }
      ctx.textPosition = CGPoint(x: -bounds.minX, y: -bounds.minY)
      CTLineDraw(line, ctx)
      guard let cg = ctx.makeImage() else { throw XpixError("文字渲染失败") }
      mark = CIImage(cgImage: cg)
      let anchor = Self.anchor(
        in: image.extent, position: position, margin: CGFloat(configuration.margin))
      origin = CGPoint(
        x: anchor.x - CGFloat(width) / 2 + bounds.minX,
        y: anchor.y - (ascent - descent) / 2 + bounds.minY)
    } else if let imageURL {
      guard let decoded = CIImage(contentsOf: imageURL, options: [.applyOrientationProperty: true])
      else { throw XpixError("无法读取水印图片") }
      var resized = Pipeline.normalized(decoded)
      if resized.extent.width > image.extent.width / 5 {
        resized = try Resize(width: max(1, Int(image.extent.width / 5)), height: 0).apply(
          to: resized)
      }
      mark = resized
      let e = image.extent
      let m = mark.extent
      let margin: CGFloat = 20
      let x =
        position.hasSuffix("left")
        ? e.minX + margin
        : position.hasSuffix("right") ? e.maxX - margin - m.width : e.midX - m.width / 2
      let y =
        position.hasPrefix("top")
        ? e.maxY - margin - m.height
        : position.hasPrefix("bottom") ? e.minY + margin : e.midY - m.height / 2
      origin = CGPoint(x: x, y: y)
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
