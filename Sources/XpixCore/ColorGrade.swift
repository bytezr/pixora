import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation

/// A photo's edit as numbers only: the app keeps these while editing and renders
/// them twice, small for the preview and full size into the saved copy. Every
/// value's neutral is its default, so a default `ColorGrade` changes nothing.
///
/// The order is the usual developing order — white balance, exposure, tone,
/// curve, saturation, HSL, colour grading, then texture, clarity and dehaze,
/// noise reduction and sharpening last. Tone, curve, saturation, HSL and grading
/// are all functions of a pixel's own colour, so they are baked into one 3D LUT
/// and cost a single lookup however many of them are in use.
public struct ColorGrade: ImageOperation, Codable, Equatable, Sendable {
  // MARK: Light — all -100...100 except exposure.
  /// EV, -3...3.
  public var exposure: Float = 0
  public var contrast: Float = 0
  public var highlights: Float = 0
  public var shadows: Float = 0
  public var whites: Float = 0
  public var blacks: Float = 0
  // MARK: Colour — all -100...100.
  /// Positive is warmer, negative cooler, relative to how the photo already looks.
  /// Shown as a colour temperature by `kelvin(_:base:)`. -100...100 for a photo
  /// without a white balance of its own; a RAW's Kelvin scale reaches further.
  public var temperature: Float = 0
  /// Positive is magenta, negative green.
  public var tint: Float = 0
  /// Saturation weighted towards colours that have little of it, and gentler on skin.
  public var vibrance: Float = 0
  public var saturation: Float = 0
  // MARK: Effects — all -100...100.
  public var texture: Float = 0
  /// Local contrast at a radius of about 1% of the long edge.
  public var clarity: Float = 0
  public var dehaze: Float = 0
  /// Film grain, 0...100, and its size, 0...100 (about 1 to 4 pixels of the original).
  public var grain: Float = 0
  public var grainSize: Float = 25
  // MARK: Detail — all 0...100.
  public var sharpness: Float = 0
  public var noiseReduction: Float = 0
  public var colorNoiseReduction: Float = 0
  // MARK: Advanced
  /// Editable points, left to right, in 0...1 on both axes; the default is the
  /// identity diagonal. The ends move only vertically: lifting the black end
  /// is the faded-film look.
  public var curve: [CurvePoint] = CurvePoint.linear
  /// Perceived luminance, applied after RGB curves while preserving hue.
  public var lumaCurve: [CurvePoint] = CurvePoint.linear
  /// Applied after the master curve, independently in encoded sRGB.
  public var redCurve: [CurvePoint] = CurvePoint.linear
  public var greenCurve: [CurvePoint] = CurvePoint.linear
  public var blueCurve: [CurvePoint] = CurvePoint.linear
  /// One per `Band`, in band order.
  public var hsl: [HSL] = Array(repeating: HSL(), count: Band.allCases.count)
  /// Shadows, midtones, highlights.
  public var grading: [Tone] = Array(repeating: Tone(), count: 3)
  // MARK: Geometry — applied first, so every radius is measured on what is kept.
  /// Clockwise quarter turns, 0...3, applied after `mirrored`.
  public var quarterTurns = 0
  /// Flipped left to right before turning.
  public var mirrored = false
  /// What is kept, as a fraction of the turned and mirrored photo, from its top left.
  public var crop = Crop.full
  public init() {}

