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
    /// The switch is separate from the text so turning the watermark off and on
    /// again does not cost the text that was typed. Off and empty mean the same
    /// thing to the exporter; only one of them is recoverable.
    public var watermarkEnabled = true
    /// What the exporter should actually do, which is the only question the
    /// export path and the preview overlay both have to answer the same way.
    public var marksPhotos: Bool { watermarkEnabled && !watermark.isEmpty }
    /// Output name, rendered through the same engine with `name`, `preset` and
    /// `index` added to the EXIF variables.
    public var filename = "{{.name}}_{{.preset}}"
    public init() {}

    /// What a fresh install starts from: a watermark that names the camera, which
    /// is the one variable worth showing to someone who has not read the template
    /// syntax yet.
    private static var starting: ExportSettings {
        var settings = ExportSettings()
        settings.watermark = "{{.Model}}"
        return settings
    }
    /// The file the app writes when there is none: the app's own starting values
    /// for the CLI's two sections, which differ from the CLI's defaults because a
    /// photo being culled is looked at on screen, not printed.
    public static let template = starting.document(configuration: """
    [watermark]
    position = "bottom-center"
    opacity = 0.95
    font_size = 0.018
    color = "#FFFFFF"
    margin = 80
    font_name = "Menlo"
    offset_x = 0.0
    offset_y = 0.0
    plate = true
    plate_color = "#000000"
    plate_opacity = 0.35
    plate_padding = 0.7
    plate_radius = 1.0

    [output]
    format = "jpg"
    quality = 92

    """)

    /// The whole file: this section, written with its comments, followed by the
    /// CLI's own sections exactly as the CLI serialises them. The app edits these
    /// settings now, so it has to be able to write the file it reads — and write
    /// it in a form the CLI still parses.
    public func document(configuration: String) -> String {
        """
        # Pixora 导出设置。[watermark] 与 [output] 沿用 xpix CLI 的配置格式。
        # 本文件由 Pixora 的导出界面写入，手工修改同样生效。
        [export]
        # 胶片预设：NN / NEG / NCG / VV / VV2，留空为不套用
        preset = \(Self.quoted(preset))
        # 文字水印，支持 EXIF 模板变量；留空为不加水印
        watermark = \(Self.quoted(watermark))
        # 是否加水印。关掉不会丢失上面的文字
        watermark_enabled = \(watermarkEnabled)
        # 输出文件名，额外可用 {{.name}}（原文件名）、{{.preset}}、{{.index}}
        filename = \(Self.quoted(filename))

        \(configuration.trimmingCharacters(in:.whitespacesAndNewlines))

        """
    }
    /// A TOML basic string. Written by hand rather than by `JSONEncoder`, which
    /// also escapes `/` as `\\/` — valid JSON, not a valid TOML escape, and one
    /// slash in a filename template would have made the whole file unreadable to
    /// the CLI's parser.
    static func quoted(_ value: String) -> String {
        var out = "\""
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\\": out += "\\\\"
            case "\"": out += "\\\""
            case "\n": out += "\\n"
            case "\t": out += "\\t"
            case "\r": out += "\\r"
            default:
                if scalar.value < 0x20 { out += String(format:"\\u%04X",scalar.value) }
                else { out.unicodeScalars.append(scalar) }
            }
        }
        return out + "\""
    }
    /// And back. Without this the escapes came back as themselves: a watermark
    /// holding a date format — `formatDateTime .DateTimeRaw "2006"` — was written
    /// correctly as `\\"2006\\"` and read back with the backslashes still in it, so
    /// the template engine refused it and the photo was stamped with its own
    /// source. Anything that can be written has to survive being read.
    static func unquoted(_ value: String) -> String {
        guard value.contains("\\") else { return value }
        var out = ""
        var index = value.startIndex
        while index < value.endIndex {
            let character = value[index]
            index = value.index(after:index)
            guard character == "\\",index < value.endIndex else { out.append(character); continue }
            let escape = value[index]
            index = value.index(after:index)
            switch escape {
            case "n": out.append("\n")
            case "t": out.append("\t")
            case "r": out.append("\r")
            case "u","U":
                let width = escape == "u" ? 4 : 8
                let end = value.index(index,offsetBy:width,limitedBy:value.endIndex) ?? value.endIndex
                if let code = UInt32(value[index..<end],radix:16),let scalar = Unicode.Scalar(code) {
                    out.unicodeScalars.append(scalar)
                    index = end
                } else {
                    out.append(escape)
                }
            // `\\\\` and `\\"` are themselves, which is the case that matters here.
            default: out.append(escape)
            }
        }
        return out
    }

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
                value = unquoted(String(value.dropFirst().dropLast()))
            }
            switch key {
            case "preset": settings.preset = value
            case "watermark": settings.watermark = value
            case "watermark_enabled": settings.watermarkEnabled = value != "false"
            case "filename": settings.filename = value
            default: break
            }
        }
        return settings
    }
}
