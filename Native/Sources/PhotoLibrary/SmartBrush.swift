import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

extension PhotoMaskService {
    /// A seeded, four-connected colour selection. Coordinates are top-left source fractions.
    /// The seed colour limits drift across gradients; neighbouring colour differences stop edges.
    public func smartBrush(for image: CGImage, seeds: [CGPoint], tolerance: Float) throws -> Data {
        guard !seeds.isEmpty, tolerance.isFinite, (0...100).contains(tolerance) else {
            throw NSError(domain:"Pixora.Mask",code:4,userInfo:[NSLocalizedDescriptionKey:"智能画笔参数无效。"])
        }
        let scale = min(1,1024 / CGFloat(max(image.width,image.height)))
        let width = max(1,Int(CGFloat(image.width) * scale)), height = max(1,Int(CGFloat(image.height) * scale))
        var pixels = [UInt8](repeating:0,count:width * height * 4)
        let rendered = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let canvas = CGContext(data:buffer.baseAddress,width:width,height:height,bitsPerComponent:8,
                                         bytesPerRow:width * 4,space:CGColorSpace(name:CGColorSpace.sRGB)!,
                                         bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            canvas.interpolationQuality = .high
            canvas.draw(image,in:CGRect(x:0,y:0,width:width,height:height))
            return true
        }
        guard rendered else { throw NSError(domain:"Pixora.Mask",code:5,userInfo:[NSLocalizedDescriptionKey:"无法读取智能画笔分析图。"]) }
        let mask = try Self.colourSelection(pixels:pixels,width:width,height:height,seeds:seeds,tolerance:tolerance)
        let provider = CGDataProvider(data:Data(mask) as CFData)!
        let cg = CGImage(width:width,height:height,bitsPerComponent:8,bitsPerPixel:8,bytesPerRow:width,
                         space:CGColorSpaceCreateDeviceGray(),bitmapInfo:[],provider:provider,decode:nil,
                         shouldInterpolate:true,intent:.defaultIntent)!
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data,UTType.png.identifier as CFString,1,nil) else {
            throw NSError(domain:"Pixora.Mask",code:3,userInfo:[NSLocalizedDescriptionKey:"无法保存选区。"])
        }
        CGImageDestinationAddImage(destination,cg,nil)
        guard CGImageDestinationFinalize(destination) else {
            throw NSError(domain:"Pixora.Mask",code:3,userInfo:[NSLocalizedDescriptionKey:"无法保存选区。"])
        }
        return data as Data
    }

    static func colourSelection(pixels: [UInt8],width: Int,height: Int,seeds: [CGPoint],tolerance: Float) throws -> [UInt8] {
        let count = width * height
        precondition(pixels.count == count * 4 && width > 0 && height > 0)
        let linear = (0...255).map { value -> Float in
            let v = Float(value) / 255
            return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055,2.4)
        }
        func lab(_ i: Int) -> SIMD3<Float> {
            let alpha = Float(pixels[i*4+3]) / 255
            guard alpha > 0 else { return .zero }
            func channel(_ j: Int) -> Float { linear[min(255,Int(Float(pixels[i*4+j]) / alpha))] }
            let r = channel(0), g = channel(1), b = channel(2)
            func f(_ t: Float) -> Float { t > 0.008856 ? pow(t,1 / 3) : 7.787 * t + 16 / 116 }
            let x = f((0.4124564*r + 0.3575761*g + 0.1804375*b) / 0.95047)
            let y = f(0.2126729*r + 0.7151522*g + 0.072175*b)
            let z = f((0.0193339*r + 0.119192*g + 0.9503041*b) / 1.08883)
            return SIMD3(116*y-16,500*(x-y),200*(y-z))
        }
        var colours = [SIMD3<Float>](); colours.reserveCapacity(count)
        for i in 0..<count {
            if i % 16384 == 0 { try Task.checkCancellation() }
            colours.append(lab(i))
        }
        func distance(_ a: SIMD3<Float>,_ b: SIMD3<Float>) -> Float {
            let d = a-b; return d.x*d.x + d.y*d.y + d.z*d.z
        }
        let limit = 5 + tolerance * 0.6, edge = 4 + tolerance * 0.18
        var output = [UInt8](repeating:0,count:count), visited = [UInt8](repeating:0,count:count)
        var references = [SIMD3<Float>]()
        // Bound work even for a long stroke. Similar seed colours share one flood.
        let stride = max(1,Int(ceil(Double(seeds.count) / 32)))
        for seed in seeds.enumerated() where seed.offset % stride == 0 || seed.offset == seeds.count-1 {
            try Task.checkCancellation()
            let p = seed.element
            guard p.x.isFinite,p.y.isFinite,(0..<1).contains(p.x),(0..<1).contains(p.y) else { continue }
            let index = min(height-1,Int(p.y * CGFloat(height))) * width + min(width-1,Int(p.x * CGFloat(width)))
            guard pixels[index*4+3] >= 128 else { continue }
            let reference = colours[index]
            // Keep disconnected regions selectable even when their colour matches.
            if output[index] != 0 && references.contains(where:{ distance($0,reference) < limit*limit / 4 }) { continue }
            references.append(reference)
            visited = [UInt8](repeating:0,count:count)
            var queue = [index], head = 0
            visited[index] = 1; output[index] = 255
            while head < queue.count {
                if head % 16384 == 0 { try Task.checkCancellation() }
                let current = queue[head]; head += 1
                let x = current % width, y = current / width
                for next in [x > 0 ? current-1 : -1,x+1 < width ? current+1 : -1,
                             y > 0 ? current-width : -1,y+1 < height ? current+width : -1] where next >= 0 {
                    guard visited[next] == 0 else { continue }
                    // An edge rejected from one neighbour may be reachable from another.
                    guard pixels[next*4+3] >= 128, distance(colours[next],reference) <= limit*limit,
                          distance(colours[next],colours[current]) <= edge*edge else { continue }
                    visited[next] = 1; output[next] = 255; queue.append(next)
                }
            }
        }
        guard output.contains(255) else {
            throw NSError(domain:"Pixora.Mask",code:6,userInfo:[NSLocalizedDescriptionKey:"请在照片的不透明区域绘制智能选区。"])
        }
        return output
    }
}
