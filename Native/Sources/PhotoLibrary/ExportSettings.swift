import Foundation

/// The app's export settings, kept in the same TOML file the CLI reads so one
/// file describes both. The CLI's own parser owns `[watermark]` and `[output]`;
/// these are the keys it has no opinion about, under `[export]`, and it ignores
/// them. Parsing them here rather than in the view keeps them testable and keeps
/// a TOML library out of the app target for four strings.
public struct ExportSettings: Equatable, Sendable {
    /// Film preset key, matched against `FilmSimulation.presets`. Empty means the
    /// photo is exported as it was read.
    public var preset = ""
    /// Watermark text, rendered through the CLI's template engine, so EXIF
    /// variables like `{{.Model}}` work. Empty means no watermark.
    public var watermark = ""
    /// Output name, rendered through the same engine with `name`, `preset` and
    /// `index` added to the EXIF variables.
    public var filename = "{{.name}}_{{.preset}}"
    public init() {}

    public static let template = """
    # Pixora 导出设置。[watermark] 与 [output] 沿用 xpix CLI 的配置格式。
    [export]
    # 胶片预设：NN / NEG / NCG / VV / VV2，留空为不套用
    preset = ""
    # 文字水印，支持 EXIF 模板变量；留空为不加水印
    watermark = "{{.Model}}"
    # 输出文件名，额外可用 {{.name}}（原文件名）、{{.preset}}、{{.index}}
    filename = "{{.name}}_{{.preset}}"

    [watermark]
    position = "bottom-right"
    opacity = 0.7
    font_size = 0.02
    color = "#FFFFFF"
    margin = 80

    [output]
    format = "jpg"
    quality = 92

    """

    /// A deliberately small reader: `key = "value"` inside `[export]`, quotes
    /// optional, `#` starts a comment. It has to agree with TOML on the handful of
    /// lines it reads and ignore everything else, which is exactly what lets the
    /// same file stay valid for the CLI.
    public static func parse(_ text: String) -> ExportSettings {
        var settings = ExportSettings()
        var inExport = false
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            var body = line
            if let hash = body.firstIndex(of: "#") { body = body[body.startIndex..<hash] }
            let trimmed = body.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("[") {
                inExport = trimmed == "[export]"
                continue
            }
            guard inExport, let equals = trimmed.firstIndex(of: "=") else { continue }
            let key = trimmed[trimmed.startIndex..<equals].trimmingCharacters(in: .whitespaces)
            var value = trimmed[trimmed.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            if value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") {
                value = String(value.dropFirst().dropLast())
            }
            switch key {
            case "preset": settings.preset = value
            case "watermark": settings.watermark = value
            case "filename": settings.filename = value
            default: break
            }
        }
        return settings
    }
}