  public struct Crop: Codable, Equatable, Sendable {
    public var x: Double, y: Double, width: Double, height: Double
    public init(x: Double, y: Double, width: Double, height: Double) {
      self.x = x; self.y = y; self.width = width; self.height = height
    }
    public static let full = Crop(x: 0, y: 0, width: 1, height: 1)
  }
  /// The same turns, flip and crop and nothing else: what 修改前 is shown as, so
  /// before and after line up.
  public var geometryOnly: ColorGrade {
    var geometry = ColorGrade()
    geometry.quarterTurns = quarterTurns
    geometry.mirrored = mirrored
    geometry.crop = crop
    return geometry
  }
  public var hasGeometry: Bool { quarterTurns != 0 || mirrored || crop != .full }
  /// Turns the photo a quarter, taking the crop along so it keeps the same content.
  public mutating func rotate(clockwise: Bool) {
    let c = crop
    if clockwise {
      quarterTurns = (quarterTurns + 1) % 4
      crop = Crop(x: 1 - c.y - c.height, y: c.x, width: c.height, height: c.width)
    } else {
      quarterTurns = (quarterTurns + 3) % 4
      crop = Crop(x: c.y, y: 1 - c.x - c.width, width: c.height, height: c.width)
    }
  }
  /// Flips the photo as it is shown, left to right. A flip after a turn is the
  /// same as the flip first and the turn the other way, which is how it is kept.
  public mutating func mirror() {
    mirrored.toggle()
    quarterTurns = (4 - quarterTurns) % 4
    crop.x = 1 - crop.x - crop.width
  }
  /// The turns and flip alone, for showing the whole photo while cropping it.
  public func oriented(_ image: CIImage) -> CIImage {
    var result = image
    if mirrored { result = result.transformed(by: CGAffineTransform(scaleX: -1, y: 1)) }
    // Clockwise on screen is a negative angle in Core Image's y-up space.
    if quarterTurns != 0 {
      result = result.transformed(by: CGAffineTransform(rotationAngle: -CGFloat(quarterTurns) * .pi / 2))
    }
    return Pipeline.normalized(result)
  }
  /// The crop, on an image already turned and flipped.
  public func cropped(_ image: CIImage) -> CIImage {
    guard crop != .full else { return image }
    let e = image.extent
    // The crop counts from the top; Core Image counts from the bottom.
    let rect = CGRect(
      x: e.minX + crop.x * e.width, y: e.minY + (1 - crop.y - crop.height) * e.height,
      width: crop.width * e.width, height: crop.height * e.height
    ).integral.intersection(e)
    return Pipeline.normalized(image.cropped(to: rect))
  }

  private enum CodingKeys: String, CodingKey {
    case exposure, contrast, highlights, shadows, whites, blacks, temperature, tint, vibrance, saturation, texture, clarity, dehaze, sharpness, noiseReduction, colorNoiseReduction, curve, lumaCurve, redCurve, greenCurve, blueCurve, hsl, grading
  }
  /// Older edits have only a master curve. Missing channels stay linear.
  public init(from decoder: Decoder) throws {
    self.init()
    let values = try decoder.container(keyedBy: CodingKeys.self)
    exposure = try values.decodeIfPresent(Float.self, forKey: .exposure) ?? exposure
    contrast = try values.decodeIfPresent(Float.self, forKey: .contrast) ?? contrast
    highlights = try values.decodeIfPresent(Float.self, forKey: .highlights) ?? highlights
    shadows = try values.decodeIfPresent(Float.self, forKey: .shadows) ?? shadows
    whites = try values.decodeIfPresent(Float.self, forKey: .whites) ?? whites
    blacks = try values.decodeIfPresent(Float.self, forKey: .blacks) ?? blacks
    temperature = try values.decodeIfPresent(Float.self, forKey: .temperature) ?? temperature
    tint = try values.decodeIfPresent(Float.self, forKey: .tint) ?? tint
    vibrance = try values.decodeIfPresent(Float.self, forKey: .vibrance) ?? vibrance
    saturation = try values.decodeIfPresent(Float.self, forKey: .saturation) ?? saturation
    texture = try values.decodeIfPresent(Float.self, forKey: .texture) ?? texture
    clarity = try values.decodeIfPresent(Float.self, forKey: .clarity) ?? clarity
    dehaze = try values.decodeIfPresent(Float.self, forKey: .dehaze) ?? dehaze
    sharpness = try values.decodeIfPresent(Float.self, forKey: .sharpness) ?? sharpness
    noiseReduction = try values.decodeIfPresent(Float.self, forKey: .noiseReduction) ?? noiseReduction
    colorNoiseReduction = try values.decodeIfPresent(Float.self, forKey: .colorNoiseReduction) ?? colorNoiseReduction
    curve = try values.decodeIfPresent([CurvePoint].self, forKey: .curve) ?? curve
    lumaCurve = try values.decodeIfPresent([CurvePoint].self, forKey: .lumaCurve) ?? lumaCurve
    redCurve = try values.decodeIfPresent([CurvePoint].self, forKey: .redCurve) ?? redCurve
    greenCurve = try values.decodeIfPresent([CurvePoint].self, forKey: .greenCurve) ?? greenCurve
    blueCurve = try values.decodeIfPresent([CurvePoint].self, forKey: .blueCurve) ?? blueCurve
    hsl = try values.decodeIfPresent([HSL].self, forKey: .hsl) ?? hsl
    grading = try values.decodeIfPresent([Tone].self, forKey: .grading) ?? grading
    try validate()
  }

