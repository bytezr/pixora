import XCTest
@testable import XpixCore

extension CoreTests {
  func testCurveInsertionMovementDeletionAndEndpoints() throws {
    var points = [ColorGrade.CurvePoint(x: 0, y: 0), .init(x: 1, y: 1)]
    XCTAssertEqual(PointCurve.insert(.init(x: 0.4, y: 0.7), into: &points), 1)
    XCTAssertNil(PointCurve.insert(.init(x: 0.401, y: 0.5), into: &points))
    XCTAssertNil(PointCurve.insert(.init(x: .nan, y: 0.5), into: &points))
    PointCurve.move(1, to: .init(x: 2, y: -1), in: &points)
    XCTAssertLessThan(points[1].x, 1)
    XCTAssertEqual(points[1].y, 0)
    // An end moves in too, but never past its neighbour.
    PointCurve.move(0, to: .init(x: 0.5, y: 0.2), in: &points)
    XCTAssertGreaterThan(points[0].x, 0)
    XCTAssertLessThan(points[0].x, points[1].x)
    XCTAssertEqual(points[0].y, 0.2)
    PointCurve.move(0, to: .init(x: -1, y: 0.2), in: &points)
    XCTAssertEqual(points[0].x, 0)
    // The white end moved in: beyond it the curve holds its value, so white clips.
    var white = ColorGrade.CurvePoint.linear
    PointCurve.move(white.count - 1, to: .init(x: 0.9, y: 1), in: &white)
    XCTAssertEqual(white[white.count - 1].x, 0.9, accuracy: 1e-6)
    XCTAssertTrue(PointCurve.isValid(white))
    XCTAssertEqual(ColorGrade.curveFunction(white)(0.95), 1, accuracy: 1e-6)
    XCTAssertFalse(PointCurve.remove(0, from: &points))
    XCTAssertFalse(PointCurve.remove(points.count - 1, from: &points))
    XCTAssertTrue(PointCurve.remove(1, from: &points))
    XCTAssertEqual(points.count, 2)
    XCTAssertTrue(PointCurve.isValid(points))
  }

  func testCurveAcceptsVariablePointCountsAndRejectsMalformedChannels() throws {
    for count in [2, 3, 8, 32] {
      var grade = ColorGrade()
      grade.redCurve = (0..<count).map {
        let x = Float($0) / Float(count - 1)
        return .init(x: x, y: x * x)
      }
      XCTAssertNoThrow(try grade.validate())
      let map = ColorGrade.curveFunction(grade.redCurve)
      for point in grade.redCurve { XCTAssertEqual(map(Double(point.x)), Double(point.y), accuracy: 1e-6) }
      if count == 32 { XCTAssertNil(PointCurve.insert(.init(x: 0.01, y: 0.01), into: &grade.redCurve)) }
    }
    for invalid: [ColorGrade.CurvePoint] in [[], [.init(x: 0, y: 0)],
        [.init(x: 0, y: 0), .init(x: 0, y: 1)],
        [.init(x: 0, y: .nan), .init(x: 1, y: 1)],
        [.init(x: 0.5, y: 0), .init(x: 0.4, y: 1)]] {
      var grade = ColorGrade()
      grade.blueCurve = invalid
      XCTAssertThrowsError(try grade.validate())
    }
  }

  func testCurveIdentityWithExtraOrRemovedAnchorsSkipsLUT() {
    var grade = ColorGrade()
    grade.curve = [.init(x: 0, y: 0), .init(x: 1, y: 1)]
    PointCurve.insert(.init(x: 0.6, y: 0.6), into: &grade.greenCurve)
    XCTAssertTrue(grade.isNeutral)
    XCTAssertNil(grade.cubeData())
  }

