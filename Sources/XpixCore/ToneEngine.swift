import Foundation

/// How the tone sliders behave, kept apart from the sliders themselves: the user
/// moves Contrast, Highlights, Shadows, Whites and Blacks from -100 to 100, and
/// tuning the feel of any of them changes these numbers, never what 100 means.
///
/// Every position is perceived brightness — sRGB-encoded luminance, the histogram's
/// own axis, where 0.46 is middle grey (18% linear). The sliders move the heights
/// of a few anchors on that axis and a monotone curve is drawn through them, so no
/// setting can make a brighter tone come out darker than a dimmer one.
public struct ToneTuning: Sendable, Equatable {
  /// Contrast turns around middle grey. At +100 it blends this far towards an S
  /// whose slope runs from 0.5 at the ends to 2 at the pivot, and at −100 this far
  /// the other way. Past 1 negative contrast would flatten the middle completely.
  public var contrastPivot = 0.46
  public var contrastStrength = 1.0
  public var contrastFlattening = 0.7
  /// Where the anchors sit. The ends, 0 and 1, are anchors too.
  public var deepShadow = 0.10
  public var shadow = 0.25
  public var middle = 0.46
  public var highlight = 0.75
  public var brightHighlight = 0.90
  /// How far each slider at ±100 moves the anchors it owns, in the same units.
  public var shadowLift = (deep: 0.05, shadow: 0.13, middle: 0.035)
  public var highlightLift = (middle: 0.03, highlight: 0.12, bright: 0.06)
  /// Highlights downwards also lowers white by this much, and what lies above
  /// white — RAW headroom, or a brightened photo — is eased back in below it.
  public var highlightRecovery = 0.05
  /// Whites +100 moves the white point in to 1 − this: everything above clips.
  /// Whites −100 lowers white by `whiteLower` instead.
  public var whiteClip = 0.07
  public var whiteLower = 0.08
  public var whiteLift = 0.04
  /// Blacks −100 moves the black point out to this: everything below clips.
  /// Blacks +100 lifts black by `blackLift` and the deep shadows by `blackDeepLift`.
  public var blackClip = 0.07
  /// …and lowers the deep-shadow anchor by this, so the curve leaves the new
  /// black point gently instead of bulging above the diagonal.
  public var blackDeepLower = 0.04
  public var blackLift = 0.04
  public var blackDeepLift = 0.06
  public init() {}
  public static func == (a: ToneTuning, b: ToneTuning) -> Bool {
    a.contrastPivot == b.contrastPivot && a.contrastStrength == b.contrastStrength
      && a.contrastFlattening == b.contrastFlattening && a.blackDeepLower == b.blackDeepLower
      && a.deepShadow == b.deepShadow && a.shadow == b.shadow && a.middle == b.middle
      && a.highlight == b.highlight && a.brightHighlight == b.brightHighlight
      && a.shadowLift == b.shadowLift && a.highlightLift == b.highlightLift
      && a.highlightRecovery == b.highlightRecovery && a.whiteClip == b.whiteClip
      && a.whiteLower == b.whiteLower && a.whiteLift == b.whiteLift && a.blackClip == b.blackClip
      && a.blackLift == b.blackLift && a.blackDeepLift == b.blackDeepLift
  }
}

/// sRGB's transfer function, extended past 1 so headroom survives the round trip.
enum Transfer {
  static func encode(_ l: Double) -> Double {
    l <= 0.0031308 ? 12.92 * l : 1.055 * pow(l, 1 / 2.4) - 0.055
  }
  static func decode(_ v: Double) -> Double {
    v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
  }
  static func luminance(_ r: Double, _ g: Double, _ b: Double) -> Double {
    0.2126 * r + 0.7152 * g + 0.0722 * b
  }
}