  public struct CurvePoint: Codable, Equatable, Sendable {
    public var x: Float, y: Float
    public init(x: Float, y: Float) { self.x = x; self.y = y }
    public static let linear = [CurvePoint(x: 0, y: 0), CurvePoint(x: 1, y: 1)]
  }
  /// Lightroom's eight HSL bands, by the hue each is centred on.
  public enum Band: Int, CaseIterable, Codable, Sendable {
    case red, orange, yellow, green, aqua, blue, purple, magenta
    public var centre: Double { [0, 30, 60, 120, 180, 240, 270, 300][rawValue] }
  }
  public struct HSL: Codable, Equatable, Sendable {
    /// -100...100 each: hue shifts up to 30°, saturation scales to 0...2×,
    /// luminance moves lightness up to halfway to black or white.
    public var hue: Float = 0, saturation: Float = 0, luminance: Float = 0
    public init() {}
    public var isNeutral: Bool { hue == 0 && saturation == 0 && luminance == 0 }
  }
  /// A colour laid over one tonal range: the hue it leans to (0...360) and how
  /// far (0...100). A light touch is the point — at 100 the range is visibly dyed.
  public struct Tone: Codable, Equatable, Sendable {
    public var hue: Float = 0, saturation: Float = 0
    public init() {}
  }
  public enum Range: Int, CaseIterable, Sendable { case shadows, midtones, highlights }

  public var isNeutral: Bool {
    var normalized = self
    for channel in CurveChannel.allCases where PointCurve.isIdentity(self[channel]) {
      normalized[channel] = CurvePoint.linear
    }
    return normalized == ColorGrade()
  }
  public func validate() throws {
    let bipolar = Float(-100)...100, unipolar = Float(0)...100
    for (name, v, range) in [
      ("exposure", exposure, Float(-3)...3), ("contrast", contrast, bipolar),
      ("highlights", highlights, bipolar), ("shadows", shadows, bipolar), ("whites", whites, bipolar),
      ("blacks", blacks, bipolar), ("temperature", temperature, Float(-400)...400), ("tint", tint, bipolar),
      ("vibrance", vibrance, bipolar), ("saturation", saturation, bipolar), ("texture", texture, bipolar),
      ("clarity", clarity, bipolar), ("dehaze", dehaze, bipolar), ("grain", grain, unipolar),
      ("grainSize", grainSize, unipolar), ("sharpness", sharpness, unipolar),
      ("noiseReduction", noiseReduction, unipolar), ("colorNoiseReduction", colorNoiseReduction, unipolar),
    ] {
      guard v.isFinite, range.contains(v) else { throw XpixError("\(name) 超出范围 \(range)") }
    }
    for channel in CurveChannel.allCases {
      guard PointCurve.isValid(self[channel]) else {
        throw XpixError("曲线需要 2–32 个从左到右排列、落在 0...1 的点")
      }
    }
    guard hsl.count == Band.allCases.count else { throw XpixError("HSL 需要 \(Band.allCases.count) 个色段") }
    for band in hsl {
      for v in [band.hue, band.saturation, band.luminance] {
        guard v.isFinite, bipolar.contains(v) else { throw XpixError("HSL 超出范围 -100...100") }
      }
    }
    guard (0...3).contains(quarterTurns), crop.width > 0, crop.height > 0, crop.x >= -1e-9, crop.y >= -1e-9,
      crop.x + crop.width <= 1 + 1e-9, crop.y + crop.height <= 1 + 1e-9
    else { throw XpixError("裁剪须落在照片之内，旋转为 0...3 个直角") }
    guard grading.count == 3,
      grading.allSatisfy({ (0...360).contains($0.hue) && unipolar.contains($0.saturation) })
    else { throw XpixError("颜色分级需要阴影、中间调、高光三组，色相 0...360，强度 0...100") }
  }

