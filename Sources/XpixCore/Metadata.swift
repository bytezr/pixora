import Foundation
import ImageIO

public struct Metadata {
  public let properties: [String: Any]
  public let url: URL
  public init(properties: [String: Any], url: URL) {
    self.properties = properties
    self.url = url
  }
  public static func read(_ url: URL) throws -> Metadata {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
      let p = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any]
    else { throw XpixError("无法读取图像元数据") }
    return Metadata(properties: p, url: url)
  }
  public var variables: [String: String] {
    let exif = properties[kCGImagePropertyExifDictionary as String] as? [String: Any] ?? [:]
    let tiff = properties[kCGImagePropertyTIFFDictionary as String] as? [String: Any] ?? [:]
    let gps = properties[kCGImagePropertyGPSDictionary as String] as? [String: Any] ?? [:]
    let aux = properties[kCGImagePropertyExifAuxDictionary as String] as? [String: Any] ?? [:]
    func string(_ value: Any?) -> String { value.map { String(describing: $0) } ?? "" }
    let rawDate = string(exif["DateTimeOriginal"] ?? tiff["DateTime"])
    var date = rawDate
    if rawDate.count >= 10 {
      date = rawDate.prefix(10).replacingOccurrences(of: ":", with: "-") + rawDate.dropFirst(10)
    }
    func coordinate(_ name: String, _ negative: String) -> String {
      guard let value = gps[name] as? NSNumber else { return "" }
      return String(value.doubleValue * (string(gps[name + "Ref"]) == negative ? -1 : 1))
    }
    let iso = (exif["ISOSpeedRatings"] as? [NSNumber])?.first
    let seconds = (exif["ExposureTime"] as? NSNumber)?.doubleValue
    let shutter =
      seconds.map { seconds -> String in
        guard seconds.isFinite, seconds > 0 else { return "" }
        if seconds < 1 {
          let reciprocal = 1 / seconds
          if let denominator = Int(exactly: reciprocal.rounded()),
            abs(reciprocal - reciprocal.rounded()) < 0.001
          {
            return "1/\(denominator)"
          }
        }
        return String(seconds)
      } ?? ""
    return [
      "Make": string(tiff["Make"]), "Model": string(tiff["Model"]),
      "LensModel": string(exif["LensModel"] ?? aux["LensModel"]), "DateTime": date,
      "DateTimeRaw": rawDate,
      "ISO": string(iso), "FNumber": string(exif["FNumber"]), "ExposureTime": shutter,
      "FocalLength": string(exif["FocalLength"]), "ExposureBias": string(exif["ExposureBiasValue"]),
      "Width": string(properties["PixelWidth"]), "Height": string(properties["PixelHeight"]),
      "Orientation": string(properties["Orientation"] ?? tiff["Orientation"]),
      "Latitude": coordinate("Latitude", "S"), "Longitude": coordinate("Longitude", "W"),
      "Software": string(tiff["Software"]), "FileName": url.lastPathComponent,
    ]
  }
  public func exportProperties(width: Int, height: Int, sRGB: Bool = true) -> [String: Any] {
    // Whitelist portable dictionaries; don't copy stale thumbnails, maker-note offsets or source profiles.
    var result: [String: Any] = [:]
    for key in [
      kCGImagePropertyExifDictionary, kCGImagePropertyTIFFDictionary, kCGImagePropertyGPSDictionary,
      kCGImagePropertyIPTCDictionary,
    ] {
      result[key as String] = properties[key as String]
    }
    var exif = result[kCGImagePropertyExifDictionary as String] as? [String: Any] ?? [:]
    exif["PixelXDimension"] = width
    exif["PixelYDimension"] = height
    exif["ColorSpace"] = sRGB ? 1 : 65535
    exif.removeValue(forKey: "MakerNote")
    exif.removeValue(forKey: "CFAPattern")
    var tiff = result[kCGImagePropertyTIFFDictionary as String] as? [String: Any] ?? [:]
    tiff["Orientation"] = 1
    tiff["Software"] = "xpix Swift"
    for key in ["Compression", "PhotometricInterpretation", "StripOffsets", "StripByteCounts"] {
      tiff.removeValue(forKey: key)
    }
    result[kCGImagePropertyExifDictionary as String] = exif
    result[kCGImagePropertyTIFFDictionary as String] = tiff
    result[kCGImagePropertyOrientation as String] = 1
    return result
  }
  public var description: String {
    let a = try? FileManager.default.attributesOfItem(atPath: url.path)
    var lines = [
      "文件：\(url.lastPathComponent)", "大小：\(a?[.size] ?? 0) bytes",
      "修改时间：\(a?[.modificationDate] ?? "未知")",
    ]
    for (key, label) in [
      ("Make", "品牌"), ("Model", "型号"), ("LensModel", "镜头"), ("DateTime", "拍摄时间"), ("ISO", "ISO"),
      ("FNumber", "光圈"), ("ExposureTime", "快门"), ("FocalLength", "焦距"), ("ExposureBias", "曝光补偿"),
      ("Width", "宽度"), ("Height", "高度"), ("Orientation", "方向"), ("Latitude", "纬度"),
      ("Longitude", "经度"), ("Software", "编辑软件"),
    ] {
      var value = variables[key] ?? ""
      if key == "DateTime", let raw = variables["DateTimeRaw"], !raw.isEmpty {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        if let date = formatter.date(from: raw) {
          formatter.locale = Locale(identifier: "zh_CN")
          formatter.dateFormat = "EEEE"
          value += " " + formatter.string(from: date)
        }
      }
      if !value.isEmpty { lines.append("\(label)：\(value)") }
    }
    return lines.joined(separator: "\n")
  }
}