/// A function sampled once over a range and then read by linear interpolation;
/// outside the range it holds the end values.
struct SampledFunction {
  let low: Double, scale: Double
  let table: [Double]
  init(_ f: (Double) -> Double, over range: ClosedRange<Double>, samples: Int) {
    low = range.lowerBound
    scale = Double(samples) / (range.upperBound - range.lowerBound)
    table = (0...samples).map { f(range.lowerBound + Double($0) / Double(samples) * (range.upperBound - range.lowerBound)) }
  }
  func callAsFunction(_ x: Double) -> Double {
    let position = min(Double(table.count - 1), max(0, (x - low) * scale))
    let i = min(table.count - 2, Int(position))
    return table[i] + (table[i + 1] - table[i]) * (position - Double(i))
  }
}

/// A monotone cubic (Fritsch–Carlson) through points ordered by x: between two
/// points it never overshoots either, so a curve through non-decreasing points
/// never decreases. Outside the points it holds the end values.
struct MonotoneCurve {
  let xs: [Double], ys: [Double], slopes: [Double]
  init(xs: [Double], ys: [Double]) {
    self.xs = xs
    self.ys = ys
    slopes = Self.slopes(xs, ys)
  }
  func callAsFunction(_ x: Double) -> Double {
    if x <= xs[0] { return ys[0] }
    if x >= xs[xs.count - 1] { return ys[ys.count - 1] }
    var i = 0
    while x > xs[i + 1] { i += 1 }
    let h = xs[i + 1] - xs[i]
    let t = (x - xs[i]) / h
    let t2 = t * t, t3 = t2 * t
    return (2 * t3 - 3 * t2 + 1) * ys[i] + (t3 - 2 * t2 + t) * h * slopes[i]
      + (-2 * t3 + 3 * t2) * ys[i + 1] + (t3 - t2) * h * slopes[i + 1]
  }
  static func slopes(_ xs: [Double], _ ys: [Double]) -> [Double] {
    let n = xs.count
    var d = [Double](repeating: 0, count: n - 1)
    for i in d.indices {
      let dx = xs[i + 1] - xs[i]
      let dy = ys[i + 1] - ys[i]
      d[i] = dy / dx
    }
    var m = [Double](repeating: 0, count: n)
    m[0] = d[0]
    m[n - 1] = d[n - 2]
    for i in 1..<(n - 1) { m[i] = d[i - 1] * d[i] <= 0 ? 0 : (d[i - 1] + d[i]) / 2 }
    for i in d.indices where d[i] == 0 {
      m[i] = 0
      m[i + 1] = 0
    }
    for i in d.indices where d[i] != 0 {
      let a = m[i] / d[i], b = m[i + 1] / d[i]
      let s = a * a + b * b
      if s > 9 {
        let t = 3 / s.squareRoot()
        m[i] = t * a * d[i]
        m[i + 1] = t * b * d[i]
      }
    }
    return m
  }
}

