import Foundation
import CoreImage
import CoreImage.CIFilterBuiltins

let space = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
let context = CIContext(options: [.workingColorSpace: space, .workingFormat: CIFormat.RGBAf])
var result = [[String: Any]]()
for path in CommandLine.arguments.dropFirst() {
    guard let image = CIImage(contentsOf: URL(fileURLWithPath: path), options: [.applyOrientationProperty: true]) else {
        throw NSError(domain: "xpix.histogram", code: 1, userInfo: [NSLocalizedDescriptionKey: "Cannot open \(path)"])
    }
    let histogram = CIFilter.areaHistogram()
    histogram.inputImage = image
    histogram.extent = image.extent
    histogram.count = 64
    histogram.scale = 1
    guard let output = histogram.outputImage else { throw NSError(domain: "xpix.histogram", code: 2) }
    var data = [Float](repeating: 0, count: 64 * 4)
    data.withUnsafeMutableBytes {
        context.render(output, toBitmap: $0.baseAddress!, rowBytes: 64 * 16, bounds: CGRect(x: 0, y: 0, width: 64, height: 1), format: .RGBAf, colorSpace: space)
    }
    var mean = [Float](repeating: 0, count: 3)
    for channel in 0..<3 {
        for bin in 0..<64 {
            let center: Float = (Float(bin) + 0.5) / 64.0
            mean[channel] += data[bin * 4 + channel] * center
        }
    }
    result.append(["file": path, "linearRGBHistogram": data, "approximateMeanLinearRGB": mean])
}
print(String(data: try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]), encoding: .utf8)!)
