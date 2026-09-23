import Foundation

/// A watermark worth keeping: the line itself and everything about how it looks.
/// Position included — a signature that belongs bottom-centre on a pill is not the
/// same watermark as the same words in the corner, and having to set the look
/// again every time is why nobody keeps two.
public struct WatermarkTemplate: Codable, Equatable, Sendable, Identifiable {
    public var name: String
    public var text: String
    public var fontName: String
    public var fontSize: Double
    public var color: String
    public var opacity: Double
    public var position: String
    public var margin: Int
    public var offsetX: Double
    public var offsetY: Double
    public var plate: Bool
    public var plateColor: String
    public var plateOpacity: Double
    public var platePadding: Double
    public var plateRadius: Double
    /// The name is the identity: storing under a name that exists replaces it,
    /// which is what "存储" means to everyone who has used a document.
    public var id: String { name }
    public init(name: String,text: String,fontName: String,fontSize: Double,color: String,
                opacity: Double,position: String,margin: Int,offsetX: Double,offsetY: Double,
                plate: Bool,plateColor: String,plateOpacity: Double,platePadding: Double,
                plateRadius: Double) {
        self.name = name; self.text = text; self.fontName = fontName; self.fontSize = fontSize
        self.color = color; self.opacity = opacity; self.position = position; self.margin = margin
        self.offsetX = offsetX; self.offsetY = offsetY; self.plate = plate
        self.plateColor = plateColor; self.plateOpacity = plateOpacity
        self.platePadding = platePadding; self.plateRadius = plateRadius
    }

    /// The one that ships: a signature line on a pill, which is the look the whole
    /// plate feature exists for, and a worked example of the template variables.
    public static let sample = WatermarkTemplate(
        name:"署名胶囊",
        text:"Photography © {{formatDateTime .DateTimeRaw \"2006\"}} · {{.Model}}",
        fontName:"Menlo",fontSize:0.018,color:"#FFFFFF",opacity:0.95,
        position:"bottom-center",margin:80,offsetX:0,offsetY:0,
        plate:true,plateColor:"#000000",plateOpacity:0.35,platePadding:0.7,plateRadius:1)
    public static let builtIn = [sample]
}

/// Saved templates as JSON beside the export settings. Not in the TOML: that file
/// is shared with the CLI, which has no notion of a named watermark, and a list of
/// tables in it would be one more thing for the app's line reader to get wrong.
public enum WatermarkTemplateStore {
    public static func load(_ url: URL) -> [WatermarkTemplate] {
        guard let data = try? Data(contentsOf:url),
              let templates = try? JSONDecoder().decode([WatermarkTemplate].self,from:data)
        else { return [] }
        return templates
    }
    public static func save(_ templates: [WatermarkTemplate],to url: URL) throws {
        try FileManager.default.createDirectory(at:url.deletingLastPathComponent(),
                                                withIntermediateDirectories:true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted,.sortedKeys]
        try encoder.encode(templates).write(to:url,options:.atomic)
    }
    /// Storing under an existing name replaces that one in place rather than
    /// leaving two rows with the same label and no way to tell them apart.
    public static func adding(_ template: WatermarkTemplate,to templates: [WatermarkTemplate]) -> [WatermarkTemplate] {
        var result = templates
        if let index = result.firstIndex(where: { $0.name == template.name }) { result[index] = template }
        else { result.append(template) }
        return result
    }
}
