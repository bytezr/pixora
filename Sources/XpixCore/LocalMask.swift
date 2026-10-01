import CoreImage
import CoreImage.CIFilterBuiltins
import ImageIO
import Foundation

/// Coordinates belong to the oriented, decoded source, before editor geometry.
public struct MaskPoint: Codable, Equatable, Sendable {
  public var x: Double, y: Double
  public init(x: Double, y: Double) { self.x = x; self.y = y }
}

public struct MaskStroke: Codable, Equatable, Sendable {
  public var polygons: [[MaskPoint]]
  public var erasing: Bool
  public var rasterPNG: Data?
  public var gradient: MaskGradient?
  public var brush: MaskBrush?
  public init(polygons: [[MaskPoint]] = [], erasing: Bool = false, rasterPNG: Data? = nil, gradient: MaskGradient? = nil, brush: MaskBrush? = nil) {
    self.polygons = polygons; self.erasing = erasing; self.rasterPNG = rasterPNG; self.gradient = gradient; self.brush = brush
  }
}

public struct LocalMask: Codable, Equatable, Sendable, Identifiable {
  public var id = UUID()
  public var name: String
  public var enabled = true
  /// Encoded soft mask, never an instance-label map. Nil starts empty.
  public var basePNG: Data?
  public var strokes: [MaskStroke] = []
  public var inverted = false
  public var opacity: Float = 100
  /// Gaussian radius as a percentage of source long edge (100 = 5%).
  public var feather: Float = 0
  /// Uses the same complete colour pipeline as global editing, without geometry or nested masks.
  public var adjustments = ColorGrade()
  // Compatibility with the first mask recipe and callers.
  public var exposure: Float { get { adjustments.exposure } set { adjustments.exposure = newValue } }
  public var highlights: Float { get { adjustments.highlights } set { adjustments.highlights = newValue } }
  public var shadows: Float { get { adjustments.shadows } set { adjustments.shadows = newValue } }
  public var temperature: Float { get { adjustments.temperature } set { adjustments.temperature = newValue } }
  public var saturation: Float { get { adjustments.saturation } set { adjustments.saturation = newValue } }
  public init(name: String, basePNG: Data? = nil) { self.name = name; self.basePNG = basePNG }

