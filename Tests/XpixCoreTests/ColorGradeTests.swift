import CoreImage
import XCTest

@testable import XpixCore

extension CoreTests {
  func graded(_ edit: (inout ColorGrade) -> Void, _ r: CGFloat, _ g: CGFloat, _ b: CGFloat) throws -> [Float] {
    var grade = ColorGrade()
    edit(&grade)
    return pixel(try grade.apply(to: solid(r, g, b)))
  }
  func testColorGradeNeutralChangesNothing() throws {
    let input = solid(0.6, 0.3, 0.1)
    let output = try ColorGrade().apply(to: input)
    for (a, b) in zip(pixel(input), pixel(output)) { XCTAssertEqual(a, b, accuracy: 0.002) }
    XCTAssertTrue(ColorGrade().isNeutral)
    XCTAssertNil(ColorGrade().cubeData())
  }
  /// Perceived brightness (the histogram's axis) of a linear value.
  func perceived(_ linear: Float) -> Double { Transfer.encode(Double(linear)) }
  /// A grey at `level` perceived brightness, graded; returns perceived output.
  func gradedGrey(_ level: Double, _ edit: (inout ColorGrade) -> Void) throws -> Double {
    let v = CGFloat(level)
    var grade = ColorGrade()
    edit(&grade)
    return perceived(pixel(try grade.apply(to: solid(v, v, v)))[0])
  }
  func testColorGradeLightSlidersMoveTheirOwnRange() throws {
    let mid = pixel(solid(0.2, 0.2, 0.2))[0]
    XCTAssertEqual(try graded({ $0.exposure = 1 }, 0.2, 0.2, 0.2)[0] / mid, 2, accuracy: 0.02)
    let grey = try (0...10).map { try gradedGrey(Double($0) / 10) { _ in } }
    func delta(_ level: Int, _ edit: (inout ColorGrade) -> Void) throws -> Double {
      try gradedGrey(Double(level) / 10, edit) - grey[level]
    }
    // Contrast turns around middle grey: a dark tone darker, a light one lighter.
    XCTAssertLessThan(try delta(2) { $0.contrast = 100 }, -0.02)
    XCTAssertGreaterThan(try delta(7) { $0.contrast = 100 }, 0.02)
    // Shadows work below the middle, highlights above it, each little on the other side.
    XCTAssertGreaterThan(try delta(2) { $0.shadows = 100 }, 0.08)
    XCTAssertLessThan(try delta(8) { $0.shadows = 100 }, 0.02)
    XCTAssertLessThan(try delta(8) { $0.highlights = -100 }, -0.06)
    XCTAssertGreaterThan(try delta(2) { $0.highlights = -100 }, -0.02)
    // Whites and blacks move the white and black points: +100 clips the top, −100 the bottom.
    XCTAssertEqual(try gradedGrey(0.95) { $0.whites = 100 }, 1, accuracy: 0.005)
    XCTAssertLessThan(try gradedGrey(1) { $0.whites = -100 }, 0.95)
    XCTAssertEqual(try gradedGrey(0.05) { $0.blacks = -100 }, 0, accuracy: 0.005)
    XCTAssertGreaterThan(try gradedGrey(0) { $0.blacks = 100 }, 0.02)
  }
  func testBehaviorMonotoneCurveLimitsBothSlopesOnAShallowInterval() {
    // The middle interval has secant 0.25 and normalized tangents (3, 4).
    // Limiting their length to 3 scales both by 3/5.
    let curve = MonotoneCurve(xs: [0, 0.25, 0.75, 1], ys: [0, 0.3125, 0.4375, 0.875])
    XCTAssertEqual(curve.slopes[0], 1.25)
    XCTAssertEqual(curve.slopes[1], 0.45, accuracy: 1e-12)
    XCTAssertEqual(curve.slopes[2], 0.60, accuracy: 1e-12)
    XCTAssertEqual(curve.slopes[3], 1.75)
  }
  func testToneCurveNeverTurnsABrighterToneDarker() {
    let settings: [(String, [Float])] = [
      ("contrast", [100, -100]), ("highlights", [100, -100]), ("shadows", [100, -100]),
      ("whites", [100, -100]), ("blacks", [100, -100]),
    ]
    func curve(_ values: [String: Float]) -> ToneCurve {
      ToneCurve(contrast: values["contrast"] ?? 0, highlights: values["highlights"] ?? 0,
                shadows: values["shadows"] ?? 0, whites: values["whites"] ?? 0,
                blacks: values["blacks"] ?? 0, headroom: Transfer.encode(2))
    }
    var cases: [[String: Float]] = settings.flatMap { name, values in values.map { [name: $0] } }
    // Sliders pulling against each other, the combinations that cross anchors.
    cases += [["shadows": 100, "highlights": -100], ["shadows": -100, "highlights": 100],
              ["blacks": 100, "shadows": -100], ["whites": -100, "highlights": 100],
              ["contrast": 100, "shadows": 100, "highlights": -100, "whites": 100, "blacks": -100],
              ["contrast": -100, "shadows": -100, "highlights": 100, "whites": -100, "blacks": 100]]
    for values in cases {
      let tone = curve(values)
      var last = -1.0
      for i in 0...3000 {
        let y = tone(Transfer.encode(2) * Double(i) / 3000)
        XCTAssertGreaterThanOrEqual(y, last - 1e-9, "\(values) at \(i)")
        XCTAssertLessThanOrEqual(y, 1 + 1e-9)
        last = y
      }
    }
    // With nothing moved it is the identity up to white.
    let neutral = curve([:])
    for i in 0...100 { XCTAssertEqual(neutral(Double(i) / 100), Double(i) / 100, accuracy: 1e-9) }
  }
  func testHighlightRecoveryReachesAboveWhite() {
    let top = Transfer.encode(2)
    let recover = ToneCurve(contrast: 0, highlights: -100, shadows: 0, whites: 0, blacks: 0, headroom: top)
    let neutral = ToneCurve(contrast: 0, highlights: 0, shadows: 0, whites: 0, blacks: 0, headroom: top)
    // Untouched, everything above white is white.
    XCTAssertEqual(neutral(Transfer.encode(1.5)), 1, accuracy: 1e-9)
    // Recovered: white and 1.5 stops… of headroom come back below 1 as distinct tones.
    let white = recover(1), over = recover(Transfer.encode(1.5))
    XCTAssertLessThan(white, 0.97)
    XCTAssertGreaterThan(over, white + 0.005)
    XCTAssertLessThan(over, 1)
  }
  func testToneScalingKeepsSaturatedColoursInGamutAndOnHue() throws {
    let lifted = try graded({ $0.shadows = 100; $0.exposure = 1 }, 0.9, 0.05, 0.05)
    XCTAssertLessThanOrEqual(lifted[0...2].max()!, 1.001)
    XCTAssertGreaterThan(lifted[0], lifted[1] * 3)
    XCTAssertEqual(lifted[1], lifted[2], accuracy: 0.01)
  }
  func testColorGradeBrighteningRollsHighlightsOffInsteadOfClipping() throws {
    // Two bright greys stay two tones after +1 EV, both below and short of white.
    let a = try graded({ $0.exposure = 1 }, 0.85, 0.85, 0.85)[0]
    let b = try graded({ $0.exposure = 1 }, 0.95, 0.95, 0.95)[0]
    XCTAssertGreaterThan(b - a, 0.01)
    XCTAssertLessThanOrEqual(b, 1.001)
    XCTAssertGreaterThan(a, pixel(solid(0.85, 0.85, 0.85))[0])
    // White is still white.
    XCTAssertEqual(try graded({ $0.exposure = 1 }, 1, 1, 1)[0], 1, accuracy: 0.01)
  }
  func testColorGradeTemperatureWarmsAndTintGoesMagenta() throws {
    let warm = try graded({ $0.temperature = 60 }, 0.5, 0.5, 0.5)
    XCTAssertGreaterThan(warm[0], warm[2])
    let cool = try graded({ $0.temperature = -60 }, 0.5, 0.5, 0.5)
    XCTAssertLessThan(cool[0], cool[2])
    let magenta = try graded({ $0.tint = 60 }, 0.5, 0.5, 0.5)
    XCTAssertLessThan(magenta[1], magenta[0])
    XCTAssertLessThan(magenta[1], magenta[2])
  }
  func testColorGradeVibranceFavoursDullColoursAndSaturationGoesToGrey() throws {
    func spread(_ p: [Float]) -> Float { p[0...2].max()! - p[0...2].min()! }
    let dull = pixel(solid(0.45, 0.5, 0.6)), vivid = pixel(solid(0.1, 0.3, 0.9))
    let dullGain = spread(try graded({ $0.vibrance = 100 }, 0.45, 0.5, 0.6)) / spread(dull)
    let vividGain = spread(try graded({ $0.vibrance = 100 }, 0.1, 0.3, 0.9)) / spread(vivid)
    XCTAssertGreaterThan(dullGain, vividGain)
    XCTAssertLessThan(spread(try graded({ $0.saturation = -100 }, 0.8, 0.2, 0.1)), 0.01)
  }
  func testColorGradeHSLActsOnItsBandOnly() throws {
    let red = try graded({ $0.hsl[ColorGrade.Band.red.rawValue].saturation = -100 }, 0.8, 0.05, 0.05)
    XCTAssertLessThan(red[0] - red[1], 0.1)
    let blueIn = pixel(solid(0.05, 0.1, 0.8))
    let blueOut = try graded({ $0.hsl[ColorGrade.Band.red.rawValue].saturation = -100 }, 0.05, 0.1, 0.8)
    for (a, b) in zip(blueIn, blueOut) { XCTAssertEqual(a, b, accuracy: 0.02) }
    let greyOut = try graded({ $0.hsl[ColorGrade.Band.red.rawValue].saturation = -100 }, 0.4, 0.4, 0.4)
    for (a, b) in zip(pixel(solid(0.4, 0.4, 0.4)), greyOut) { XCTAssertEqual(a, b, accuracy: 0.01) }
    // Blue darkened, the sky move: luminance drops, the hue stays blue.
    let sky = try graded({ $0.hsl[ColorGrade.Band.blue.rawValue].luminance = -100 }, 0.1, 0.3, 0.9)
    XCTAssertLessThan(sky[2], pixel(solid(0.1, 0.3, 0.9))[2])
    XCTAssertGreaterThan(sky[2], sky[0])
  }
  func testColorGradeCurveLiftsBlackForFadeAndGradingTintsItsRange() throws {
    // Lifting the curve's black end: true black becomes dark grey.
    let faded = try graded({ $0.curve[0].y = 0.15 }, 0, 0, 0)
    XCTAssertGreaterThan(faded[0], 0.01)
    // Shadows graded blue: a dark grey turns blue, a light grey barely moves.
    func blueShadows(_ g: inout ColorGrade) {
      g.grading[ColorGrade.Range.shadows.rawValue] = { var t = ColorGrade.Tone(); t.hue = 220; t.saturation = 100; return t }()
    }
    let dark = try graded(blueShadows, 0.15, 0.15, 0.15)
    XCTAssertGreaterThan(dark[2] - dark[0], 0.005)
    let light = try graded(blueShadows, 0.9, 0.9, 0.9)
    XCTAssertLessThan(light[2] - light[0], dark[2] - dark[0])
  }
  func testColorGradeCurveIsMonotoneAndIdentityByDefault() {
    let identity = ColorGrade.curveFunction(ColorGrade.CurvePoint.linear)
    for x in stride(from: 0.0, through: 1, by: 0.05) { XCTAssertEqual(identity(x), x, accuracy: 1e-9) }
    var grade = ColorGrade()
    grade.curve = [0, 0.25, 0.5, 0.75, 1].map { .init(x: Float($0), y: Float($0)) }
    grade.curve[1].y = 0.1
    grade.curve[3].y = 0.95
    let s = ColorGrade.curveFunction(grade.curve)
    var last = -1.0
    for x in stride(from: 0.0, through: 1, by: 0.01) {
      XCTAssertGreaterThanOrEqual(s(x), last - 1e-12)
      last = s(x)
    }
  }
  func testColorGradeBandWeightsBlendNeighboursAndSumToOne() {
    for hue in stride(from: 0.0, to: 360, by: 7.5) {
      XCTAssertEqual(ColorGrade.weights(hue: hue).reduce(0, +), 1, accuracy: 1e-9, "hue \(hue)")
    }
    XCTAssertEqual(ColorGrade.weights(hue: 120)[ColorGrade.Band.green.rawValue], 1, accuracy: 1e-9)
    let between = ColorGrade.weights(hue: 90)
    XCTAssertEqual(between[ColorGrade.Band.yellow.rawValue], 0.5, accuracy: 1e-9)
    XCTAssertEqual(between[ColorGrade.Band.green.rawValue], 0.5, accuracy: 1e-9)
    XCTAssertEqual(ColorGrade.weights(hue: 330)[ColorGrade.Band.red.rawValue], 0.5, accuracy: 1e-9)
  }
  func testColorGradeEffectsKeepExtentAndDehazeDeepensHaze() throws {
    var grade = ColorGrade()
    grade.texture = 50; grade.clarity = 60; grade.dehaze = 40; grade.sharpness = 40
    grade.noiseReduction = 50; grade.colorNoiseReduction = 50
    let input = solid(0.5, 0.4, 0.3, width: 64, height: 48)
    XCTAssertEqual(try grade.apply(to: input, scale: 0.5).extent, input.extent)
    grade.texture = -50; grade.clarity = -60; grade.dehaze = -40
    XCTAssertEqual(try grade.apply(to: input).extent, input.extent)
    // Haze lifts the darkest channel; taking it out lowers that channel.
    let hazy = try graded({ $0.dehaze = 80 }, 0.6, 0.65, 0.7)
    XCTAssertLessThan(hazy[0], pixel(solid(0.6, 0.65, 0.7))[0])
  }
  func testColorGradeRejectsOutOfRangeAndRoundTrips() throws {
    var grade = ColorGrade()
    grade.exposure = 9
    XCTAssertThrowsError(try grade.validate())
    grade = ColorGrade()
    grade.curve = [.init(x: 0, y: 0), .init(x: 0.5, y: 0.5), .init(x: 0.2, y: 0.7), .init(x: 1, y: 1)] // out of order
    XCTAssertThrowsError(try grade.validate())
    grade = ColorGrade()
    grade.contrast = 30; grade.hsl[3].hue = -20; grade.grading[2].hue = 40
    let decoded = try JSONDecoder().decode(ColorGrade.self, from: try JSONEncoder().encode(grade))
    XCTAssertEqual(decoded, grade)
  }
  /// Left half red, right half blue, 4×2.
  func halves() -> CIImage {
    solid(1, 0, 0, width: 2, height: 2).composited(over: solid(0, 0, 1, width: 4, height: 2))
  }
  func testGeometryTurnsClockwiseAndMirrorsAsShown() throws {
    var grade = ColorGrade()
    grade.rotate(clockwise: true)
    let turned = try grade.apply(to: halves())
    XCTAssertEqual(turned.extent.size, CGSize(width: 2, height: 4))
    // Clockwise: what was on the left is now on top (high y in Core Image).
    XCTAssertGreaterThan(pixel(turned, x: 0, y: 3)[0], 0.9)
    XCTAssertGreaterThan(pixel(turned, x: 0, y: 0)[2], 0.9)
    grade = ColorGrade()
    grade.mirror()
    let flipped = try grade.apply(to: halves())
    XCTAssertGreaterThan(pixel(flipped, x: 3, y: 0)[0], 0.9)
    XCTAssertGreaterThan(pixel(flipped, x: 0, y: 0)[2], 0.9)
    // Four turns, or two flips, are the identity.
    grade = ColorGrade()
    for _ in 0..<4 { grade.rotate(clockwise: true) }
    XCTAssertFalse(grade.hasGeometry)
    grade.mirror(); grade.mirror()
    XCTAssertFalse(grade.hasGeometry)
  }
  func testCropKeepsItsContentThroughTurnsAndFlips() throws {
    // Keep the left half (red) of the 4×2 photo.
    var grade = ColorGrade()
    grade.crop = ColorGrade.Crop(x: 0, y: 0, width: 0.5, height: 1)
    let kept = try grade.apply(to: halves())
    XCTAssertEqual(kept.extent.size, CGSize(width: 2, height: 2))
    XCTAssertGreaterThan(pixel(kept, x: 1, y: 1)[0], 0.9)
    // Turned, flipped and turned back: still only red.
    grade.rotate(clockwise: true)
    grade.mirror()
    grade.rotate(clockwise: false)
    let moved = try grade.apply(to: halves())
    XCTAssertEqual(moved.extent.size.width * moved.extent.size.height, 4)
    for x in 0..<Int(moved.extent.width) {
      for y in 0..<Int(moved.extent.height) { XCTAssertGreaterThan(pixel(moved, x: CGFloat(x), y: CGFloat(y))[0], 0.9) }
    }
    // The whole photo, for the crop tool, is not cropped.
    XCTAssertEqual(try grade.apply(to: halves(), scale: 1, cropped: false).extent.width * 1, 4)
    grade.crop = ColorGrade.Crop(x: 0.6, y: 0, width: 0.6, height: 1)
    XCTAssertThrowsError(try grade.validate())
  }
  func testStraighteningKeepsTheFrameFilledAndTurnsWithTheGeometry() throws {
    var grade = ColorGrade()
    grade.angle = 12
    XCTAssertTrue(grade.hasGeometry)
    let turned = try grade.apply(to: halves())
    // The frame keeps its size and no corner is left empty.
    XCTAssertEqual(turned.extent.size, CGSize(width: 4, height: 2))
    for (x, y) in [(0, 0), (3, 0), (0, 1), (3, 1)] {
      XCTAssertEqual(pixel(turned, x: CGFloat(x), y: CGFloat(y))[3], 1, accuracy: 0.001)
    }
    XCTAssertGreaterThan(pixel(turned, x: 0, y: 1)[0], 0.9)
    XCTAssertGreaterThan(pixel(turned, x: 3, y: 0)[2], 0.9)
    // Growing to cover: none at 0°, the long side over the short at 45°.
    XCTAssertEqual(ColorGrade.straightenScale(angle: 0, aspect: 2), 1, accuracy: 1e-9)
    XCTAssertEqual(ColorGrade.straightenScale(angle: -45, aspect: 0.5), 3 * sqrt(0.5), accuracy: 1e-9)
    // The transform tool is shown the photo unstraightened; 修改前 keeps the angle.
    XCTAssertEqual(try grade.apply(to: halves(), scale: 1, cropped: false).extent.size, CGSize(width: 4, height: 2))
    XCTAssertEqual(grade.geometryOnly.angle, 12)
    // A mirror as shown turns the other way; a quarter turn keeps it.
    grade.mirror()
    XCTAssertEqual(grade.angle, -12)
    grade.rotate(clockwise: true)
    XCTAssertEqual(grade.angle, -12)
    grade.angle = 46
    XCTAssertThrowsError(try grade.validate())
  }
  func testDistortionCorrectionKeepsTheFrameFilledAndMovesTheMiddle() throws {
    // A 64×32 photo, red on the left half, blue on the right.
    let photo = solid(1, 0, 0, width: 32, height: 32).composited(over: solid(0, 0, 1, width: 64, height: 32))
    var grade = ColorGrade()
    for amount: Float in [-100, 100] {
      grade.distortion = amount
      XCTAssertTrue(grade.hasGeometry)
      let out = try grade.apply(to: photo)
      XCTAssertEqual(out.extent.size, CGSize(width: 64, height: 32))
      for (x, y) in [(0, 0), (63, 0), (0, 31), (63, 31), (32, 0), (0, 16)] {
        XCTAssertEqual(pixel(out, x: CGFloat(x), y: CGFloat(y))[3], 1, accuracy: 0.001, "\(amount) at \(x),\(y)")
      }
      // Radial about the centre: the halves stay on their sides.
      XCTAssertGreaterThan(pixel(out, x: 4, y: 16)[0], 0.9)
      XCTAssertGreaterThan(pixel(out, x: 60, y: 16)[2], 0.9)
    }
    // A red column near the left edge: correcting barrel takes each point from
    // nearer the centre, so the column lands further out.
    let column = solid(1, 0, 0, width: 2, height: 32).transformed(by: CGAffineTransform(translationX: 8, y: 0))
      .composited(over: solid(0, 0, 0, width: 64, height: 32))
    grade.distortion = 100
    let moved = try grade.apply(to: column)
    XCTAssertLessThan(pixel(moved, x: 8, y: 16)[0], 0.5)
    XCTAssertGreaterThan((0..<8).map { pixel(moved, x: CGFloat($0), y: 16)[0] }.max()!, 0.5)
    grade.distortion = 101
    XCTAssertThrowsError(try grade.validate())
  }
  func testVignetteDarkensOrLightensTheCornersAndLeavesTheCentre() throws {
    let grey = solid(0.2, 0.2, 0.2, width: 60, height: 40)
    let base = pixel(grey, x: 30, y: 20)[0]
    var grade = ColorGrade()
    grade.vignette = 80
    let dark = try grade.apply(to: grey)
    XCTAssertEqual(dark.extent, grey.extent)
    XCTAssertEqual(pixel(dark, x: 30, y: 20)[0], base, accuracy: 0.002)
    XCTAssertLessThan(pixel(dark, x: 0, y: 0)[0], base * 0.5)
    grade.vignette = -80
    XCTAssertGreaterThan(pixel(try grade.apply(to: grey), x: 59, y: 39)[0], base * 3)
    // A later start leaves more of the photo alone.
    grade.vignette = 80; grade.vignetteMidpoint = 100
    XCTAssertEqual(pixel(try grade.apply(to: grey), x: 50, y: 20)[0], base, accuracy: 0.003)
  }
  func testGrainTexturesMidtonesKeepsExtentAndIsOffByDefault() throws {
    let input = solid(0.2, 0.2, 0.2, width: 64, height: 64)
    var grade = ColorGrade()
    XCTAssertEqual(pixel(try grade.apply(to: input), x: 10, y: 10)[0], pixel(input, x: 10, y: 10)[0], accuracy: 0.001)
    grade.grain = 80
    let grainy = try grade.apply(to: input)
    XCTAssertEqual(grainy.extent, input.extent)
    let values = (0..<32).map { pixel(grainy, x: CGFloat($0 * 2), y: 20)[0] }
    XCTAssertGreaterThan(values.max()! - values.min()!, 0.01)
    grade.grain = 101
    XCTAssertThrowsError(try grade.validate())
  }
  func testEachGrainTypeTexturesLuminanceOnlyAndSparesBlackAndWhite() throws {
    for type in ColorGrade.GrainType.allCases {
      var grade = ColorGrade()
      grade.grain = 80
      grade.grainType = type
      // A colour, so a change of hue would show.
      let input = solid(0.4, 0.25, 0.1, width: 64, height: 64)
      let grainy = try grade.apply(to: input)
      XCTAssertEqual(grainy.extent, input.extent, "\(type)")
      let base = pixel(input, x: 0, y: 0)
      let samples = (0..<32).map { pixel(grainy, x: CGFloat($0 * 2), y: 20) }
      let reds = samples.map { $0[0] }
      XCTAssertGreaterThan(reds.max()! - reds.min()!, 0.01, "\(type)")
      // Luminance only: every channel scaled alike, so the ratios hold.
      for p in samples { XCTAssertEqual(p[1] / p[0], base[1] / base[0], accuracy: 1e-3, "\(type)") }
      // Black and white are left alone.
      XCTAssertEqual(pixel(try grade.apply(to: solid(0, 0, 0, width: 16, height: 16)), x: 8, y: 8)[0], 0, accuracy: 1e-6)
      XCTAssertEqual(pixel(try grade.apply(to: solid(1, 1, 1, width: 16, height: 16)), x: 8, y: 8)[0], 1, accuracy: 1e-3)
    }
  }
  /// The spread of perceived lightness, and how far its mean moved, over a flat patch.
  func lightnessSpread(_ grade: ColorGrade, luminance: CGFloat) throws -> (spread: Double, shift: Double) {
    let n = 96
    let space = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
    let input = CIImage(color: CIColor(red: luminance, green: luminance, blue: luminance, colorSpace: space)!)
      .cropped(to: CGRect(x: 0, y: 0, width: n, height: n))
    let out = try grade.apply(to: input)
    var buffer = [Float](repeating: 0, count: n * n * 4)
    buffer.withUnsafeMutableBytes {
      context.render(out, toBitmap: $0.baseAddress!, rowBytes: n * 16, bounds: out.extent, format: .RGBAf, colorSpace: space)
    }
    let values = stride(from: 0, to: buffer.count, by: 4).map { pow(Double(max(0, buffer[$0])), 1 / 2.4) }
    let mean = values.reduce(0, +) / Double(values.count)
    let spread = sqrt(values.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(values.count))
    return (spread, mean - pow(Double(luminance), 1 / 2.4))
  }
  func testGrainIsAsStrongAsItsTypeSaysAndShowsWhereItsTypeSays() throws {
    for type in ColorGrade.GrainType.allCases {
      var grade = ColorGrade()
      grade.grain = 50
      grade.grainType = type
      // Midtones: a visible spread, within a few hundredths, the average kept.
      let middle = try lightnessSpread(grade, luminance: 0.18)
      XCTAssertGreaterThan(middle.spread, 0.015, "\(type)")
      XCTAssertLessThan(middle.spread, 0.06, "\(type)")
      XCTAssertLessThan(abs(middle.shift), 0.01, "\(type)")
      // Near white it fades.
      XCTAssertLessThan(try lightnessSpread(grade, luminance: 0.95).spread, middle.spread / 4, "\(type)")
    }
    // Tabular keeps the highlights cleaner than fine grain; silver rich reaches deeper into the shadows.
    var fine = ColorGrade(); fine.grain = 50
    var tabular = fine; tabular.grainType = .tabular
    var silver = fine; silver.grainType = .silverRich
    XCTAssertLessThan(try lightnessSpread(tabular, luminance: 0.6).spread, try lightnessSpread(fine, luminance: 0.6).spread / 2)
    XCTAssertGreaterThan(try lightnessSpread(silver, luminance: 0.02).spread, try lightnessSpread(fine, luminance: 0.02).spread * 1.5)
  }
  func testKelvinReadsWarmerAsHigher() {
    XCTAssertEqual(ColorGrade.kelvin(0, base: 5200), 5200, accuracy: 1e-9)
    // The Kelvin scale and the stored value round-trip, across the RAW slider's range.
    for k in [2000.0, 3500, 5200, 8000, 12000] {
      XCTAssertEqual(ColorGrade.kelvin(ColorGrade.temperature(kelvin: k, base: 5200), base: 5200), k, accuracy: 0.01)
    }
    var grade = ColorGrade()
    grade.temperature = ColorGrade.temperature(kelvin: 2000, base: 5200)
    XCTAssertNoThrow(try grade.validate())
    XCTAssertGreaterThan(ColorGrade.kelvin(50, base: 5200), 5200)
    XCTAssertLessThan(ColorGrade.kelvin(-50, base: 5200), 5200)
  }
}
