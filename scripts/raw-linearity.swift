import Foundation
import CoreImage
import CoreImage.CIFilterBuiltins
let context=CIContext(options:[.workingColorSpace:CGColorSpace(name:CGColorSpace.extendedLinearSRGB)!, .workingFormat:CIFormat.RGBAf])
for path in CommandLine.arguments.dropFirst() {
 func sample(_ ev: Float) throws -> [Float] {
  guard let raw=CIRAWFilter(imageURL:URL(fileURLWithPath:path)) else {throw NSError(domain:"RAW",code:1)}
  raw.boostAmount=0;raw.boostShadowAmount=0;raw.isGamutMappingEnabled=false
  if raw.isLocalToneMapSupported {raw.localToneMapAmount=0}
  raw.exposure=ev
  guard let image=raw.outputImage else {throw NSError(domain:"RAW",code:2)}
  let rect=image.extent
  let scaled=image.transformed(by:CGAffineTransform(scaleX:64/rect.width,y:64/rect.height))
  var pixels=[Float](repeating:0,count:64*64*4)
  pixels.withUnsafeMutableBytes {context.render(scaled,toBitmap:$0.baseAddress!,rowBytes:64*16,bounds:CGRect(x:0,y:0,width:64,height:64),format:.RGBAf,colorSpace:CGColorSpace(name:CGColorSpace.extendedLinearSRGB)!)}
  return pixels
 }
 let base=try sample(0),bright=try sample(1)
 let ratios=base.indices.filter{$0%4 != 3 && base[$0]>0.03 && base[$0]<0.4 && bright[$0].isFinite}.map{bright[$0]/base[$0]}.sorted()
 guard !ratios.isEmpty else {fatalError("No valid midtone samples")}
 print("\(URL(fileURLWithPath:path).lastPathComponent): count=\(ratios.count) median_ratio=\(ratios[ratios.count/2]) p10=\(ratios[ratios.count/10]) p90=\(ratios[ratios.count*9/10]) expected=2.0")
}
