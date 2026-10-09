import Foundation
import TOMLKit

public struct Configuration: Decodable, Sendable {
  public struct Watermark: Decodable, Sendable {
    public var fontSize: Double = 0.01
    public var position = "bottom-center"
    public var opacity = 0.7
    public var color = "#FFFFFF"
    public var margin = 160
    public var fontName = "Helvetica"
    /// A nudge away from the named position, as a fraction of the frame, in view
    /// orientation: x to the right, y downwards. It exists because a position
    /// picked by dragging the mark on a photo is not one of seven names, and
    /// rounding it to one of them would throw the aim away.
    public var offsetX: Double = 0
    public var offsetY: Double = 0
    /// The plate behind the text: a rounded, translucent slab that keeps a
    /// watermark legible over a busy photo, which naked text is not.
    public var plate = false
    public var plateColor = "#000000"
    public var plateOpacity = 0.35
    /// Both are relative so the plate scales with the photo: padding to the font
    /// size, corner radius to the plate's own short side — 1 makes a pill.
    public var platePadding = 0.6
    public var plateRadius = 1.0
    public init() {}
    enum CodingKeys: String, CodingKey {
      case fontSize = "font_size"
      case position, opacity, color, margin
      case fontName = "font_name"
      case offsetX = "offset_x"
      case offsetY = "offset_y"
      case plate
      case plateColor = "plate_color"
      case plateOpacity = "plate_opacity"
      case platePadding = "plate_padding"
      case plateRadius = "plate_radius"
    }
    public init(from decoder: Decoder) throws {
      self.init()
      let c = try decoder.container(keyedBy: CodingKeys.self)
      fontSize = try c.decodeIfPresent(Double.self, forKey: .fontSize) ?? fontSize
      position = try c.decodeIfPresent(String.self, forKey: .position) ?? position
      opacity = try c.decodeIfPresent(Double.self, forKey: .opacity) ?? opacity
      color = try c.decodeIfPresent(String.self, forKey: .color) ?? color
      margin = try c.decodeIfPresent(Int.self, forKey: .margin) ?? margin
      fontName = try c.decodeIfPresent(String.self, forKey: .fontName) ?? fontName
      offsetX = try c.decodeIfPresent(Double.self, forKey: .offsetX) ?? offsetX
      offsetY = try c.decodeIfPresent(Double.self, forKey: .offsetY) ?? offsetY
      plate = try c.decodeIfPresent(Bool.self, forKey: .plate) ?? plate
      plateColor = try c.decodeIfPresent(String.self, forKey: .plateColor) ?? plateColor
      plateOpacity = try c.decodeIfPresent(Double.self, forKey: .plateOpacity) ?? plateOpacity
      platePadding = try c.decodeIfPresent(Double.self, forKey: .platePadding) ?? platePadding
      plateRadius = try c.decodeIfPresent(Double.self, forKey: .plateRadius) ?? plateRadius
    }
  }
  public struct Output: Decodable, Sendable {
    public var quality = 95
    public var format = "auto"
    public var bitDepth = 8
    public var colorSpace = "srgb"
    public init() {}
    enum CodingKeys: String, CodingKey { case quality, format; case bitDepth = "bit_depth"; case colorSpace = "color_space" }
    public init(from decoder: Decoder) throws {
      self.init()
      let c = try decoder.container(keyedBy: CodingKeys.self)
      quality = try c.decodeIfPresent(Int.self, forKey: .quality) ?? quality
      format = try c.decodeIfPresent(String.self, forKey: .format) ?? format
      bitDepth = try c.decodeIfPresent(Int.self, forKey: .bitDepth) ?? bitDepth
      colorSpace = try c.decodeIfPresent(String.self, forKey: .colorSpace) ?? colorSpace
    }
  }
  public var watermark = Watermark()
  public var output = Output()
  public init() {}
  enum CodingKeys: CodingKey { case watermark, output }
  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    watermark = try c.decodeIfPresent(Watermark.self, forKey: .watermark) ?? Watermark()
    output = try c.decodeIfPresent(Output.self, forKey: .output) ?? Output()
  }
  public static var defaultURL: URL {
    let env = ProcessInfo.processInfo.environment
    return URL(fileURLWithPath: env["XDG_CONFIG_HOME"] ?? NSHomeDirectory() + "/.config")
      .appendingPathComponent("xpix/config.toml")
  }
  public static func parse(_ text: String) throws -> Configuration {
    let value = try TOMLDecoder().decode(Configuration.self, from: TOMLTable(string: text))
    try value.validate()
    return value
  }
  public static func load(path: String?) throws -> Configuration {
    let url = path.map { URL(fileURLWithPath: $0) } ?? defaultURL
    if path == nil && !FileManager.default.fileExists(atPath: url.path) { return Configuration() }
    return try parse(String(contentsOf: url, encoding: .utf8))
  }
  public func validate() throws {
    guard (1...100).contains(output.quality),
      ["auto", "jpeg", "jpg", "png", "webp", "tif", "tiff"].contains(output.format),
      [8, 16].contains(output.bitDepth),
      ["srgb", "display-p3", "adobe-rgb"].contains(output.colorSpace),
      output.bitDepth == 8 || ["auto", "png", "tif", "tiff"].contains(output.format),
      watermark.fontSize.isFinite, watermark.fontSize > 0, watermark.fontSize <= 1,
      watermark.opacity.isFinite, (0...1).contains(watermark.opacity), watermark.margin >= 0,
      Self.positions.contains(watermark.position),
      watermark.color.range(of: "^#[0-9A-Fa-f]{6}$", options: .regularExpression) != nil,
      watermark.offsetX.isFinite, (-1...1).contains(watermark.offsetX),
      watermark.offsetY.isFinite, (-1...1).contains(watermark.offsetY),
      watermark.plateOpacity.isFinite, (0...1).contains(watermark.plateOpacity),
      watermark.platePadding.isFinite, (0...4).contains(watermark.platePadding),
      watermark.plateRadius.isFinite, (0...1).contains(watermark.plateRadius),
      watermark.plateColor.range(of: "^#[0-9A-Fa-f]{6}$", options: .regularExpression) != nil
    else {
      throw ConfigError.invalid
    }
  }
  public static let positions = [
    "top-left", "top-center", "top-right", "bottom-left", "bottom-center", "bottom-right", "center",
  ]
  public var toml: String {
    // JSON quoting is valid TOML basic-string quoting for these configuration values.
    func quoted(_ s: String) -> String {
      String(data: try! JSONEncoder().encode(s), encoding: .utf8)!
    }
    return """
      [watermark]
      font_size = \(watermark.fontSize)
      position = \(quoted(watermark.position))
      opacity = \(watermark.opacity)
      color = \(quoted(watermark.color))
      margin = \(watermark.margin)
      font_name = \(quoted(watermark.fontName))
      offset_x = \(watermark.offsetX)
      offset_y = \(watermark.offsetY)
      plate = \(watermark.plate)
      plate_color = \(quoted(watermark.plateColor))
      plate_opacity = \(watermark.plateOpacity)
      plate_padding = \(watermark.platePadding)
      plate_radius = \(watermark.plateRadius)

      [output]
      quality = \(output.quality)
      format = \(quoted(output.format))
      bit_depth = \(output.bitDepth)
      color_space = \(quoted(output.colorSpace))

      """
  }
}
public enum ConfigError: Error, LocalizedError {
  case invalid
  public var errorDescription: String? { "配置值无效：请检查输出格式/质量、水印颜色、位置、字号和透明度" }
}
