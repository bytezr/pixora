import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation

public struct Adjustment: ImageOperation {
  public var brightness: Float = 0, contrast: Float = 0, saturation: Float = 0, exposure: Float = 0
  public var sharpen: Float = 0, gamma: Float = 1, temperature: Float = 6500, dehaze: Float = 0
  public init() {}
  public func validate() throws {
    for (name, v, range) in [
      ("brightness", brightness, Float(-100)...100), ("contrast", contrast, -100...100),
      ("saturation", saturation, -100...100), ("exposure", exposure, -100...100),
      ("sharpen", sharpen, 0...100), ("gamma", gamma, 0.1...3),
      ("temperature", temperature, 2000...10000), ("dehaze", dehaze, 0...100),
    ] {
      guard v.isFinite, range.contains(v) else { throw XpixError("\(name) 超出范围 \(range)") }
    }
  }
  public func apply(to image: CIImage) throws -> CIImage {
    try validate()
    var result = image
    if dehaze > 0 {
      // Deliberately a contrast/vibrance approximation, not physical atmospheric inversion.
      let f = CIFilter.colorControls()
      f.inputImage = result
      f.contrast = 1 + dehaze / 250
      f.saturation = 1 + dehaze / 500
      f.brightness = -dehaze / 2000
      result = try output(f)
    }
    if temperature != 6500 { result = try whiteBalance(result, kelvin: temperature) }
    if exposure != 0 {
      let f = CIFilter.exposureAdjust()
      f.inputImage = result
      f.ev = exposure / 25
      result = try output(f)
    }
    // Preserve the CLI's brightness → contrast → saturation order. Each remains lazy;
    // Core Image can fuse these without introducing intermediate 8-bit images.
    if brightness != 0 {
      let f = CIFilter.colorControls()
      f.inputImage = result
      f.brightness = brightness / 100
      result = try output(f)
    }
    if contrast != 0 {
      let f = CIFilter.colorControls()
      f.inputImage = result
      f.contrast = 1 + contrast / 100
      result = try output(f)
    }
    if saturation != 0 {
      let f = CIFilter.colorControls()
      f.inputImage = result
      f.saturation = 1 + saturation / 100
      result = try output(f)
    }
    if gamma != 1 {
      let f = CIFilter.gammaAdjust()
      f.inputImage = result
      f.power = 1 / gamma
      result = try output(f)
    }
    if sharpen > 0 {
      let f = CIFilter.sharpenLuminance()
      f.inputImage = result.clampedToExtent()
      f.sharpness = sharpen / 100
      result = try output(f).cropped(to: image.extent)
    }
    return result
  }
}
func output(_ filter: CIFilter) throws -> CIImage {
  guard let image = filter.outputImage else { throw XpixError("Core Image 滤镜失败：\(filter.name)") }
  return image
}
func whiteBalance(_ image: CIImage, kelvin: Float) throws -> CIImage {
  let f = CIFilter.temperatureAndTint()
  f.inputImage = image
  f.neutral = CIVector(x: 6500, y: 0)
  f.targetNeutral = CIVector(x: CGFloat(kelvin), y: 0)
  return try output(f)
}
