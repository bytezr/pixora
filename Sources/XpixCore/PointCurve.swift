import Foundation

extension ColorGrade {
  public enum CurveChannel: String, CaseIterable, Identifiable, Sendable {
    case master, luma, red, green, blue
    public var id: Self { self }
  }

  public subscript(channel: CurveChannel) -> [CurvePoint] {
    get {
      switch channel {
      case .master: curve
      case .luma: lumaCurve
      case .red: redCurve
      case .green: greenCurve
      case .blue: blueCurve
      }
    }
    set {
      switch channel {
      case .master: curve = newValue
      case .luma: lumaCurve = newValue
      case .red: redCurve = newValue
      case .green: greenCurve = newValue
      case .blue: blueCurve = newValue
      }
    }
  }
}

/// Shared editing constraints. Endpoints stay present and anchors cannot cross.
/// The ends may move inwards as well as up and down: an end moved in holds its
/// value beyond it, which is how the black or white point is clipped, as in
/// Lightroom. The same arrays feed the drawing, preview and full-resolution export.
public enum PointCurve {
  public static let maximumPoints = 32
  public static let minimumSpacing: Float = 1 / 255

  public static func isValid(_ points: [ColorGrade.CurvePoint]) -> Bool {
    (2...maximumPoints).contains(points.count)
      && points.allSatisfy { $0.x.isFinite && $0.y.isFinite && (0...1).contains($0.x) && (0...1).contains($0.y) }
      && zip(points, points.dropFirst()).allSatisfy { $0.x < $1.x }
  }

  public static func isIdentity(_ points: [ColorGrade.CurvePoint]) -> Bool {
    isValid(points) && points.allSatisfy { $0.x == $0.y }
  }

  static func canonical(_ points: [ColorGrade.CurvePoint]) -> [ColorGrade.CurvePoint] {
    isIdentity(points) ? ColorGrade.CurvePoint.linear : points
  }

  @discardableResult
  public static func insert(_ point: ColorGrade.CurvePoint, into points: inout [ColorGrade.CurvePoint]) -> Int? {
    guard isValid(points), points.count < maximumPoints,
      point.x.isFinite, point.y.isFinite, (0...1).contains(point.y),
      let index = points.firstIndex(where: { $0.x > point.x }), index > 0,
      point.x - points[index - 1].x >= minimumSpacing,
      points[index].x - point.x >= minimumSpacing else { return nil }
    points.insert(point, at: index)
    return index
  }

  public static func move(_ index: Int, to point: ColorGrade.CurvePoint, in points: inout [ColorGrade.CurvePoint]) {
    guard points.indices.contains(index), point.x.isFinite, point.y.isFinite else { return }
    var updated = points[index]
    updated.y = min(1, max(0, point.y))
    // Each anchor stays between its neighbours — or the edge, for an end.
    // Imported curves may have narrower gaps than the editor creates.
    let low = index > 0 ? points[index - 1].x : 0
    let high = index < points.count - 1 ? points[index + 1].x : 1
    let gap = min(minimumSpacing, (high - low) / 3)
    updated.x = min(index < points.count - 1 ? high - gap : 1, max(index > 0 ? low + gap : 0, point.x))
    if points[index] != updated { points[index] = updated }
  }

  @discardableResult
  public static func remove(_ index: Int, from points: inout [ColorGrade.CurvePoint]) -> Bool {
    guard index > 0, index < points.count - 1 else { return false }
    points.remove(at: index)
    return true
  }
}
