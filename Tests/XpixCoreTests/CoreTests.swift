import CoreImage
import ImageIO
import UniformTypeIdentifiers
import XCTest
import XpixConfig

@testable import XpixCore

final class CoreTests: XCTestCase {
  let context = CIContext(options: [
    .workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!,
    .workingFormat: CIFormat.RGBAf, .useSoftwareRenderer: true,
  ])
  func pixel(_ image: CIImage, x: CGFloat = 0, y: CGFloat = 0) -> [Float] {
    var values = [Float](repeating: 0, count: 4)
    values.withUnsafeMutableBytes {
      context.render(
        image, toBitmap: $0.baseAddress!, rowBytes: 16,
        bounds: CGRect(x: x, y: y, width: 1, height: 1), format: .RGBAf,
        colorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!)
    }
    return values
  }
  func solid(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, width: Int = 20, height: Int = 10) -> CIImage
  {
    CIImage(color: CIColor(red: r, green: g, blue: b)).cropped(
      to: CGRect(x: 0, y: 0, width: width, height: height))
  }
  func temporary() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(
      "xpix-test-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: url) }
    return url
  }
  func testCropUsesTopLeftAndNormalizesOrigin() throws {
    let base = solid(0, 0, 1, width: 8, height: 8)
    let top = solid(1, 0, 0, width: 8, height: 4).transformed(by: .init(translationX: 0, y: 4))
      .composited(over: base)
    let cropped = try Crop(x: 0, y: 0, width: 4, height: 3).apply(to: top)
    XCTAssertEqual(cropped.extent, CGRect(x: 0, y: 0, width: 4, height: 3))
    XCTAssertGreaterThan(pixel(cropped)[0], 0.95)
    XCTAssertLessThan(pixel(cropped)[2], 0.01)
    XCTAssertGreaterThan(pixel(try Crop(x: 0, y: 6, width: 8, height: 5).apply(to: top))[2], 0.95)
    XCTAssertThrowsError(try Crop(x: 100, y: 0, width: 10, height: 10).apply(to: top))
  }
  func testResizeFitStretchAndOneSide() throws {
    let input = solid(0.5, 0.5, 0.5, width: 100, height: 50)
    XCTAssertEqual(
      try Resize(width: 40, height: 40).apply(to: input).extent.size, CGSize(width: 40, height: 20))
    XCTAssertEqual(
      try Resize(width: 40, height: 40, keepRatio: false).apply(to: input).extent.size,
      CGSize(width: 40, height: 40))
    XCTAssertEqual(
      try Resize(width: 0, height: 20).apply(to: input).extent.size, CGSize(width: 40, height: 20))
    XCTAssertEqual(
      try Resize(width: 200, height: 200).apply(to: input).extent.size,
      CGSize(width: 100, height: 50))
    XCTAssertThrowsError(try Resize(width: 0, height: 0).apply(to: input))
  }
  func testAllWatermarkPositions() {
    let bounds = CGRect(x: 0, y: 0, width: 100, height: 80)
    let expected: [String: CGPoint] = [
      "top-left": .init(x: 10, y: 70), "top-center": .init(x: 50, y: 70),
      "top-right": .init(x: 90, y: 70), "bottom-left": .init(x: 10, y: 10),
      "bottom-center": .init(x: 50, y: 10), "bottom-right": .init(x: 90, y: 10),
      "center": .init(x: 50, y: 40),
    ]
    for (name, point) in expected {
      XCTAssertEqual(Watermark.anchor(in: bounds, position: name, margin: 10), point)
    }
  }
  /// The anchor is a point; the mark has a size, and an edge position has to put
  /// the whole of it inside the margin. Regression: the text path centred the mark
  /// on the anchor, so a wide `bottom-right` watermark ran off the right edge.
  func testWatermarkOriginKeepsTheMarkInsideTheMargin() {
    let bounds = CGRect(x: 0, y: 0, width: 100, height: 80)
    let mark = CGSize(width: 30, height: 10)
    func origin(_ position: String) -> CGPoint {
      Watermark.origin(markSize: mark, in: bounds, position: position, margin: 10)
    }
    XCTAssertEqual(origin("bottom-right"), CGPoint(x: 60, y: 10))
    XCTAssertEqual(origin("bottom-left"), CGPoint(x: 10, y: 10))
    XCTAssertEqual(origin("top-right"), CGPoint(x: 60, y: 60))
    XCTAssertEqual(origin("top-left"), CGPoint(x: 10, y: 60))
    // A centred axis stays centred, margin or no margin.
    XCTAssertEqual(origin("top-center"), CGPoint(x: 35, y: 60))
    XCTAssertEqual(origin("center"), CGPoint(x: 35, y: 35))
    // Every position keeps the mark within the frame.
    for position in Configuration.positions {
      let o = origin(position)
      XCTAssertTrue(bounds.contains(CGRect(origin: o, size: mark)), position)
    }
  }
  /// A free offset is how a drag on the preview reaches a place none of the seven
  /// names describes. It is a fraction of the frame, measured the way a drag is —
  /// y downwards — and it may not carry the mark off the photo.
  func testWatermarkOffsetsNudgeTheMarkAndAreClamped() {
    let bounds = CGRect(x: 0, y: 0, width: 100, height: 80)
    let mark = CGSize(width: 30, height: 10)
    func placed(_ position: String, _ x: Double, _ y: Double) -> CGPoint {
      Watermark.placement(
        markSize: mark, in: bounds, position: position, margin: 10,
        offset: CGPoint(x: x, y: y))
    }
    // No offset is the anchored placement.
    XCTAssertEqual(placed("bottom-right", 0, 0), CGPoint(x: 60, y: 10))
    // Positive y is downwards on screen, which is downwards in the photo too.
    XCTAssertEqual(placed("top-left", 0.1, 0.25), CGPoint(x: 20, y: 40))
    XCTAssertEqual(placed("center", -0.05, 0), CGPoint(x: 30, y: 35))
    // A drag that would push the mark off the edge stops at the edge.
    XCTAssertEqual(placed("bottom-right", 1, 1), CGPoint(x: 70, y: 0))
    XCTAssertEqual(placed("top-left", -1, -1), CGPoint(x: 0, y: 70))
    for x in stride(from: -1.0, through: 1.0, by: 0.2) {
      for y in stride(from: -1.0, through: 1.0, by: 0.2) {
        XCTAssertTrue(
          bounds.contains(CGRect(origin: placed("center", x, y), size: mark)), "\(x),\(y)")
      }
    }
  }
  /// The plate is what makes a watermark readable over a busy photo: it has to
  /// actually paint behind the text, and it has to grow the mark it sits under.
  func testWatermarkPlatePaintsBehindTheTextAndEnlargesTheMark() throws {
    let input = solid(0, 0, 0, width: 400, height: 200)
    var config = Configuration.Watermark()
    config.fontSize = 0.05
    config.margin = 10
    config.plate = true
    config.plateColor = "#FF0000"
    config.plateOpacity = 1
    config.platePadding = 0.8
    let marked = try Watermark(
      text: "Pixora", position: "top-left", opacity: 1, configuration: config
    ).apply(to: input)
    // A point in the padding below the text: the plate reaches it, bare text
    // never does. CoreImage counts y upwards, so this is below the line, and far
    // enough from the ends to miss the pill's rounded caps.
    let inside = pixel(marked, x: 60, y: 140)
    XCTAssertGreaterThan(inside[0], 0.5)
    XCTAssertLessThan(inside[1], 0.2)
    var bare = config
    bare.plate = false
    let plain = try Watermark(
      text: "Pixora", position: "top-left", opacity: 1, configuration: bare
    ).apply(to: input)
    XCTAssertEqual(plain.extent, input.extent)
    XCTAssertEqual(pixel(plain, x: 60, y: 140)[0], 0, accuracy: 0.01)
  }
  func testCoreTextAndZeroOpacity() throws {
    let input = solid(0, 0, 0, width: 400, height: 200)
    var config = Configuration.Watermark()
    config.fontSize = 0.10
    config.margin = 30
    let transparent = try Watermark(
      text: "中文 📷", position: "center", opacity: 0, configuration: config
    ).apply(to: input)
    XCTAssertEqual(pixel(transparent, x: 200, y: 100), pixel(input, x: 200, y: 100))
    let visible = try Watermark(text: "中文 📷", position: "center", opacity: 1, configuration: config)
      .apply(to: input)
    var bitmap = [UInt8](repeating: 0, count: 400 * 200 * 4)
    bitmap.withUnsafeMutableBytes {
      context.render(
        visible, toBitmap: $0.baseAddress!, rowBytes: 400 * 4, bounds: input.extent, format: .RGBA8,
        colorSpace: Pipeline.outputColorSpace)
    }
    XCTAssertTrue(stride(from: 0, to: bitmap.count, by: 4).contains { bitmap[$0] > 50 })
  }
  func testLinearExposureIsMultiplicativeAndNoIntermediateClipping() throws {
    var a = Adjustment()
    a.exposure = 25
    let input = solid(0.5, 0.5, 0.5)
    XCTAssertEqual(pixel(try a.apply(to: input))[0], pixel(input)[0] * 2, accuracy: 0.001)
    a.exposure = 100
    let bright = try a.apply(to: input)
    XCTAssertGreaterThan(pixel(bright)[0], 1)
    a.exposure = -100
    XCTAssertEqual(pixel(try a.apply(to: bright))[0], pixel(input)[0], accuracy: 0.002)
    a.gamma = .nan
    XCTAssertThrowsError(try a.apply(to: input))
  }
  func testAdjustmentOrderIsBrightnessThenContrast() throws {
    let input = solid(0.3, 0.4, 0.5)
    var brightness = Adjustment()
    brightness.brightness = 20
    var contrast = Adjustment()
    contrast.contrast = 20
    var combined = Adjustment()
    combined.brightness = 20
    combined.contrast = 20
    let expected = pixel(try contrast.apply(to: brightness.apply(to: input)))
    let reversed = pixel(try brightness.apply(to: contrast.apply(to: input)))
    let actual = pixel(try combined.apply(to: input))
    for channel in 0..<3 {
      XCTAssertEqual(actual[channel], expected[channel], accuracy: 0.001)
      XCTAssertGreaterThan(abs(actual[channel] - reversed[channel]), 0.02)
    }
  }
  func testMetadataShutterAndChineseWeekday() {
    func metadata(_ exposure: Double) -> Metadata {
      Metadata(
        properties: [
          "{Exif}": [
            "ExposureTime": exposure,
            "DateTimeOriginal": "2025:08:30 18:40:41",
          ]
        ], url: URL(fileURLWithPath: "/tmp/test.jpg"))
    }
    XCTAssertEqual(metadata(0.0025).variables["ExposureTime"], "1/400")
    XCTAssertEqual(metadata(0.8).variables["ExposureTime"], "0.8")
    XCTAssertEqual(metadata(.infinity).variables["ExposureTime"], "")
    XCTAssertFalse(metadata(1e-300).variables["ExposureTime"]!.isEmpty)
    XCTAssertTrue(metadata(1).description.contains("星期六"))
  }
  func testFivePresetsRenderFiniteAndKeepBounds() throws {
    let input = solid(0.3, 0.4, 0.5, width: 32, height: 32)
    XCTAssertEqual(Set(FilmSimulation.presets.map(\.key)), Set(["NN", "NEG", "NCG", "VV", "VV2"]))
    for p in FilmSimulation.presets {
      let image = try p.apply(to: input)
      XCTAssertEqual(image.extent, input.extent)
      XCTAssertTrue(pixel(image, x: 12, y: 12).allSatisfy { $0.isFinite })
    }
    XCTAssertThrowsError(try FilmSimulation.named("PROVIA"))
  }
  func testCubeIdentityAndMalformedFiles() throws {
    let image = solid(0.2, 0.4, 0.6)
    let cube = ColorCube.generated(dimension: 4) { ($0, $1, $2) }
    for (a, b) in zip(pixel(image), pixel(try cube.apply(to: image))) {
      XCTAssertEqual(a, b, accuracy: 0.002)
    }
    let file = try temporary().appendingPathComponent("look.cube")
    try "LUT_3D_SIZE 2\n0 0 0\n".write(to: file, atomically: true, encoding: .utf8)
    XCTAssertThrowsError(try ColorCube.read(file))
  }
  func testConfigurationDefaultsRoundTripAndValidation() throws {
    let c = try Configuration.parse("[output]\nquality=80\n")
    XCTAssertEqual(c.output.quality, 80)
    XCTAssertEqual(c.watermark.margin, 160)
    XCTAssertEqual(try Configuration.parse(c.toml).watermark.fontSize, 0.01)
    XCTAssertThrowsError(try Configuration.parse("[output]\nquality=101"))
    XCTAssertThrowsError(try Configuration.parse("[watermark]\ncolor='not-hex'"))
    XCTAssertThrowsError(try Configuration.parse("[watermark]\nopacity=nan"))
    XCTAssertThrowsError(try Configuration.parse("[output]\nquality='95'"))
  }
  func testTemplateExpressionsAndErrors() throws {
    var t = Template()
    XCTAssertEqual(try t.render("{{upper `}}`}}", variables: [:]), "}}")
    XCTAssertEqual(
      try t.render("{{formatDateTime .DateTimeRaw `2006-01-02`}}", variables: ["DateTimeRaw": ""]),
      "")
    XCTAssertEqual(
      try t.render(
        "{{.Make | upper}} {{replace \"a b\" \" \" \"_\"}}", variables: ["Make": "Sony"]),
      "SONY a_b")
    XCTAssertEqual(
      try t.render(
        "{{formatDateTime .DateTimeRaw \"2006年01月02日 15:04:05\"}}",
        variables: ["DateTimeRaw": "2025:08:30 18:40:41"]), "2025年08月30日 18:40:41")
    XCTAssertFalse(try t.render("{{formatDateTime (now) \"2006-01-02\"}}", variables: [:]).isEmpty)
    XCTAssertEqual(try t.render(" x  {{- upper `hi` -}}  y", variables: [:]), " xHIy")
    t.functions["double"] = { $0.joined() + $0.joined() }
    XCTAssertEqual(try t.render("{{double \"a\"}}", variables: [:]), "aa")
    for invalid in ["{{.Missing}}", "{{upper}}", "{{if .Make}}", "{{upper \"abc}}", "{{(now}}"] {
      XCTAssertThrowsError(try t.render(invalid, variables: [:]))
    }
    XCTAssertEqual(try t.render("{{randomInt 7 7}}", variables: [:]), "7")
    for _ in 0..<20 { XCTAssertEqual(try t.render("{{random 0}}", variables: [:]), "0") }
  }
  func testIDMigrationConcurrencyAndCorruption() throws {
    let dir = try temporary()
    let old = dir.appendingPathComponent("old.json")
    let new = dir.appendingPathComponent("data/id.json")
    try Data("42".utf8).write(to: old)
    let store = IDStore(url: new, legacyURLs: [old])
    XCTAssertEqual(try store.value(increment: false), 42)
    XCTAssertEqual(try store.value(increment: true), 43)
    let lock = NSLock()
    var ids = [Int]()
    var errors = [Error]()
    DispatchQueue.concurrentPerform(iterations: 20) { _ in
      do {
        let id = try store.value(increment: true)
        lock.lock()
        ids.append(id)
        lock.unlock()
      } catch {
        lock.lock()
        errors.append(error)
        lock.unlock()
      }
    }
    XCTAssertTrue(errors.isEmpty)
    XCTAssertEqual(ids.sorted(), Array(44...63))
    try Data("invalid".utf8).write(to: new)
    XCTAssertThrowsError(try store.value(increment: true))
  }
  func testOutputQualityFormatMetadataAndOrientation() throws {
    let dir = try temporary()
    let input = dir.appendingPathComponent("input.jpg")
    let cg = context.createCGImage(
      solid(0.7, 0.1, 0.2, width: 12, height: 8), from: CGRect(x: 0, y: 0, width: 12, height: 8))!
    let dest = CGImageDestinationCreateWithURL(
      input as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(
      dest, cg,
      [
        kCGImagePropertyOrientation: 6,
        kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "TEST"],
      ] as CFDictionary)
    XCTAssertTrue(CGImageDestinationFinalize(dest))
    let pipeline = Pipeline(software: true)
    let d = try pipeline.open(input)
    XCTAssertEqual(d.image.extent.size, CGSize(width: 8, height: 12))
    var config = Configuration()
    config.output.format = "png"
    let out = try Pipeline.outputURL(
      input: input, output: nil, suffix: "_adjusted", configuration: config)
    XCTAssertEqual(out.lastPathComponent, "input_adjusted.png")
    try pipeline.write(d, to: out, configuration: config)
    let read = try pipeline.open(out)
    XCTAssertEqual(read.image.extent.size, d.image.extent.size)
    XCTAssertEqual(read.metadata.variables["Make"], "TEST")
    XCTAssertEqual(read.metadata.variables["Orientation"], "1")
    XCTAssertThrowsError(try pipeline.write(d, to: input, configuration: config))
    XCTAssertThrowsError(
      try pipeline.write(d, to: dir.appendingPathComponent("wrong.jpg"), configuration: config))
    let raw = URL(fileURLWithPath: "/tmp/photo.RW2")
    XCTAssertEqual(
      try Pipeline.outputURL(
        input: raw, output: nil, suffix: "_adjusted", configuration: Configuration()
      ).lastPathComponent, "photo_adjusted.jpg")
  }
}
