import ArgumentParser
import Foundation
import XpixConfig
import XpixCore

struct Common: ParsableArguments {
  @Option(name: [.customShort("c"), .long], help: "配置文件路径（默认 XDG_CONFIG_HOME/xpix/config.toml）")
  var config: String?
  func load() throws -> Configuration { try Configuration.load(path: config) }
}
struct Destination: ParsableArguments {
  @Option(name: [.customShort("o"), .long], help: "输出 JPEG/PNG/WebP/TIFF 路径，默认添加命令后缀") var output: String?
}
struct AdjustFlags: ParsableArguments {
  @Option(name: [.customShort("b"), .long], help: "亮度 (-100...100)") var brightness: Float = 0
  @Option(name: [.customShort("t"), .long], help: "对比度 (-100...100)") var contrast: Float = 0
  @Option(name: [.customShort("s"), .long], help: "饱和度 (-100...100)") var saturation: Float = 0
  @Option(name: [.customShort("e"), .long], help: "曝光 (-100...100)，映射为 -4...4 EV") var exposure:
    Float = 0
  @Option(help: "锐化 (0...100)") var sharpen: Float = 0
  @Option(help: "Gamma (0.1...3)") var gamma: Float = 1
  @Option(help: "色温 K (2000...10000)，RAW 未指定时保留相机白平衡") var temperature: Float?
  @Option(help: "去雾近似 (0...100)") var dehaze: Float = 0
  @Option(help: "胶片预设 NN/NEG/NCG/VV/VV2；优先于其他调色参数") var lut: String?
  @Option(help: "外部 3D .cube 文件（浮点线性 sRGB）") var cube: String?
  func adjustment() -> Adjustment {
    var a = Adjustment()
    a.brightness = brightness
    a.contrast = contrast
    a.saturation = saturation
    a.exposure = exposure
    a.sharpen = sharpen
    a.gamma = gamma
    a.temperature = temperature ?? 6500
    a.dehaze = dehaze
    return a
  }
}
struct RAWFlags: ParsableArguments {
  @Option(help: "额外 RAW 曝光 EV (-10...10)") var ev: Float?
  @Option(help: "RAW 色调 (-150...150)") var tint: Float?
  @Option(help: "RAW 亮度降噪 (0...1)") var luminanceNoiseReduction: Float?
  @Option(help: "RAW 色彩降噪 (0...1)") var colorNoiseReduction: Float?
  @Option(help: "RAW 锐化 (0...1)") var rawSharpness: Float?
  @Option(help: "RAW 细节 (0...3)") var detail: Float?
  @Option(help: "RAW 局部对比 (0...1)") var rawContrast: Float?
  var isSpecified: Bool {
    [ev, tint, luminanceNoiseReduction, colorNoiseReduction, rawSharpness, detail, rawContrast]
      .contains { $0 != nil }
  }
  func options() throws -> RAWOptions {
    for (name, value, range) in [
      ("ev", ev, Float(-10)...10), ("tint", tint, -150...150),
      ("luminance-noise-reduction", luminanceNoiseReduction, 0...1),
      ("color-noise-reduction", colorNoiseReduction, 0...1), ("raw-sharpness", rawSharpness, 0...1),
      ("detail", detail, 0...3), ("raw-contrast", rawContrast, 0...1),
    ] {
      if let value {
        guard value.isFinite, range.contains(value) else {
          throw ValidationError("\(name) 超出范围 \(range)")
        }
      }
    }
    var o = RAWOptions()
    o.exposure = ev ?? 0
    o.tint = tint
    o.luminanceNoiseReduction = luminanceNoiseReduction
    o.colorNoiseReduction = colorNoiseReduction
    o.sharpness = rawSharpness
    o.detail = detail
    o.contrast = rawContrast
    return o
  }
}
func adjusted(_ input: URL, pipeline: Pipeline, flags: AdjustFlags, raw: RAWFlags) throws
  -> ImageDocument
{
  var options = try raw.options()
  let isRAW = Pipeline.isRAW(input)
  if !isRAW && raw.isSpecified { throw ValidationError("RAW 专用参数不能用于 JPEG/PNG") }
  var adjustment = flags.adjustment()
  var simulation = try flags.lut.map(FilmSimulation.named)
  if let s = simulation {
    if isRAW {
      options.exposure = s.ev
      options.temperature = s.temperature
      simulation?.applyWhiteBalance = false
      simulation?.applyExposure = false
    }
  } else {
    try adjustment.validate()
    if isRAW {
      options.exposure += adjustment.exposure / 25
      options.temperature = flags.temperature
      adjustment.exposure = 0
      adjustment.temperature = 6500
    }
  }
  var document = try pipeline.open(input, raw: options)
  if let simulation {
    try pipeline.apply([simulation], to: &document)
  } else {
    try pipeline.apply([adjustment], to: &document)
  }
  if let cube = flags.cube {
    try pipeline.apply([ColorCube.read(URL(fileURLWithPath: cube))], to: &document)
  }
  return document
}
func save(
  _ document: ImageDocument, pipeline: Pipeline, destination: Destination, suffix: String,
  config: Configuration
) throws {
  let url = try Pipeline.outputURL(
    input: document.source, output: destination.output, suffix: suffix, configuration: config)
  for warning in document.warnings { fputs("⚠️ \(warning)\n", stderr) }
  try pipeline.write(document, to: url, configuration: config)
  print("✅ 图像已保存至: \(url.path)")
}
struct Xpix: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "xpix", abstract: "macOS 原生 RAW 调色、胶片模拟与水印工具", version: "0.1.0",
    subcommands: [
      Adjust.self, CropCommand.self, ResizeCommand.self, WatermarkCommand.self, Info.self, LUT.self,
      Config.self, ProcessCommand.self,
    ], helpNames: [.long])
  @OptionGroup var common: Common
}
struct Adjust: ParsableCommand {
  static let configuration = CommandConfiguration(abstract: "调整图像；多个输入复用原生渲染上下文")
  @OptionGroup var common: Common
  @OptionGroup var destination: Destination
  @OptionGroup var flags: AdjustFlags
  @OptionGroup var raw: RAWFlags
  @Argument(help: "JPEG/PNG/RAW 输入（可多个）") var images: [String]
  mutating func run() throws {
    guard !images.isEmpty else { throw ValidationError("请提供输入图像") }
    guard images.count == 1 || destination.output == nil else {
      throw ValidationError("多文件不能共用 --output")
    }
    let config = try common.load()
    let pipeline = Pipeline()
    for path in images {
      try autoreleasepool {
        try save(
          adjusted(URL(fileURLWithPath: path), pipeline: pipeline, flags: flags, raw: raw),
          pipeline: pipeline, destination: destination, suffix: "_adjusted", config: config)
      }
    }
  }
}
struct CropCommand: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "crop", abstract: "裁剪图像，x/y 为左上角坐标", helpNames: [.long])
  @OptionGroup var common: Common
  @OptionGroup var destination: Destination
  @Argument(help: "JPEG/PNG/RAW 输入路径") var image: String
  @Option(name: .shortAndLong, help: "裁剪左上角 X 坐标") var x: Int = 0
  @Option(name: .shortAndLong, help: "裁剪左上角 Y 坐标") var y: Int = 0
  @Option(name: [.customShort("w"), .long], help: "目标宽度（像素）") var width: Int
  @Option(name: [.customShort("h"), .long], help: "目标高度（像素）") var height: Int
  mutating func run() throws {
    let config = try common.load()
    let pipeline = Pipeline()
    var d = try pipeline.open(URL(fileURLWithPath: image))
    try pipeline.apply([Crop(x: x, y: y, width: width, height: height)], to: &d)
    try save(d, pipeline: pipeline, destination: destination, suffix: "_cropped", config: config)
  }
}
struct ResizeCommand: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "resize", abstract: "调整图像尺寸", helpNames: [.long])
  @OptionGroup var common: Common
  @OptionGroup var destination: Destination
  @Argument(help: "JPEG/PNG/RAW 输入路径") var image: String
  @Option(name: [.customShort("w"), .long], help: "目标宽度（像素）") var width: Int = 0
  @Option(name: [.customShort("h"), .long], help: "目标高度（像素）") var height: Int = 0
  @Option(name: [.customShort("k"), .long], help: "保持宽高比（可省略 true 值）") var keepRatio: Bool = true
  mutating func run() throws {
    let config = try common.load()
    let pipeline = Pipeline()
    var d = try pipeline.open(URL(fileURLWithPath: image))
    try pipeline.apply([Resize(width: width, height: height, keepRatio: keepRatio)], to: &d)
    try save(d, pipeline: pipeline, destination: destination, suffix: "_resized", config: config)
  }
}
struct WatermarkCommand: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "watermark", abstract: "添加文字或图片水印；支持 {{.Model}}、{{upper .Make}} 和日期/ID 函数")
  @OptionGroup var common: Common
  @OptionGroup var destination: Destination
  @Argument(help: "JPEG/PNG/RAW 输入路径") var image: String
  @Option(name: [.customShort("t"), .long], help: "文字水印（支持 EXIF 模板）") var text: String?
  @Option(name: .customLong("image"), help: "图片水印路径") var watermarkImage: String?
  @Option(name: [.customShort("p"), .long], help: "水印位置：top/bottom-left/center/right 或 center")
  var position: String = "bottom-center"
  @Option(help: "水印透明度 (0...1)，0 为完全透明") var opacity: Double = 0.5
  mutating func run() throws {
    let config = try common.load()
    let pipeline = Pipeline()
    var d = try pipeline.open(URL(fileURLWithPath: image))
    let rendered = try text.map { try Template().render($0, variables: d.metadata.variables) }
    let operation = Watermark(
      text: rendered, imageURL: watermarkImage.map { URL(fileURLWithPath: $0) }, position: position,
      opacity: opacity, configuration: config.watermark)
    try pipeline.apply([operation], to: &d)
    try save(
      d, pipeline: pipeline, destination: destination, suffix: "_watermarked", config: config)
  }
}
struct Info: ParsableCommand {
  static let configuration = CommandConfiguration(abstract: "显示文件、EXIF 和 GPS 信息")
  @OptionGroup var common: Common
  @Argument(help: "JPEG/PNG/RAW 输入路径") var image: String
  mutating func run() throws {
    _ = try common.load()
    print(try Metadata.read(URL(fileURLWithPath: image)).description)
  }
}
struct LUT: ParsableCommand {
  static let configuration = CommandConfiguration(commandName: "lut", abstract: "列出胶片预设")
  @OptionGroup var common: Common
  mutating func run() throws {
    _ = try common.load()
    for p in FilmSimulation.presets.sorted(by: { $0.key < $1.key }) { print("\(p.key)\t\(p.name)") }
  }
}
struct Config: ParsableCommand {
  static let configuration = CommandConfiguration(
    abstract: "管理 TOML 配置", subcommands: [Initialize.self, PathCommand.self, Show.self])
  @OptionGroup var common: Common
  struct Initialize: ParsableCommand {
    static let configuration = CommandConfiguration(
      commandName: "init", abstract: "创建默认配置（不覆盖已有文件）")
    @OptionGroup var common: Common
    mutating func run() throws {
      let url = common.config.map { URL(fileURLWithPath: $0) } ?? Configuration.defaultURL
      try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data(Configuration().toml.utf8).write(to: url, options: .withoutOverwriting)
      print("✅ 已创建默认配置文件: \(url.path)")
    }
  }
  struct PathCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "path", abstract: "显示配置路径")
    @OptionGroup var common: Common
    mutating func run() { print(common.config ?? Configuration.defaultURL.path) }
  }
  struct Show: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "显示当前生效配置")
    @OptionGroup var common: Common
    mutating func run() throws { print(try common.load().toml) }
  }
}
struct ProcessCommand: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "process", abstract: "一次解码/编码：调色 → 裁剪 → 缩放 → 水印", helpNames: [.long])
  @OptionGroup var common: Common
  @OptionGroup var destination: Destination
  @OptionGroup var flags: AdjustFlags
  @OptionGroup var raw: RAWFlags
  @Argument(help: "JPEG/PNG/RAW 输入路径") var image: String
  @Option(help: "裁剪 x,y,width,height（左上角坐标）") var crop: String?
  @Option(name: [.customShort("w"), .long], help: "目标宽度（像素）") var width: Int = 0
  @Option(name: [.customShort("h"), .long], help: "目标高度（像素）") var height: Int = 0
  @Option(help: "文字水印（支持 EXIF 模板）") var text: String?
  @Option(help: "图片水印路径") var watermarkImage: String?
  @Option(help: "水印位置：top/bottom-left/center/right 或 center") var position: String = "bottom-center"
  @Option(help: "水印透明度 (0...1)，0 为完全透明") var opacity: Double = 0.5
  mutating func run() throws {
    let config = try common.load()
    let pipeline = Pipeline()
    var d = try adjusted(URL(fileURLWithPath: image), pipeline: pipeline, flags: flags, raw: raw)
    if let crop {
      let parts = crop.split(separator: ",", omittingEmptySubsequences: false)
      guard parts.count == 4, let x = Int(parts[0]), let y = Int(parts[1]),
        let width = Int(parts[2]), let height = Int(parts[3])
      else { throw ValidationError("--crop 需要四个整数 x,y,width,height") }
      try pipeline.apply([Crop(x: x, y: y, width: width, height: height)], to: &d)
    }
    if width != 0 || height != 0 {
      try pipeline.apply([Resize(width: width, height: height)], to: &d)
    }
    if text != nil || watermarkImage != nil {
      let rendered = try text.map { try Template().render($0, variables: d.metadata.variables) }
      try pipeline.apply(
        [
          Watermark(
            text: rendered, imageURL: watermarkImage.map { URL(fileURLWithPath: $0) },
            position: position, opacity: opacity, configuration: config.watermark)
        ], to: &d)
    }
    try save(d, pipeline: pipeline, destination: destination, suffix: "_processed", config: config)
  }
}
@main enum Entry {
  static func main() {
    // Cobra accepted both bare and explicit Bool flags; ArgumentParser Bool options require a value.
    let original = Array(CommandLine.arguments.dropFirst())
    var args = [String]()
    var positional = false
    for (index, arg) in original.enumerated() {
      args.append(arg)
      if arg == "--" { positional = true }
      if !positional && ["-k", "--keep-ratio"].contains(arg)
        && (index + 1 == original.count || !["true", "false"].contains(original[index + 1]))
      {
        args.append("true")
      }
    }
    Xpix.main(args)
  }
}