  public func apply(to image: CIImage) throws -> CIImage { try apply(to: image, scale: 1) }
  /// `scale` is the image's size relative to the original, so radii measured in
  /// the original's pixels — sharpening, noise reduction — mean the same on a
  /// preview. Texture, clarity and dehaze radii are relative to the image itself.
  /// `cropped: false` turns and flips but keeps the whole photo, for the crop tool.
  public func apply(to image: CIImage, scale: CGFloat, cropped keep: Bool = true) throws -> CIImage {
    try validate()
    let image = keep ? cropped(oriented(image)) : oriented(image)
    let extent = image.extent
    let long = max(extent.width, extent.height)
    var result = image
    if temperature != 0 || tint != 0 {
      // A target neutral below 6500 K warms the picture and a negative target
      // tint turns it magenta — both the reverse of how the sliders read.
      let f = CIFilter.temperatureAndTint()
      f.inputImage = result
      f.neutral = CIVector(x: 6500, y: 0)
      f.targetNeutral = CIVector(
        x: CGFloat(6500 * pow(2, -Double(temperature) / 100 * 0.6)), y: CGFloat(-tint) * 0.5)
      result = try output(f)
    }
    if exposure != 0 {
      let f = CIFilter.exposureAdjust()
      f.inputImage = result
      f.ev = exposure
      result = try output(f)
      if exposure > 0 { result = try shoulder(result, peak: pow(2, CGFloat(exposure))) }
    }
    if let cube = cubeData() {
      // Halved on the way in, so the cube's 0...1 input reaches linear 2: the
      // stop above white that RAW highlights and a brightened photo land in, and
      // that highlight recovery brings back. The cube multiplies it back.
      let halve = CIFilter.colorMatrix()
      halve.inputImage = result
      let k = 1 / CGFloat(Self.headroom)
      halve.rVector = CIVector(x: k, y: 0, z: 0, w: 0)
      halve.gVector = CIVector(x: 0, y: k, z: 0, w: 0)
      halve.bVector = CIVector(x: 0, y: 0, z: k, w: 0)
      let f = CIFilter.colorCubeWithColorSpace()
      f.inputImage = try output(halve)
      f.cubeDimension = Float(Self.cubeSize)
      f.cubeData = cube
      f.colorSpace = CGColorSpace(name: CGColorSpace.sRGB)
      result = try output(f)
    }
    if texture != 0 { result = try localContrast(result, radius: long * 0.003, amount: texture, extent: extent) }
    if clarity != 0 { result = try localContrast(result, radius: long * 0.012, amount: clarity, extent: extent) }
    if dehaze != 0 { result = try dehazed(result, radius: long * 0.02, extent: extent) }
    if noiseReduction > 0 {
      let f = CIFilter.noiseReduction()
      f.inputImage = result.clampedToExtent()
      f.noiseLevel = noiseReduction / 100 * 0.06
      f.sharpness = 0.4
      result = try output(f).cropped(to: extent)
    }
    if colorNoiseReduction > 0 {
      // The blurred image's colour under the original's luminance: chroma
      // speckle goes, edges and detail — which live in luminance — stay.
      let blur = CIFilter.gaussianBlur()
      blur.inputImage = result.clampedToExtent()
      blur.radius = Float(max(1, 6 * scale))
      let color = CIFilter.colorBlendMode()
      color.inputImage = try output(blur).cropped(to: extent)
      color.backgroundImage = result
      result = try mix(result, try output(color), colorNoiseReduction / 100)
    }
    if sharpness > 0 {
      let f = CIFilter.sharpenLuminance()
      f.inputImage = result.clampedToExtent()
      f.sharpness = sharpness / 100 * 1.5
      f.radius = Float(max(0.5, 1.69 * scale))
      result = try output(f).cropped(to: extent)
    }
    // Last, so sharpening does not sharpen the grain.
    if grain > 0 { result = try grained(result, scale: scale, extent: extent) }
    return result
  }
  /// The colour temperature a `temperature` value stands for, given the photo's
  /// own: the as-shot white balance of a RAW, or 6500 K for a photo without one.
  /// Warmer reads as a higher number, as in Lightroom: declaring the light bluer
  /// is what warms the picture.
  public static func kelvin(_ temperature: Float, base: Double) -> Double {
    base * pow(2, Double(temperature) / 100 * 0.6)
  }
  /// The `temperature` that shows as `kelvin`, the inverse of `kelvin(_:base:)`.
  public static func temperature(kelvin: Double, base: Double) -> Float {
    Float(log2(kelvin / base) / 0.6 * 100)
  }
  /// Grain as a grey noise layer soft-lit over the photo: soft light leaves black
  /// and white nearly alone and moves the midtones most, where film grain shows.
  /// Its size is in pixels of the original, so the preview shows it as coarse as
  /// the saved copy will have it.
  private func grained(_ image: CIImage, scale: CGFloat, extent: CGRect) throws -> CIImage {
    guard let noise = CIFilter.randomGenerator().outputImage else { return image }
    let pixels = CGFloat(1 + Double(grainSize) / 100 * 3) * max(scale, 0.05)
    let amount = CGFloat(grain) / 100 * 0.35
    // One channel of the noise, centred on mid grey, spread by the amount.
    let grey = CIFilter.colorMatrix()
    grey.inputImage = noise
    grey.rVector = CIVector(x: amount, y: 0, z: 0, w: 0)
    grey.gVector = CIVector(x: amount, y: 0, z: 0, w: 0)
    grey.bVector = CIVector(x: amount, y: 0, z: 0, w: 0)
    grey.aVector = CIVector(x: 0, y: 0, z: 0, w: 0)
    grey.biasVector = CIVector(x: 0.5 - amount / 2, y: 0.5 - amount / 2, z: 0.5 - amount / 2, w: 1)
    var layer = try output(grey).transformed(by: CGAffineTransform(scaleX: pixels, y: pixels))
    // A touch of blur, so the grain is round rather than square pixels.
    let soften = CIFilter.gaussianBlur()
    soften.inputImage = layer
    soften.radius = Float(pixels * 0.5)
    layer = try output(soften).cropped(to: extent)
    let blend = CIFilter.softLightBlendMode()
    blend.inputImage = layer
    blend.backgroundImage = image
    return try output(blend).cropped(to: extent)
  }

