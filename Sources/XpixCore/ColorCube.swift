import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation

/// An extensibility point for external .cube looks, sampled by the native GPU filter.
public struct ColorCube: ImageOperation {
  public let dimension: Int
  public let data: Data
  public var domainMin: [CGFloat] = [0, 0, 0]
  public var domainMax: [CGFloat] = [1, 1, 1]
  public static func generated(
    dimension: Int, transform: (Float, Float, Float) -> (Float, Float, Float)
  ) -> ColorCube {
    precondition((2...64).contains(dimension))
    var values = [Float]()
    values.reserveCapacity(dimension * dimension * dimension * 4)
    for b in 0..<dimension {
      for g in 0..<dimension {
        for r in 0..<dimension {
          let (rr, gg, bb) = transform(
            Float(r) / Float(dimension - 1), Float(g) / Float(dimension - 1),
            Float(b) / Float(dimension - 1))
          values += [rr, gg, bb, 1]
        }
      }
    }
    return ColorCube(dimension: dimension, data: values.withUnsafeBytes { Data($0) })
  }
  public static func read(_ url: URL) throws -> ColorCube {
    let text = try String(contentsOf: url, encoding: .utf8)
    var dimension: Int?
    var values = [Float]()
    var low: [CGFloat] = [0, 0, 0]
    var high: [CGFloat] = [1, 1, 1]
    for line in text.components(separatedBy: .newlines) {
      let parts = line.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)[0]
        .split(whereSeparator: { $0.isWhitespace }).map(String.init)
      guard let head = parts.first else { continue }
      if head == "TITLE" { continue }
      if head == "LUT_3D_SIZE" {
        guard parts.count == 2, dimension == nil, let n = Int(parts[1]), (2...64).contains(n) else {
          throw XpixError("无效 LUT_3D_SIZE（2...64）")
        }
        dimension = n
        continue
      }
      if head == "DOMAIN_MIN" || head == "DOMAIN_MAX" {
        let v = parts.dropFirst().compactMap(Double.init)
        guard v.count == 3, v.allSatisfy({ $0.isFinite }) else { throw XpixError("无效 LUT domain") }
        if head == "DOMAIN_MIN" {
          low = v.map { CGFloat($0) }
        } else {
          high = v.map { CGFloat($0) }
        }
        continue
      }
      let v = parts.compactMap(Float.init)
      guard let n = dimension, v.count == 3, v.allSatisfy({ $0.isFinite }),
        values.count < n * n * n * 4
      else { throw XpixError("无效或不支持的 .cube 数据（仅支持 3D LUT）") }
      values += v + [1]
    }
    guard let n = dimension, values.count == n * n * n * 4, zip(low, high).allSatisfy({ $0 < $1 })
    else { throw XpixError("LUT 数据数量或 domain 不匹配") }
    var result = ColorCube(dimension: n, data: values.withUnsafeBytes { Data($0) })
    result.domainMin = low
    result.domainMax = high
    return result
  }
  public func apply(to image: CIImage) throws -> CIImage {
    let normalize = CIFilter.colorMatrix()
    normalize.inputImage = image
    let s = zip(domainMin, domainMax).map { 1 / ($1 - $0) }
    normalize.rVector = CIVector(x: s[0], y: 0, z: 0, w: 0)
    normalize.gVector = CIVector(x: 0, y: s[1], z: 0, w: 0)
    normalize.bVector = CIVector(x: 0, y: 0, z: s[2], w: 0)
    normalize.biasVector = CIVector(
      x: -domainMin[0] * s[0], y: -domainMin[1] * s[1], z: -domainMin[2] * s[2], w: 0)
    let f = CIFilter.colorCubeWithColorSpace()
    f.inputImage = try output(normalize)
    f.cubeDimension = Float(dimension)
    f.cubeData = data
    f.colorSpace = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)
    return try output(f)
  }
}