/// The five tone sliders as one function of perceived luminance, from 0 up to
/// `headroom` (perceived brightness above 1: RAW highlights, or a photo pushed
/// past white). Contrast first, then the four region sliders as anchors on a
/// monotone curve. Every step is monotone, so the whole is.
struct ToneCurve {
  let contrast: Double
  let regions: MonotoneCurve
  /// Above white: from the curve's value and slope at the white anchor up to
  /// exactly 1 at the top of the headroom. Kept out of `regions`, so the part of
  /// the curve below white is not bent by an anchor it does not reach.
  let headroom: Double
  let whiteValue: Double
  let whiteSlope: Double
  let tuning: ToneTuning
  init(contrast: Float, highlights: Float, shadows: Float, whites: Float, blacks: Float,
       headroom: Double, tuning: ToneTuning = ToneTuning()) {
    self.contrast = Double(contrast) / 100
    self.tuning = tuning
    let t = tuning
    let s = Double(shadows) / 100, h = Double(highlights) / 100
    let w = Double(whites) / 100, b = Double(blacks) / 100
    // Anchors: black, deep shadow, shadow, middle, highlight, bright, white, top of headroom.
    var xs = [0, t.deepShadow, t.shadow, t.middle, t.highlight, t.brightHighlight, 1.0]
    var ys = xs
    ys[1] += s * t.shadowLift.deep
    ys[2] += s * t.shadowLift.shadow
    ys[3] += s * t.shadowLift.middle + h * t.highlightLift.middle
    ys[4] += h * t.highlightLift.highlight
    ys[5] += h * t.highlightLift.bright
    if h < 0 { ys[6] += h * t.highlightRecovery }
    if b > 0 {
      ys[0] += b * t.blackLift
      ys[1] += b * t.blackDeepLift
    } else if b < 0 {
      // The black point moves in: everything below it is black.
      xs[0] = -b * t.blackClip
      ys[1] += b * t.blackDeepLower
    }
    if w > 0 {
      xs[6] = 1 - w * t.whiteClip
      ys[5] += w * t.whiteLift
    } else if w < 0 {
      ys[6] += w * t.whiteLower
    }
    // Sliders pulling opposite ways can cross neighbouring anchors; the anchors
    // are made non-decreasing and inside 0...1, which the curve then keeps.
    for i in ys.indices {
      ys[i] = min(1, max(0, ys[i]))
      if i > 0 { ys[i] = max(ys[i], ys[i - 1]) }
    }
    regions = MonotoneCurve(xs: xs, ys: ys)
    self.headroom = headroom
    whiteValue = ys[ys.count - 1]
    // A white point moved in leaves nothing to ease: the curve is already at 1.
    whiteSlope = xs[xs.count - 1] < 1 ? 0 : regions.slopes[regions.slopes.count - 1]
  }
  func callAsFunction(_ p: Double) -> Double {
    var x = p
    if contrast != 0, x < 1 {
      // Blend towards the S (or away from it, for negative contrast) around the
      // pivot. The S's slope runs from 0.5 at the ends to 2 at the pivot, so the
      // blend's slope stays between 0.5 and 2 at +100 and between 0.3 and 1.35 at
      // −100: never flat, never infinite, never negative.
      let pivot = tuning.contrastPivot
      let sCurve = x < pivot
        ? pivot * sigmoidLow(x / pivot)
        : pivot + (1 - pivot) * sigmoidHigh((x - pivot) / (1 - pivot))
      let strength = contrast > 0 ? tuning.contrastStrength : tuning.contrastFlattening
      x += contrast * strength * (sCurve - x)
    }
    guard x > 1 else { return regions(x) }
    // Whatever lies above white comes down to exactly white at the top of the
    // headroom, so a lowered white leaves room that the headroom fills. A Hermite
    // from (1, white) to (top, 1), its start slope capped so it cannot overshoot.
    guard headroom > 1, whiteValue < 1 else { return 1 }
    let h = headroom - 1
    let rise = 1 - whiteValue
    let m0 = min(whiteSlope, 3 * rise / h)
    let t = min(1, (x - 1) / h)
    let t2 = t * t, t3 = t2 * t
    return (2 * t3 - 3 * t2 + 1) * whiteValue + (t3 - 2 * t2 + t) * h * m0 + (-2 * t3 + 3 * t2)
  }
  /// The lower half of the S: slope 0.5 at black — not zero, so the deepest
  /// shadows keep some separation — rising to 2 at the pivot.
  private func sigmoidLow(_ u: Double) -> Double { 0.5 * u + 0.5 * u * u * u }
  private func sigmoidHigh(_ u: Double) -> Double { 1 - sigmoidLow(1 - u) }
}

/// Scales a linear colour to a new luminance, keeping its hue. A saturated colour
/// scaled up can leave the gamut — red (1, 0.05, 0.05) lifted by shadows came out
/// at R = 2.19 — and clipping it there would shift its hue, the thing scaling by
/// luminance is meant to avoid. So it is desaturated towards its own luminance
/// just enough to fit, which keeps both hue and luminance.
func scaled(_ r: Double, _ g: Double, _ b: Double, from l: Double, to target: Double) -> (Double, Double, Double) {
  guard target < 1 else { return (1, 1, 1) }
  guard l > 1e-7 else { return (target, target, target) }
  let k = target / l
  var (nr, ng, nb) = (r * k, g * k, b * k)
  let peak = max(nr, ng, nb)
  if peak > 1 {
    let t = (1 - target) / (peak - target)
    nr = target + (nr - target) * t
    ng = target + (ng - target) * t
    nb = target + (nb - target) * t
  }
  return (max(0, nr), max(0, ng), max(0, nb))
}
