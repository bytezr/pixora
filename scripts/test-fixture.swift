import Foundation
import CoreImage
import CoreImage.CIFilterBuiltins
import ImageIO
let args=Array(CommandLine.arguments.dropFirst())
if args.first == "--inspect" {
 let u=URL(fileURLWithPath:args[1]);let s=CGImageSourceCreateWithURL(u as CFURL,nil)!
 let p=CGImageSourceCopyPropertiesAtIndex(s,0,nil)! as NSDictionary
 var result:[String:Any] = ["width":p[kCGImagePropertyPixelWidth]!,"height":p[kCGImagePropertyPixelHeight]!,"type":CGImageSourceGetType(s)! as String]
 result["depth"] = p[kCGImagePropertyDepth]
 result["profile"] = p[kCGImagePropertyProfileName]
 print(String(data:try JSONSerialization.data(withJSONObject:result),encoding:.utf8)!)
} else {
 let dir=URL(fileURLWithPath:args[0]);let context=CIContext()
 let noise=CIFilter.randomGenerator().outputImage!.cropped(to:CGRect(x:0,y:0,width:320,height:200))
 try context.writePNGRepresentation(of:noise,to:dir.appendingPathComponent("input.png"),format:.RGBA8,colorSpace:CGColorSpace(name:CGColorSpace.sRGB)!,options:[:])
 let mark=CIImage(color:CIColor(red:1,green:0,blue:0)).cropped(to:CGRect(x:0,y:0,width:16,height:16))
 try context.writePNGRepresentation(of:mark,to:dir.appendingPathComponent("mark.png"),format:.RGBA8,colorSpace:CGColorSpace(name:CGColorSpace.sRGB)!,options:[:])
}