  /// Brightening pushes the top of the range past white, and clipping it there
  /// turned a bright cloud into a flat white patch with a hard edge. Above a knee
  /// the linear values are eased into what is left below 1 instead, so what was
  /// the brightest still reaches white and everything under it keeps its steps.
  /// The knee sits where the ease-out starts at the same slope as the straight
  /// part, or at a quarter for large pushes.
  private func shoulder(_ image: CIImage, peak: CGFloat) throws -> CIImage {
    let knee = max(0.25, 2 - peak)
    let samples = 256
    var values = [Float]()
    values.reserveCapacity(samples * 3)
    for i in 0..<samples {
      let x = peak * CGFloat(i) / CGFloat(samples - 1)
      var y = x
      if x > knee {
        let t = (x - knee) / (peak - knee)
        y = knee + (1 - knee) * (1 - (1 - t) * (1 - t))
      }
      values += [Float(y), Float(y), Float(y)]
    }
    let f = CIFilter.colorCurves()
    f.inputImage = image
    f.curvesData = values.withUnsafeBufferPointer { Data(buffer: $0) }
    f.curvesDomain = CIVector(x: 0, y: peak)
    f.colorSpace = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
    return try output(f)
  }
  /// Unsharp masking at `radius` for positive amounts; for negative ones the
  /// blurred image mixed in, since unsharp masking ignores a negative intensity.
  private func localContrast(_ image: CIImage, radius: CGFloat, amount: Float, extent: CGRect) throws -> CIImage {
    if amount > 0 {
      let f = CIFilter.unsharpMask()
      f.inputImage = image.clampedToExtent()
      f.radius = Float(radius)
      f.intensity = amount / 100 * 0.6
      return try output(f).cropped(to: extent)
    }
    let blur = CIFilter.gaussianBlur()
    blur.inputImage = image.clampedToExtent()
    blur.radius = Float(radius)
    return try mix(image, try output(blur).cropped(to: extent), -amount / 100 * 0.5)
  }
  /// A dark-channel estimate: haze is what lifts even a pixel's darkest channel,
  /// so the blurred minimum of r, g and b stands for it and is taken back out,
  /// `(I − aD) / (1 − aD)`. Negative amounts lay a pale veil over the photo.
  private func dehazed(_ image: CIImage, radius: CGFloat, extent: CGRect) throws -> CIImage {
    let amount = CGFloat(dehaze / 100)
    if amount < 0 {
      let veil = CIImage(color: CIColor(red: 0.75, green: 0.77, blue: 0.8)).cropped(to: extent)
      return try mix(image, veil, Float(-amount) * 0.4)
    }
    let minimum = CIFilter.minimumComponent()
    minimum.inputImage = image
    let blur = CIFilter.gaussianBlur()
    blur.inputImage = try output(minimum).clampedToExtent()
    blur.radius = Float(radius)
    let dark = try output(blur).cropped(to: extent)
    func scaled(_ input: CIImage, by k: CGFloat, plus bias: CGFloat) throws -> CIImage {
      let f = CIFilter.colorMatrix()
      f.inputImage = input
      f.rVector = CIVector(x: k, y: 0, z: 0, w: 0)
      f.gVector = CIVector(x: 0, y: k, z: 0, w: 0)
      f.bVector = CIVector(x: 0, y: 0, z: k, w: 0)
      f.biasVector = CIVector(x: bias, y: bias, z: bias, w: 0)
      return try output(f)
    }
    let haze = try scaled(dark, by: amount * 0.8, plus: 0)
    let subtract = CIFilter.subtractBlendMode()
    subtract.inputImage = haze
    subtract.backgroundImage = image
    let divide = CIFilter.divideBlendMode()
    divide.inputImage = try scaled(dark, by: -amount * 0.8, plus: 1)
    divide.backgroundImage = try output(subtract)
    // The veil also costs colour, so some of it is given back.
    let saturate = CIFilter.colorControls()
    saturate.inputImage = try output(divide)
    saturate.saturation = Float(1 + amount * 0.15)
    return try output(saturate).cropped(to: extent)
  }
  private func mix(_ a: CIImage, _ b: CIImage, _ t: Float) throws -> CIImage {
    let f = CIFilter.dissolveTransition()
    f.inputImage = a
    f.targetImage = b
    f.time = t
    return try output(f)
  }

