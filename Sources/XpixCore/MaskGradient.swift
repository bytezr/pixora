import CoreImage
import Foundation

/// A resolution-independent gradient, defined in the finished photo at creation time.
public struct MaskGradient: Codable, Equatable, Sendable {
  public enum Kind: String, Codable, Sendable { case rectangle, radial }
  public var kind: Kind
  public var start: MaskPoint
  public var end: MaskPoint
  public var hardness: Float?
  private var distortion: Float
  private var angle: Double
  private var quarterTurns: Int
  private var mirrored: Bool
  private var crop: ColorGrade.Crop
  public init(kind: Kind,start: MaskPoint,end: MaskPoint,geometry: ColorGrade = ColorGrade(),hardness: Float? = nil) {
    self.kind = kind; self.start = start; self.end = end; self.hardness = hardness
    distortion = geometry.distortion; angle = geometry.angle; quarterTurns = geometry.quarterTurns
    mirrored = geometry.mirrored; crop = geometry.crop
  }
  private var geometry: ColorGrade {
    var grade = ColorGrade()
    grade.distortion = distortion; grade.angle = angle; grade.quarterTurns = quarterTurns
    grade.mirrored = mirrored; grade.crop = crop
    return grade
  }
  func validate() throws {
    guard start.x.isFinite,start.y.isFinite,end.x.isFinite,end.y.isFinite,
          abs(end.x-start.x) > 0,abs(end.y-start.y) > 0,
          [start.x,start.y,end.x,end.y].allSatisfy({ abs($0) <= 100 }),
          (hardness ?? 0).isFinite,(0...100).contains(hardness ?? 0) else {
      throw XpixError("渐变选区范围无效")
    }
    try geometry.validate()
  }
  func image(size: CGSize) throws -> CIImage {
    try validate()
    let width = max(1,Int(size.width.rounded())),height = max(1,Int(size.height.rounded()))
    guard let canvas = CGContext(data:nil,width:width,height:height,bitsPerComponent:8,bytesPerRow:width,
                                 space:CGColorSpaceCreateDeviceGray(),bitmapInfo:0) else { throw XpixError("无法创建渐变蒙版") }
    canvas.setFillColor(gray:0,alpha:1)
    canvas.fill(CGRect(x:0,y:0,width:width,height:height))
    canvas.translateBy(x:0,y:CGFloat(height)); canvas.scaleBy(x:1,y:-1)
    draw(in:canvas,size:size)
    guard let image = canvas.makeImage() else { throw XpixError("无法渲染渐变蒙版") }
    return CIImage(cgImage:image,options:[.colorSpace:NSNull()])
  }
  func draw(in canvas: CGContext,size: CGSize,levels: Int = 128) {
    let width = max(1,Int(size.width.rounded())),height = max(1,Int(size.height.rounded()))
    // Nested contours preserve lens correction as well as rotation, mirroring and crop.
    // 128 levels keep the scalar mask error below one percent at every export resolution.
    let cx = (start.x+end.x)/2,cy = (start.y+end.y)/2
    let rx = abs(end.x-start.x)/2,ry = abs(end.y-start.y)/2
    let grade = geometry
    for level in 1...levels {
      let hard = Double(hardness ?? 0)/100
      let scale = hard+(1-hard)*(1-Double(level)/Double(levels+1))
      var points = [MaskPoint]()
      if kind == .radial {
        points = (0..<96).map { i in
          let a = Double(i)*2*Double.pi/96
          return MaskPoint(x:cx+cos(a)*rx*scale,y:cy+sin(a)*ry*scale)
        }
      } else {
        let corners = [MaskPoint(x:cx-rx*scale,y:cy-ry*scale),MaskPoint(x:cx+rx*scale,y:cy-ry*scale),
                       MaskPoint(x:cx+rx*scale,y:cy+ry*scale),MaskPoint(x:cx-rx*scale,y:cy+ry*scale)]
        points = (0..<4).flatMap { edge in (0..<24).map { i in
          let a = corners[edge],b = corners[(edge+1)%4],t = Double(i)/24
          return MaskPoint(x:a.x+(b.x-a.x)*t,y:a.y+(b.y-a.y)*t)
        } }
      }
      canvas.beginPath()
      for (index,point) in points.enumerated() {
        let mapped = grade.sourcePoint(point,size:size)
        let pixel = CGPoint(x:mapped.x*Double(width),y:mapped.y*Double(height))
        if index == 0 { canvas.move(to:pixel) } else { canvas.addLine(to:pixel) }
      }
      canvas.closePath()
      canvas.setFillColor(gray:CGFloat(level)/CGFloat(levels),alpha:1)
      canvas.fillPath()
    }
  }

}
