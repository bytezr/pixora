import CoreImage
import Foundation

/// The dabs in one stroke are unioned before applying strength, avoiding repeated erasure at overlaps.
public struct MaskBrush: Codable, Equatable, Sendable {
  public var dabs: [MaskGradient]
  public var strength: Float
  public init(dabs: [MaskGradient],strength: Float) { self.dabs = dabs; self.strength = strength }
  func validate() throws {
    guard !dabs.isEmpty,strength.isFinite,(0...100).contains(strength) else { throw XpixError("橡皮擦参数无效") }
    for dab in dabs { try dab.validate() }
  }
  func image(size: CGSize) throws -> CIImage {
    try validate()
    let width = max(1,Int(size.width.rounded())),height = max(1,Int(size.height.rounded()))
    guard let canvas = CGContext(data:nil,width:width,height:height,bitsPerComponent:8,bytesPerRow:width,
                                 space:CGColorSpaceCreateDeviceGray(),bitmapInfo:0) else { throw XpixError("无法创建橡皮擦蒙版") }
    canvas.setFillColor(gray:0,alpha:1)
    canvas.fill(CGRect(x:0,y:0,width:width,height:height))
    canvas.translateBy(x:0,y:CGFloat(height)); canvas.scaleBy(x:1,y:-1)
    canvas.setBlendMode(.lighten)
    for dab in dabs { dab.draw(in:canvas,size:size,levels:32) }
    guard let cg = canvas.makeImage() else { throw XpixError("无法渲染橡皮擦蒙版") }
    let k = CGFloat(strength)/100
    return CIImage(cgImage:cg,options:[.colorSpace:NSNull()]).applyingFilter("CIColorMatrix",parameters:[
      "inputRVector":CIVector(x:k,y:0,z:0,w:0),"inputGVector":CIVector(x:0,y:k,z:0,w:0),
      "inputBVector":CIVector(x:0,y:0,z:k,w:0)])
  }
}