  // MARK: The colour LUT

  static let cubeSize = 41
  /// Linear value the cube's top input stands for.
  static let headroom = 2.0
  /// Everything the cube depends on; exposure, white balance and the effects are
  /// not in it, so moving those does not rebuild it.
  struct CubeKey: Equatable {
    var contrast, highlights, shadows, whites, blacks, vibrance, saturation: Float
    var curve, lumaCurve, redCurve, greenCurve, blueCurve: [CurvePoint]
    var hsl: [HSL], grading: [Tone]
  }
  var cubeKey: CubeKey {
    CubeKey(
      contrast: contrast, highlights: highlights, shadows: shadows, whites: whites, blacks: blacks,
      vibrance: vibrance, saturation: saturation, curve: PointCurve.canonical(curve), lumaCurve: PointCurve.canonical(lumaCurve),
      redCurve: PointCurve.canonical(redCurve), greenCurve: PointCurve.canonical(greenCurve),
      blueCurve: PointCurve.canonical(blueCurve), hsl: hsl, grading: grading)
  }
  private static let neutralCube = ColorGrade().cubeKey
  private static let cache = CubeCache()
  /// Nil when the cube would be the identity.
  func cubeData() -> Data? {
    let key = cubeKey
    guard key != Self.neutralCube else { return nil }
    return Self.cache.data(for: key) { Self.cube(key, size: Self.cubeSize) }
  }
  /// The five tone sliders as a function of perceived luminance, headroom included.
  static func toneCurve(_ key: CubeKey) -> ToneCurve {
    ToneCurve(
      contrast: key.contrast, highlights: key.highlights, shadows: key.shadows, whites: key.whites,
      blacks: key.blacks, headroom: Transfer.encode(headroom))
  }
  /// A size³ RGBA float cube over sRGB-encoded input that stands for linear
  /// 0...`headroom`. Per colour: its luminance is tone-mapped in perceived
  /// brightness and the colour scaled to it (hue kept, gamut kept), then the
  /// point curve per channel, then saturation, HSL and grading.
  static func cube(_ key: CubeKey, size: Int) -> Data {
    let tone = toneCurve(key)
    let top = Transfer.encode(headroom)
    // The tone curve sampled once; every colour looks it up.
    let samples = 4096
    let table = (0...samples).map { tone(top * Double($0) / Double(samples)) }
    func toned(_ p: Double) -> Double {
      let x = min(1, max(0, p / top)) * Double(samples)
      let i = min(samples - 1, Int(x))
      return table[i] + (table[i + 1] - table[i]) * (x - Double(i))
    }
    let point = MonotoneCurve(xs: key.curve.map { Double($0.x) }, ys: key.curve.map { Double($0.y) })
    // Compose and sample once per edit, not once per cube node. Lookup cost is
    // constant even when all four curves have the maximum number of anchors.
    let channelPoints = [key.redCurve, key.greenCurve, key.blueCurve]
    let curves = channelPoints.map { points -> SampledFunction? in
      guard key.curve != CurvePoint.linear || points != CurvePoint.linear else { return nil }
      let channel = MonotoneCurve(xs: points.map { Double($0.x) }, ys: points.map { Double($0.y) })
      return SampledFunction({ channel(point($0)) }, over: 0...1, samples: 4096)
    }
    let lumaFunction = curveFunction(key.lumaCurve)
    let lumaTable = key.lumaCurve == CurvePoint.linear ? nil
      : SampledFunction(lumaFunction, over: 0...1, samples: 4096)
    let neutralColour = key.vibrance == 0 && key.saturation == 0 && key.hsl.allSatisfy(\.isNeutral)
      && !key.grading.contains(where: { $0.saturation > 0 })
    // The transfer function looked up rather than computed: a rebuild runs it
    // five times per node, and a slider drag rebuilds on every move.
    let encodeTable = SampledFunction(Transfer.encode, over: 0...headroom, samples: 16384)
    let decodeTable = SampledFunction(Transfer.decode, over: 0...1, samples: 4096)
    let step = 1 / Double(size - 1)
    let axis = (0..<size).map { Transfer.decode(Double($0) * step) * headroom }
    var values = [Float]()
    values.reserveCapacity(size * size * size * 4)
    for b in 0..<size {
      for g in 0..<size {
        for r in 0..<size {
          let (lr, lg, lb) = (axis[r], axis[g], axis[b])
          let l = Transfer.luminance(lr, lg, lb)
          let target = decodeTable(toned(encodeTable(l)))
          let (sr, sg, sb) = scaled(lr, lg, lb, from: l, to: target)
          var (er, eg, eb) = (encodeTable(sr), encodeTable(sg), encodeTable(sb))
          er = curves[0]?(er) ?? er
          eg = curves[1]?(eg) ?? eg
          eb = curves[2]?(eb) ?? eb
          if let lumaTable {
            let (cr, cg, cb) = (decodeTable(er), decodeTable(eg), decodeTable(eb))
            let luminance = Transfer.luminance(cr, cg, cb)
            let target = decodeTable(lumaTable(encodeTable(luminance)))
            let adjusted = scaled(cr, cg, cb, from: luminance, to: target)
            (er, eg, eb) = (encodeTable(adjusted.0), encodeTable(adjusted.1), encodeTable(adjusted.2))
          }
          if !neutralColour { (er, eg, eb) = colour(er, eg, eb, key) }
          values += [Float(min(1, max(0, er))), Float(min(1, max(0, eg))), Float(min(1, max(0, eb))), 1]
        }
      }
    }
    return values.withUnsafeBufferPointer { Data(buffer: $0) }
  }
  /// Saturation, HSL and grading for one already tone-mapped colour.
  static func colour(_ r: Double, _ g: Double, _ b: Double, _ key: CubeKey) -> (Double, Double, Double) {
    var (h, s, l) = toHSL(r, g, b)
    if key.vibrance != 0 {
      // Most on dull colours, least on vivid ones, half on skin's reds and oranges.
      let skin = (h < 50 || h > 340) ? 0.5 : 1
      s *= 1 + Double(key.vibrance) / 100 * (1 - s) * skin
    }
    s *= 1 + Double(key.saturation) / 100
    let w = weights(hue: h)
    var shift = 0.0, sat = 0.0, lum = 0.0
    for (index, band) in key.hsl.enumerated() where w[index] > 0 {
      shift += w[index] * Double(band.hue) / 100
      sat += w[index] * Double(band.saturation) / 100
      lum += w[index] * Double(band.luminance) / 100
    }
    s = min(1, max(0, s * (1 + sat)))
    // Grey has no hue, so luminance moves are scaled by saturation.
    let amount = lum * 0.5 * s
    l = min(1, max(0, amount > 0 ? l + (1 - l) * amount : l * (1 + amount)))
    var (nr, ng, nb) = fromHSL(h + shift * 30, s, l)
    if key.grading.contains(where: { $0.saturation > 0 }) {
      let luma = 0.2126 * nr + 0.7152 * ng + 0.0722 * nb
      let zone = [(1 - luma) * (1 - luma), 0, luma * luma]
      let weights = [zone[0], max(0, 1 - zone[0] - zone[2]), zone[2]]
      for (tone, weight) in zip(key.grading, weights) where tone.saturation > 0 {
        // The hue's own colour, less its luminance, so grading tints without
        // brightening or darkening.
        let (tr, tg, tb) = fromHSL(Double(tone.hue), 1, 0.5)
        let tl = 0.2126 * tr + 0.7152 * tg + 0.0722 * tb
        let k = weight * Double(tone.saturation) / 100 * 0.25
        nr += k * (tr - tl)
        ng += k * (tg - tl)
        nb += k * (tb - tl)
      }
    }
    return (min(1, max(0, nr)), min(1, max(0, ng)), min(1, max(0, nb)))
  }