  private enum CodingKeys: String, CodingKey {
    case id, name, enabled, basePNG, strokes, inverted, opacity, feather, adjustments
    case exposure, highlights, shadows, temperature, saturation
  }
  public init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy:CodingKeys.self)
    id = try values.decode(UUID.self,forKey:.id)
    name = try values.decode(String.self,forKey:.name)
    enabled = try values.decodeIfPresent(Bool.self,forKey:.enabled) ?? true
    basePNG = try values.decodeIfPresent(Data.self,forKey:.basePNG)
    strokes = try values.decodeIfPresent([MaskStroke].self,forKey:.strokes) ?? []
    inverted = try values.decodeIfPresent(Bool.self,forKey:.inverted) ?? false
    opacity = try values.decodeIfPresent(Float.self,forKey:.opacity) ?? 100
    feather = try values.decodeIfPresent(Float.self,forKey:.feather) ?? 0
    if let stored = try values.decodeIfPresent(ColorGrade.self,forKey:.adjustments) {
      adjustments = stored
    } else {
      exposure = try values.decodeIfPresent(Float.self,forKey:.exposure) ?? 0
      highlights = try values.decodeIfPresent(Float.self,forKey:.highlights) ?? 0
      shadows = try values.decodeIfPresent(Float.self,forKey:.shadows) ?? 0
      temperature = try values.decodeIfPresent(Float.self,forKey:.temperature) ?? 0
      saturation = try values.decodeIfPresent(Float.self,forKey:.saturation) ?? 0
    }
    try validate()
  }
  public func encode(to encoder: Encoder) throws {
    var values = encoder.container(keyedBy:CodingKeys.self)
    try values.encode(id,forKey:.id)
    try values.encode(name,forKey:.name)
    try values.encode(enabled,forKey:.enabled)
    try values.encodeIfPresent(basePNG,forKey:.basePNG)
    try values.encode(strokes,forKey:.strokes)
    try values.encode(inverted,forKey:.inverted)
    try values.encode(opacity,forKey:.opacity)
    try values.encode(feather,forKey:.feather)
    try values.encode(adjustments,forKey:.adjustments)
  }

  /// Adds/removes pixels from the visible selection, even when it is inverted.
  public mutating func appendSelection(_ stroke: MaskStroke) {
    var stored = stroke
    if inverted { stored.erasing.toggle() }
    strokes.append(stored)
  }

  public func validate() throws {
    guard opacity.isFinite, (0...100).contains(opacity), feather.isFinite, (0...100).contains(feather),
      adjustments.geometryOnly.isNeutral, adjustments.distortion == 0, adjustments.masks.isEmpty,
      strokes.allSatisfy({ $0.polygons.allSatisfy({ $0.count >= 3 && $0.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) }) })
    else { throw XpixError("蒙版参数无效") }
    try adjustments.validate()
    for stroke in strokes { try stroke.gradient?.validate(); try stroke.brush?.validate() }
  }

  private static let rasterContext = CIContext(options:[.workingColorSpace:NSNull(),.outputColorSpace:NSNull()])

  public func image(size: CGSize) throws -> CIImage {
    try validate()
    let width = max(1, Int(size.width.rounded())), height = max(1, Int(size.height.rounded()))
    guard let canvas = CGContext(data:nil,width:width,height:height,bitsPerComponent:8,bytesPerRow:width,
                                 space:CGColorSpaceCreateDeviceGray(),bitmapInfo:0)
    else { throw XpixError("无法创建蒙版") }
    canvas.setFillColor(gray:0,alpha:1)
    canvas.fill(CGRect(x:0,y:0,width:width,height:height))
    if let basePNG {
      guard let source = CGImageSourceCreateWithData(basePNG as CFData,nil),
            let image = CGImageSourceCreateImageAtIndex(source,0,nil) else { throw XpixError("无法读取蒙版") }
      canvas.interpolationQuality = .high
      canvas.draw(image,in:CGRect(x:0,y:0,width:width,height:height))
    }
    canvas.translateBy(x:0,y:CGFloat(height)); canvas.scaleBy(x:1,y:-1)
    for stroke in strokes {
      var softSelection: CIImage?
      if let brush = stroke.brush { softSelection = try brush.image(size:size) }
      else if let gradient = stroke.gradient { softSelection = try gradient.image(size:size) }
      else if let png = stroke.rasterPNG {
        guard let selection = CIImage(data:png,options:[.colorSpace:NSNull()]) else { throw XpixError("无法读取智能画笔选区") }
        softSelection = selection
      }
      if let selection = softSelection {
        guard let current = canvas.makeImage() else { throw XpixError("无法读取蒙版") }
        let scaled = selection.transformed(by:CGAffineTransform(scaleX:CGFloat(width)/selection.extent.width,y:CGFloat(height)/selection.extent.height))
        let background = CIImage(cgImage:current,options:[.colorSpace:NSNull()])
        let fill = CIImage(color:stroke.erasing ? .black : .white).cropped(to:background.extent)
        let merged = fill.applyingFilter("CIBlendWithMask",parameters:[kCIInputBackgroundImageKey:background,kCIInputMaskImageKey:scaled])
        guard let flattened = Self.rasterContext.createCGImage(merged,from:background.extent,format:.L8,colorSpace:CGColorSpaceCreateDeviceGray()) else { throw XpixError("无法合成智能画笔选区") }
        canvas.saveGState()
        canvas.concatenate(canvas.ctm.inverted())
        canvas.draw(flattened,in:CGRect(x:0,y:0,width:width,height:height))
        canvas.restoreGState()
      }
      canvas.setFillColor(gray:stroke.erasing ? 0 : 1,alpha:1)
      // Each polygon is filled separately: overlapping brush dabs stay selected.
      for polygon in stroke.polygons {
        canvas.beginPath()
        canvas.move(to:CGPoint(x:polygon[0].x * Double(width),y:polygon[0].y * Double(height)))
        for p in polygon.dropFirst() { canvas.addLine(to:CGPoint(x:p.x * Double(width),y:p.y * Double(height))) }
        canvas.closePath(); canvas.fillPath()
      }
    }
    guard let cg = canvas.makeImage() else { throw XpixError("无法渲染蒙版") }
    var result = CIImage(cgImage:cg,options:[.colorSpace:NSNull()])
    let extent = result.extent
    if inverted { result = result.applyingFilter("CIColorInvert") }
    if feather > 0 {
      result = result.clampedToExtent().applyingFilter("CIGaussianBlur",parameters:[kCIInputRadiusKey:CGFloat(feather) * max(size.width,size.height) * 0.0005]).cropped(to:extent)
    }
    let k = CGFloat(opacity) / 100
    return result.applyingFilter("CIColorMatrix",parameters:[
      "inputRVector":CIVector(x:k,y:0,z:0,w:0), "inputGVector":CIVector(x:0,y:k,z:0,w:0),
      "inputBVector":CIVector(x:0,y:0,z:k,w:0)])
  }

  func adjusted(_ image: CIImage, scale: CGFloat) throws -> CIImage {
    try adjustments.apply(to:image,scale:scale)
  }
}

