import CoreImage
import CoreVideo
import Foundation
import Vision

extension PhotoMaskService {
    /// The stroke prompts foreground instances; its painted area is not the final mask.
    /// Points use top-left normalized source coordinates, matching the selection canvas.
    public func aiBrush(for image: CGImage,path: [CGPoint]) throws -> Data {
        try Task.checkCancellation()
        guard !path.isEmpty else { throw Self.aiBrushError("请在主体上划过 AI 画笔。") }
        let handler = VNImageRequestHandler(cgImage:image,options:[:])
        let request = VNGenerateForegroundInstanceMaskRequest()
        try handler.perform([request])
        try Task.checkCancellation()
        guard let observation = request.results?.first else {
            throw Self.aiBrushError("没有识别到主体，请使用智能画笔或手动选区。")
        }
        var instances = try Self.brushedInstances(in:observation.instanceMask,path:path)
        instances.formIntersection(observation.allInstances)
        // Vision interprets an empty IndexSet as all foreground instances. Never pass it through.
        guard !instances.isEmpty else {
            throw Self.aiBrushError("笔迹没有划过可识别的主体，请在主体内部重试或使用手动选区。")
        }
        let mask = try observation.generateScaledMaskForImage(forInstances:instances,from:handler)
        try Task.checkCancellation()
        return try encodeMask(CIImage(cvPixelBuffer:mask,options:[.colorSpace:NSNull()]))
    }

    static func brushedInstances(in mask: CVPixelBuffer,path: [CGPoint]) throws -> IndexSet {
        guard CVPixelBufferLockBaseAddress(mask,.readOnly) == kCVReturnSuccess else {
            throw aiBrushError("无法读取 AI 主体蒙版。")
        }
        defer { CVPixelBufferUnlockBaseAddress(mask,.readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(mask) else { throw aiBrushError("无法读取 AI 主体蒙版。") }
        let width = CVPixelBufferGetWidth(mask), height = CVPixelBufferGetHeight(mask)
        let rowBytes = CVPixelBufferGetBytesPerRow(mask)
        let format = CVPixelBufferGetPixelFormatType(mask)
        guard format == kCVPixelFormatType_OneComponent8 || format == kCVPixelFormatType_OneComponent32Float else {
            throw aiBrushError("当前系统的 AI 主体蒙版格式不受支持。")
        }
        var result = IndexSet()
        func sample(_ x: Int,_ y: Int) {
            let row = base.advanced(by:y * rowBytes)
            let label: Int
            if format == kCVPixelFormatType_OneComponent8 {
                label = Int(row.assumingMemoryBound(to:UInt8.self)[x])
            } else {
                let value = row.assumingMemoryBound(to:Float.self)[x]
                guard value.isFinite,value > 0,value < Float(Int32.max) else { return }
                label = Int(value.rounded())
            }
            if label > 0 { result.insert(label) }
        }
        func pixel(_ point: CGPoint) -> CGPoint? {
            guard point.x.isFinite,point.y.isFinite,(0...1).contains(point.x),(0...1).contains(point.y) else { return nil }
            return CGPoint(x:min(CGFloat(width-1),point.x * CGFloat(width)),
                           y:min(CGFloat(height-1),point.y * CGFloat(height)))
        }
        var previous: CGPoint?
        for point in path {
            try Task.checkCancellation()
            guard let current = pixel(point) else { previous = nil; continue }
            if let previous {
                // Interpolate sparse drag events at half-pixel intervals so narrow subjects aren't skipped.
                let steps = max(1,Int(ceil(max(abs(current.x-previous.x),abs(current.y-previous.y)) * 2)))
                for step in 0...steps {
                    let t = CGFloat(step) / CGFloat(steps)
                    sample(Int(previous.x+(current.x-previous.x)*t),Int(previous.y+(current.y-previous.y)*t))
                }
            } else { sample(Int(current.x),Int(current.y)) }
            previous = current
        }
        return result
    }
    private static func aiBrushError(_ message: String) -> NSError {
        NSError(domain:"Pixora.Mask",code:7,userInfo:[NSLocalizedDescriptionKey:message])
    }
}
