import Foundation
import CoreImage
import ImageIO
let u=URL(fileURLWithPath:CommandLine.arguments[1])
let raw=CIRAWFilter(imageURL:u)!
let p=raw.properties as NSDictionary
print("native",raw.nativeSize,"orientation",raw.orientation.rawValue,"versions",raw.supportedDecoderVersions)
print("TIFF",p[kCGImagePropertyTIFFDictionary] ?? "none")
print("pixel",p[kCGImagePropertyPixelWidth] ?? "none",p[kCGImagePropertyPixelHeight] ?? "none")
for (name,cpu,linear) in [("default",false,false),("linear-cpu",true,true),("decoder7",false,true),("no-lens",false,true)] {
 let r=CIRAWFilter(imageURL:u)!
 if linear {r.boostAmount=0;r.boostShadowAmount=0;r.isGamutMappingEnabled=false;if r.isLocalToneMapSupported {r.localToneMapAmount=0}}
 if name == "decoder7" { r.decoderVersion = r.supportedDecoderVersions[0] }
 if name == "no-lens" && r.isLensCorrectionSupported { r.isLensCorrectionEnabled=false }
 let c=CIContext(options:[.useSoftwareRenderer:cpu,.workingColorSpace:CGColorSpace(name:CGColorSpace.extendedLinearSRGB)!, .workingFormat:CIFormat.RGBAf])
 try c.writeJPEGRepresentation(of:r.outputImage!,to:URL(fileURLWithPath:CommandLine.arguments[2]+"/"+name+".jpg"),colorSpace:CGColorSpace(name:CGColorSpace.sRGB)!,options:[:])
}
