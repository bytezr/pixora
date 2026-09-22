import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation

/// Versioned artistic recipes. Parameters are recalibrated for Core Image, not copied from Go.
public struct FilmSimulation: ImageOperation {
  public let key: String, name: String
  public let temperature: Float, redShift: Float, blueShift: Float, highlight: Float, shadow: Float
  public let vibrance: Float, saturation: Float, clarity: Float, sharpness: Float, noise: Float
  public let grain: Float, grainSize: CGFloat, chrome: Float, chromeBlue: Float, ev: Float
  public var applyWhiteBalance = true
  public var applyExposure = true
  public static let presets: [FilmSimulation] = [
    .init(
      key: "NN", name: "Nostalgic Neg 怀旧负片", temperature: 5800, redShift: -3, blueShift: -3,
      highlight: 0.62, shadow: 0.10, vibrance: 0.22, saturation: 1.02, clarity: -0.10, sharpness: 0,
      noise: 0.008, grain: 0.07, grainSize: 2, chrome: 0.08, chromeBlue: 0.08, ev: 0),
    .init(
      key: "NEG", name: "Reala Ace 富士负片", temperature: 5000, redShift: 0, blueShift: -2,
      highlight: 0.78, shadow: 0.18, vibrance: 0.14, saturation: 1.00, clarity: -0.08, sharpness: 0,
      noise: 0.008, grain: 0.05, grainSize: 1, chrome: 0.16, chromeBlue: 0, ev: 0.3),
    .init(
      key: "NCG", name: "NC Green 胶片绿", temperature: 4900, redShift: -5, blueShift: -3,
      highlight: 0.85, shadow: 0.12, vibrance: 0.08, saturation: 1.00, clarity: -0.08, sharpness: 0,
      noise: 0.008, grain: 0.10, grainSize: 1, chrome: 0.16, chromeBlue: 0, ev: 0.3),
    .init(
      key: "VV", name: "Velvia 高饱和", temperature: 5500, redShift: 0, blueShift: 0, highlight: 0.85,
      shadow: 0.08, vibrance: 0.30, saturation: 1.18, clarity: 0.12, sharpness: 0.35, noise: 0.01,
      grain: 0, grainSize: 1, chrome: 0.18, chromeBlue: 0, ev: 0),
    .init(
      key: "VV2", name: "Velvia 富士", temperature: 6100, redShift: 0, blueShift: 2, highlight: 0.65,
      shadow: 0.24, vibrance: 0.30, saturation: 1.18, clarity: 0, sharpness: 0, noise: 0.035,
      grain: 0.05, grainSize: 1, chrome: 0, chromeBlue: 0.2, ev: 0.5),
  ]
  public static func named(_ key: String) throws -> FilmSimulation {
    guard let p = presets.first(where: { $0.key == key.uppercased() }) else {
      throw XpixError("未知预设 \(key)，可用：NN NEG NCG VV VV2")
    }
    return p
  }
  public func apply(to image: CIImage) throws -> CIImage {
    let extent = image.extent
    var r = image
    if applyWhiteBalance { r = try whiteBalance(r, kelvin: temperature) }
    let wb = CIFilter.colorMatrix()
    wb.inputImage = r
    // Normalized luminance so WB shifts don't act like accidental exposure changes.
    let red = CGFloat(1 + redShift * 0.012)
    let blue = CGFloat(1 + blueShift * 0.012)
    let norm = 0.2126 * red + 0.7152 + 0.0722 * blue
    wb.rVector = CIVector(x: red / norm, y: 0, z: 0, w: 0)
    wb.gVector = CIVector(x: 0, y: 1 / norm, z: 0, w: 0)
    wb.bVector = CIVector(x: 0, y: 0, z: blue / norm, w: 0)
    r = try output(wb)
    let tone = CIFilter.highlightShadowAdjust()
    tone.inputImage = r
    tone.highlightAmount = highlight
    tone.shadowAmount = shadow
    tone.radius = 0
    r = try output(tone)
    let color = CIFilter.colorControls()
    color.inputImage = r
    color.saturation = saturation
    r = try output(color)
    let vib = CIFilter.vibrance()
    vib.inputImage = r
    vib.amount = vibrance + chrome
    r = try output(vib)
    if clarity != 0 {
      let f = CIFilter.unsharpMask()
      f.inputImage = r.clampedToExtent()
      f.radius = 18
      f.intensity = clarity
      r = try output(f).cropped(to: extent)
    }
    if sharpness > 0 {
      let f = CIFilter.sharpenLuminance()
      f.inputImage = r.clampedToExtent()
      f.sharpness = sharpness
      r = try output(f).cropped(to: extent)
    }
    if noise > 0 {
      let f = CIFilter.noiseReduction()
      f.inputImage = r.clampedToExtent()
      f.noiseLevel = noise
      f.sharpness = 0
      r = try output(f).cropped(to: extent)
    }
    if chromeBlue > 0 {
      // A small native 3D color cube selects blue/cyan smoothly, rather than b > 100.
      let amount = chromeBlue
      let cube = ColorCube.generated(dimension: 16) { red, green, blue in
        let weight = max(0, blue - max(red, green * 0.75))
        let luminance = red * 0.2126 + green * 0.7152 + blue * 0.0722
        let factor = 1 + amount * weight
        return (
          luminance + (red - luminance) * factor, luminance + (green - luminance) * factor,
          luminance + (blue - luminance) * factor
        )
      }
      r = try cube.apply(to: r)
    }
    if grain > 0 {
      let random = CIFilter.randomGenerator()
      let mono = CIFilter.colorMatrix()
      mono.inputImage = try output(random).transformed(
        by: CGAffineTransform(scaleX: grainSize, y: grainSize)
      ).cropped(to: extent)
      let v = CIVector(x: 0.2126, y: 0.7152, z: 0.0722, w: 0)
      mono.rVector = v
      mono.gVector = v
      mono.bVector = v
      let overlay = CIFilter.overlayBlendMode()
      overlay.inputImage = try output(mono)
      overlay.backgroundImage = r
      let mask = CIFilter.colorMatrix()
      mask.inputImage = r
      let g = CGFloat(grain)
      let m = CIVector(x: -0.2126 * g * 0.75, y: -0.7152 * g * 0.75, z: -0.0722 * g * 0.75, w: 0)
      mask.rVector = m
      mask.gVector = m
      mask.bVector = m
      mask.biasVector = CIVector(x: g, y: g, z: g, w: 0)
      let blend = CIFilter.blendWithMask()
      blend.inputImage = try output(overlay)
      blend.backgroundImage = r
      blend.maskImage = try output(mask)
      r = try output(blend)
    }
    if applyExposure && ev != 0 {
      let f = CIFilter.exposureAdjust()
      f.inputImage = r
      f.ev = ev
      r = try output(f)
    }
    return r.cropped(to: extent)
  }
}