extension ColorGrade {
  /// The same mapping for pixels and masks, including nonlinear lens correction.
  public func transformed(_ image: CIImage, cropped keep: Bool = true) -> CIImage {
    let oriented = oriented(undistorted(image))
    return keep ? cropped(straightened(oriented)) : oriented
  }

  /// Maps a point in the finished photo back to its source. Top-left fractions.
  public func sourcePoint(_ point: MaskPoint, size: CGSize) -> MaskPoint {
    let w = size.width, h = size.height
    let turned = quarterTurns % 2 == 0 ? size : CGSize(width:h,height:w)
    var p = CGPoint(x:(crop.x + point.x * crop.width) * turned.width,
                    y:(1 - crop.y - point.y * crop.height) * turned.height)
    let centre = CGPoint(x:turned.width / 2,y:turned.height / 2)
    let s = Self.straightenScale(angle:angle,aspect:turned.width / turned.height)
    let a = CGFloat(angle) * .pi / 180
    let dx = (p.x - centre.x) / s, dy = (p.y - centre.y) / s
    p = CGPoint(x:centre.x + dx * cos(a) - dy * sin(a),y:centre.y + dx * sin(a) + dy * cos(a))
    switch quarterTurns {
    case 1: p = CGPoint(x:w - p.y,y:p.x)
    case 2: p = CGPoint(x:w - p.x,y:h - p.y)
    case 3: p = CGPoint(x:p.y,y:h - p.x)
    default: break
    }
    if mirrored { p.x = w - p.x }
    if distortion != 0 {
      let k = CGFloat(distortion) / 100 * 0.25
      let zoom: CGFloat = k < 0 ? 1 / (1 - k) : 1
      let dx = p.x - w / 2, dy = p.y - h / 2
      let span = hypot(w,h) / 2
      let factor = zoom * (1 - k * (dx * dx + dy * dy) / (span * span))
      p = CGPoint(x:w / 2 + dx * factor,y:h / 2 + dy * factor)
    }
    return MaskPoint(x:p.x / w,y:1 - p.y / h)
  }

  public func maskImage(_ mask: LocalMask, sourceSize: CGSize, cropped: Bool = true) throws -> CIImage {
    transformed(try mask.image(size:sourceSize),cropped:cropped)
  }
}