  /// The point curve alone, for drawing it: the same interpolation the render uses.
  public static func curveFunction(_ points: [CurvePoint]) -> (Double) -> Double {
    let curve = MonotoneCurve(xs: points.map { Double($0.x) }, ys: points.map { Double($0.y) })
    return { min(1, max(0, curve($0))) }
  }
  /// Each colour's hue is shared between the two bands whose centres it lies
  /// between, in proportion to how close it is to each, so neighbouring bands
  /// blend instead of meeting at a seam. The weights of a hue always sum to 1.
  static func weights(hue: Double) -> [Double] {
    let centres = Band.allCases.map(\.centre)
    var weights = [Double](repeating: 0, count: centres.count)
    let h = (hue.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
    for index in centres.indices {
      let next = (index + 1) % centres.count
      let start = centres[index]
      let end = next == 0 ? 360 : centres[next]
      guard h >= start, h < end else { continue }
      let t = (h - start) / (end - start)
      weights[index] = 1 - t
      weights[next] += t
    }
    return weights
  }
  static func toHSL(_ r: Double, _ g: Double, _ b: Double) -> (Double, Double, Double) {
    let maxV = max(r, g, b), minV = min(r, g, b)
    let l = (maxV + minV) / 2
    let d = maxV - minV
    guard d > 1e-9 else { return (0, 0, l) }
    let s = d / (1 - abs(2 * l - 1))
    var h: Double
    if maxV == r { h = ((g - b) / d).truncatingRemainder(dividingBy: 6) }
    else if maxV == g { h = (b - r) / d + 2 }
    else { h = (r - g) / d + 4 }
    h *= 60
    if h < 0 { h += 360 }
    return (h, min(1, s), l)
  }
  static func fromHSL(_ h: Double, _ s: Double, _ l: Double) -> (Double, Double, Double) {
    let c = (1 - abs(2 * l - 1)) * s
    let hue = (h.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360) / 60
    let x = c * (1 - abs(hue.truncatingRemainder(dividingBy: 2) - 1))
    let (r, g, b): (Double, Double, Double)
    switch hue {
    case ..<1: (r, g, b) = (c, x, 0)
    case ..<2: (r, g, b) = (x, c, 0)
    case ..<3: (r, g, b) = (0, c, x)
    case ..<4: (r, g, b) = (0, x, c)
    case ..<5: (r, g, b) = (x, 0, c)
    default: (r, g, b) = (c, 0, x)
    }
    let m = l - c / 2
    return (r + m, g + m, b + m)
  }
}

/// The last cube built. A slider drag changes one value many times in a row, and
/// only the tone and colour values rebuild the cube; moving exposure or clarity
/// reuses it.
final class CubeCache: @unchecked Sendable {
  private let lock = NSLock()
  private var last: (ColorGrade.CubeKey, Data)?
  func data(for key: ColorGrade.CubeKey, build: () -> Data) -> Data {
    lock.lock()
    if let last, last.0 == key {
      lock.unlock()
      return last.1
    }
    lock.unlock()
    let data = build()
    lock.lock()
    last = (key, data)
    lock.unlock()
    return data
  }
}
