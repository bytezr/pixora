import Foundation
import TOMLKit

public struct Configuration: Decodable {
  public struct Watermark: Decodable {
    public var fontSize: Double = 0.01
    public var position = "bottom-center"
    public var opacity = 0.7
    public var color = "#FFFFFF"
    public var margin = 160
    public var fontName = "Helvetica"
    public init() {}
    enum CodingKeys: String, CodingKey {
      case fontSize = "font_size"
      case position, opacity, color, margin
      case fontName = "font_name"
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
    }
  }
  public struct Output: Decodable {
    public var quality = 95
    public var format = "auto"
    public init() {}
    enum CodingKeys: CodingKey { case quality, format }
    public init(from decoder: Decoder) throws {
      self.init()
      let c = try decoder.container(keyedBy: CodingKeys.self)
      quality = try c.decodeIfPresent(Int.self, forKey: .quality) ?? quality
      format = try c.decodeIfPresent(String.self, forKey: .format) ?? format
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
      ["auto", "jpeg", "jpg", "png"].contains(output.format),
      watermark.fontSize.isFinite, watermark.fontSize > 0, watermark.fontSize <= 1,
      watermark.opacity.isFinite, (0...1).contains(watermark.opacity), watermark.margin >= 0,
      Self.positions.contains(watermark.position),
      watermark.color.range(of: "^#[0-9A-Fa-f]{6}$", options: .regularExpression) != nil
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

      [output]
      quality = \(output.quality)
      format = \(quoted(output.format))

      """
  }
}
public enum ConfigError: Error, LocalizedError {
  case invalid
  public var errorDescription: String? { "配置值无效：请检查输出格式/质量、水印颜色、位置、字号和透明度" }
}