  func testRGBCurvesOnlyChangeTheirOwnChannelAndComposeAfterMaster() throws {
    let baseline = pixel(solid(0.4, 0.4, 0.4))
    for (component, channel) in [ColorGrade.CurveChannel.red, .green, .blue].enumerated() {
      var grade = ColorGrade()
      grade[channel] = [.init(x: 0, y: 0.2), .init(x: 1, y: 1)]
      let output = pixel(try grade.apply(to: solid(0.4, 0.4, 0.4)))
      for index in 0..<3 {
        if index == component { XCTAssertGreaterThan(output[index], baseline[index] + 0.03) }
        else { XCTAssertEqual(output[index], baseline[index], accuracy: 0.003) }
      }
      grade.curve = [.init(x: 0, y: 0), .init(x: 1, y: 0.7)]
      let combined = pixel(try grade.apply(to: solid(0.4, 0.4, 0.4)))
      let master = ColorGrade.curveFunction(grade.curve)
      let separate = ColorGrade.curveFunction(grade[channel])
      let expected = separate(master(perceived(baseline[component])))
      XCTAssertEqual(perceived(combined[component]), expected, accuracy: 0.006)
      XCTAssertNotEqual(grade.cubeKey, ColorGrade().cubeKey)
    }
  }

  func testCurveOldEditsDecodeAndAllChannelsRoundTrip() throws {
    var grade = ColorGrade()
    grade.curve = [.init(x: 0, y: 0), .init(x: 0.5, y: 0.6), .init(x: 1, y: 1)]
    var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(grade)) as? [String: Any])
    for key in ["lumaCurve", "redCurve", "greenCurve", "blueCurve"] { legacy.removeValue(forKey: key) }
    let decoded = try JSONDecoder().decode(ColorGrade.self, from: JSONSerialization.data(withJSONObject: legacy))
    XCTAssertEqual(decoded, grade)
    for channel in ColorGrade.CurveChannel.allCases {
      grade[channel] = [.init(x: 0, y: 0.1), .init(x: 0.3, y: 0.6), .init(x: 1, y: 0.9)]
    }
    XCTAssertEqual(try JSONDecoder().decode(ColorGrade.self, from: JSONEncoder().encode(grade)), grade)
  }

  func testNonMonotonicCurveDoesNotOvershootAnchors() {
    let points: [ColorGrade.CurvePoint] = [.init(x: 0, y: 0), .init(x: 0.2, y: 0.8),
      .init(x: 0.4, y: 0.1), .init(x: 0.8, y: 0.9), .init(x: 1, y: 0.6)]
    let map = ColorGrade.curveFunction(points)
    for (a, b) in zip(points, points.dropFirst()) {
      for step in 0...100 {
        let y = map(Double(a.x) + Double(b.x - a.x) * Double(step) / 100)
        XCTAssertGreaterThanOrEqual(y, Double(min(a.y, b.y)) - 1e-6)
        XCTAssertLessThanOrEqual(y, Double(max(a.y, b.y)) + 1e-6)
      }
    }
  }
}

extension CoreTests {
  func testNewCurvesStartWithOnlyEndpointsAndLegacyFivePointsRemainValid() throws {
    let grade = ColorGrade()
    for channel in ColorGrade.CurveChannel.allCases { XCTAssertEqual(grade[channel].count, 2) }
    var legacy = grade
    legacy.curve = [0, 0.25, 0.5, 0.75, 1].map { .init(x: Float($0), y: Float($0)) }
    XCTAssertNoThrow(try legacy.validate())
    XCTAssertTrue(legacy.isNeutral)
    XCTAssertNil(legacy.cubeData())
  }

  func testLumaCurveChangesBrightnessPreservingChannelRatios() throws {
    let before = pixel(solid(0.6, 0.4, 0.2))
    var grade = ColorGrade()
    grade.lumaCurve = [.init(x: 0, y: 0), .init(x: 1, y: 0.8)]
    let after = pixel(try grade.apply(to: solid(0.6, 0.4, 0.2)))
    XCTAssertLessThan(after[0], before[0])
    XCTAssertEqual(after[0] / after[1], before[0] / before[1], accuracy: 0.04)
    XCTAssertEqual(after[1] / after[2], before[1] / before[2], accuracy: 0.04)
    XCTAssertFalse(grade.isNeutral)
    XCTAssertNotEqual(grade.cubeKey, ColorGrade().cubeKey)
    XCTAssertEqual(try JSONDecoder().decode(ColorGrade.self, from: JSONEncoder().encode(grade)), grade)
    grade.lumaCurve[0].y = 0.15
    let lifted = pixel(try grade.apply(to: solid(0, 0, 0)))
    XCTAssertGreaterThan(lifted[0], 0.01)
    XCTAssertEqual(lifted[0], lifted[1], accuracy: 0.001)
    XCTAssertEqual(lifted[1], lifted[2], accuracy: 0.001)
  }
}
