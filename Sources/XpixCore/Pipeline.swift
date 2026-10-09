import CoreImage
import CoreImage.CIFilterBuiltins
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XpixConfig

public struct XpixError: Error, LocalizedError {
  public let message: String
  public init(_ message: String) { self.message = message }
  public var errorDescription: String? { message }
}
public struct RAWOptions {
  /// `neutral` is the CLI's flat starting point for grading; `standard` is Apple's
  /// own rendering, which is what the app shows while browsing and editing.
  public enum Rendering { case neutral, standard }
  public var rendering: Rendering = .neutral
  public var exposure: Float = 0
  public var temperature: Float?
  public var tint: Float?
  public var luminanceNoiseReduction: Float?
  public var colorNoiseReduction: Float?
  public var sharpness: Float?
  public var detail: Float?
  public var contrast: Float?
  public init() {}
}
/// A native Core Image operation. New tools add operations without replacing the decoder/backend.
public protocol ImageOperation {
  func apply(to image: CIImage) throws -> CIImage
}
public struct ImageDocument {
  public var image: CIImage
  public let metadata: Metadata
  public let isRAW: Bool
  public let source: URL
  public let warnings: [String]
}
public final class Pipeline {
  public enum WritePolicy { case replaceExisting, createNew }
  public let context: CIContext
  public static let outputColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
  public init(software: Bool = false) {
    context = CIContext(options: [
      .workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!,
      .workingFormat: CIFormat.RGBAf, .cacheIntermediates: false, .useSoftwareRenderer: software,
    ])
  }
  public static func isRAW(_ url: URL) -> Bool {
    if let type = UTType(filenameExtension: url.pathExtension), type.conforms(to: .rawImage) {
      return true
    }
    return ["arw", "rw2", "raf", "dng", "cr2", "cr3", "nef", "nrw", "orf", "pef", "srw"].contains(
      url.pathExtension.lowercased())
  }
  public func open(_ url: URL, raw options: RAWOptions = RAWOptions()) throws -> ImageDocument {
    guard FileManager.default.isReadableFile(atPath: url.path) else {
      throw XpixError("无法读取图像：\(url.path)")
    }
    let image: CIImage
    let metadata: Metadata
    let isRAW = Self.isRAW(url)
    if isRAW {
      guard let raw = CIRAWFilter(imageURL: url) else {
        throw XpixError("Apple RAW 不支持此文件或拍摄模式：\(url.lastPathComponent)")
      }
      if options.rendering == .neutral {
        raw.boostAmount = 0
        raw.boostShadowAmount = 0
        if raw.isLocalToneMapSupported { raw.localToneMapAmount = 0 }
        raw.isGamutMappingEnabled = false
      }
      raw.isDraftModeEnabled = false
      raw.exposure = options.exposure
      if let v = options.temperature { raw.neutralTemperature = v }
      if let v = options.tint { raw.neutralTint = v }
      func supported(_ support: Bool, _ name: String) throws {
        if !support { throw XpixError("此 RAW 不支持 \(name)") }
      }
      if let v = options.luminanceNoiseReduction {
        try supported(raw.isLuminanceNoiseReductionSupported, "luminance noise reduction")
        raw.luminanceNoiseReductionAmount = v
      }
      if let v = options.colorNoiseReduction {
        try supported(raw.isColorNoiseReductionSupported, "color noise reduction")
        raw.colorNoiseReductionAmount = v
      }
      if let v = options.sharpness {
        try supported(raw.isSharpnessSupported, "sharpness")
        raw.sharpnessAmount = v
      }
      if let v = options.detail {
        try supported(raw.isDetailSupported, "detail")
        raw.detailAmount = v
      }
      if let v = options.contrast {
        try supported(raw.isContrastSupported, "contrast")
        raw.contrastAmount = v
      }
      guard let decoded = raw.outputImage else {
        throw XpixError("RAW 解码失败：\(url.lastPathComponent)")
      }
      image = decoded  // CIRAWFilter already applies EXIF orientation.
      metadata = Metadata(properties: raw.properties as? [String: Any] ?? [:], url: url)
    } else {
      guard let decoded = CIImage(contentsOf: url, options: [.applyOrientationProperty: true])
      else { throw XpixError("无法解码图像：\(url.lastPathComponent)") }
      image = decoded
      metadata = try Metadata.read(url)
    }
    guard image.extent.width > 0, image.extent.height > 0, !image.extent.isInfinite else {
      throw XpixError("图像尺寸无效")
    }
    var warnings: [String] = []
    if isRAW, metadata.variables["Model"] == "ILCE-7M4", metadata.variables["Width"] == "3504" {
      warnings.append("本机已在同型号/尺寸的 Sony RAW 中复现 Apple 解码边缘异常，请检查输出；未自动裁边。")
    }
    return ImageDocument(
      image: Self.normalized(image), metadata: metadata, isRAW: isRAW, source: url,
      warnings: warnings)
  }
  public static func normalized(_ image: CIImage) -> CIImage {
    image.transformed(
      by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
  }
  public func apply(_ operations: [any ImageOperation], to document: inout ImageDocument) throws {
    for operation in operations { document.image = try operation.apply(to: document.image) }
  }
  public static func outputURL(
    input: URL, output: String?, suffix: String, configuration: Configuration
  ) throws -> URL {
    if let output, !output.isEmpty { return URL(fileURLWithPath: output) }
    let inputExtension = input.pathExtension.lowercased()
    let format = configuration.output.format
    let ext =
      format == "auto"
      ? (["jpg", "jpeg", "png", "webp", "tif", "tiff"].contains(inputExtension) ? input.pathExtension : "jpg")
      : (format == "jpeg" ? "jpg" : format)
    return input.deletingLastPathComponent().appendingPathComponent(
      input.deletingPathExtension().lastPathComponent + suffix
    ).appendingPathExtension(ext)
  }
  public func write(_ document: ImageDocument, to url: URL, configuration: Configuration,
                    policy: WritePolicy = .replaceExisting) throws {
    try configuration.validate()
    guard
      url.resolvingSymlinksInPath().standardizedFileURL
        != document.source.resolvingSymlinksInPath().standardizedFileURL
    else { throw XpixError("输出不能覆盖输入文件") }
    let ext = url.pathExtension.lowercased()
    guard ["jpg", "jpeg", "png", "webp", "tif", "tiff"].contains(ext) else { throw XpixError("输出扩展名必须是 jpg/jpeg/png/webp/tiff") }
    guard configuration.output.bitDepth == 8 || ["png", "tif", "tiff"].contains(ext) else {
      throw XpixError("16 位输出需要 PNG 或 TIFF 格式")
    }
    let configured = configuration.output.format
    let family = ["jpeg": "jpg", "jpg": "jpg", "png": "png", "webp": "webp", "tif": "tiff", "tiff": "tiff"]
    if configured != "auto" && family[configured] != family[ext] {
      throw XpixError("输出扩展名与 output.format 冲突")
    }
    let bounds = document.image.extent.integral
    // One final rasterization, solely at export; all operations before this are lazy CIImage recipes.
    guard
      let cg = context.createCGImage(
        document.image, from: bounds, format: configuration.output.bitDepth == 16 ? .RGBA16 : .RGBA8,
        colorSpace: Self.colorSpace(configuration.output.colorSpace))
    else { throw XpixError("Core Image 渲染失败") }
    let temp = url.deletingLastPathComponent().appendingPathComponent(
      ".xpix-\(UUID().uuidString).\(ext)")
    defer { try? FileManager.default.removeItem(at: temp) }
    if ext == "webp" {
      let properties = document.metadata.exportProperties(width: cg.width, height: cg.height, sRGB: configuration.output.colorSpace == "srgb")
      try WebPEncoder.encode(cg, quality: configuration.output.quality, properties: properties).write(to: temp)
      try commit(temp, to: url, policy: policy)
      return
    }
    guard
      let destination = CGImageDestinationCreateWithURL(
        temp as CFURL, (ext == "png" ? UTType.png.identifier : (["tif", "tiff"].contains(ext) ? UTType.tiff.identifier : UTType.jpeg.identifier)) as CFString,
        1, nil)
    else { throw XpixError("不能创建输出：\(url.path)") }
    var properties = document.metadata.exportProperties(width: cg.width, height: cg.height, sRGB: configuration.output.colorSpace == "srgb")
    properties[kCGImageDestinationLossyCompressionQuality as String] =
      Double(configuration.output.quality) / 100
    CGImageDestinationAddImage(destination, cg, properties as CFDictionary)
    guard CGImageDestinationFinalize(destination) else { throw XpixError("图像编码失败") }
    try commit(temp, to: url, policy: policy)
  }
  public static func colorSpace(_ name: String) -> CGColorSpace {
    let profile = name == "display-p3" ? CGColorSpace.displayP3 : (name == "adobe-rgb" ? CGColorSpace.adobeRGB1998 : CGColorSpace.sRGB)
    return CGColorSpace(name: profile)!
  }
  private func commit(_ temporary: URL, to destination: URL, policy: WritePolicy) throws {
    // Both paths are in the same directory. RENAME_EXCL closes the race between
    // choosing a free filename and publishing the complete encoded image.
    let result = policy == .createNew
      ? renamex_np(temporary.path, destination.path, UInt32(RENAME_EXCL))
      : rename(temporary.path, destination.path)
    guard result == 0 else {
      throw XpixError("保存失败：\(String(cString: strerror(errno)))")
    }
  }
}

public struct Crop: ImageOperation {
  public let x: Int, y: Int, width: Int, height: Int
  public init(x: Int, y: Int, width: Int, height: Int) {
    self.x = x
    self.y = y
    self.width = width
    self.height = height
  }
  public func apply(to image: CIImage) throws -> CIImage {
    guard x >= 0, y >= 0, width > 0, height > 0 else { throw XpixError("裁剪坐标必须非负，尺寸必须大于 0") }
    let e = image.extent
    let rect = CGRect(
      x: e.minX + CGFloat(x), y: e.maxY - CGFloat(y) - CGFloat(height), width: CGFloat(width),
      height: CGFloat(height)
    ).intersection(e)
    guard !rect.isEmpty, !rect.isNull else { throw XpixError("裁剪区域在图像之外") }
    return Pipeline.normalized(image.cropped(to: rect))
  }
}
public struct Resize: ImageOperation {
  public let width: Int, height: Int
  public let keepRatio: Bool
  public init(width: Int, height: Int, keepRatio: Bool = true) {
    self.width = width
    self.height = height
    self.keepRatio = keepRatio
  }
  public func apply(to image: CIImage) throws -> CIImage {
    guard width >= 0, height >= 0, width > 0 || height > 0 else {
      throw XpixError("至少指定一个大于 0 的尺寸")
    }
    let e = image.extent
    var w = width > 0 ? CGFloat(width) : e.width * CGFloat(height) / e.height
    var h = height > 0 ? CGFloat(height) : e.height * CGFloat(width) / e.width
    if keepRatio && width > 0 && height > 0 {
      let factor = min(w / e.width, h / e.height, 1)
      w = e.width * factor
      h = e.height * factor
    }
    w = max(1, w.rounded())
    h = max(1, h.rounded())
    let f = CIFilter.lanczosScaleTransform()
    f.inputImage = Pipeline.normalized(image)
    f.scale = Float(h / e.height)
    f.aspectRatio = Float((w / e.width) / (h / e.height))
    guard let result = f.outputImage else { throw XpixError("缩放失败") }
    return result.cropped(to: CGRect(x: 0, y: 0, width: w, height: h))
  }
}
