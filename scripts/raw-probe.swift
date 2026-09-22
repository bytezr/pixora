import Foundation
import CoreImage
import ImageIO

// M0 only: never substitute the embedded JPEG for RAW decoding.
let args = Array(CommandLine.arguments.dropFirst())
let cameras = CIRAWFilter.supportedCameraModels.sorted()
if args.isEmpty || args == ["--cameras"] {
    print(cameras.joined(separator: "\n"))
    exit(0)
}
if args.first == "--metadata" {
    for path in args.dropFirst() {
        let url = URL(fileURLWithPath: path)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] else {
            fputs("Cannot read metadata: \(path)\n", stderr); exit(1)
        }
        print("\(url.lastPathComponent): \(properties)")
    }
    exit(0)
}
guard args.count == 2 || args.count == 3 else {
    fputs("Usage: raw-probe --cameras | --metadata images... | input.RAF output-directory [iterations]\n", stderr)
    exit(2)
}
let iterations = args.count == 3 ? Int(args[2]) ?? 0 : 10
guard (1...100).contains(iterations) else {
    fputs("iterations must be 1...100\n", stderr); exit(2)
}
let input = URL(fileURLWithPath: args[0])
let directory = URL(fileURLWithPath: args[1], isDirectory: true)
let start = CFAbsoluteTimeGetCurrent()
let context = CIContext(options: [
    .workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!,
    .workingFormat: CIFormat.RGBAf,
    .cacheIntermediates: false
])
let outputSpace = CGColorSpace(name: CGColorSpace.sRGB)!
do {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    for index in 0..<iterations {
        try autoreleasepool {
            let iterationStart = CFAbsoluteTimeGetCurrent()
            guard let raw = CIRAWFilter(imageURL: input) else {
                throw NSError(domain: "xpix.M0", code: 1, userInfo: [NSLocalizedDescriptionKey: "Apple RAW decoder cannot open \(input.path)"])
            }
            raw.boostAmount = 0
            raw.boostShadowAmount = 0
            if raw.isLocalToneMapSupported { raw.localToneMapAmount = 0 }
            raw.isGamutMappingEnabled = false
            raw.isDraftModeEnabled = false
            guard let image = raw.outputImage else {
                throw NSError(domain: "xpix.M0", code: 2, userInfo: [NSLocalizedDescriptionKey: "RAW outputImage is nil"])
            }
            let recipeTime = CFAbsoluteTimeGetCurrent() - iterationStart
            try context.writeJPEGRepresentation(of: image, to: directory.appendingPathComponent("linear-\(index).jpg"), colorSpace: outputSpace, options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.95])
            print("iteration=\(index) recipe_seconds=\(recipeTime) rendered_seconds=\(CFAbsoluteTimeGetCurrent() - iterationStart) elapsed_seconds=\(CFAbsoluteTimeGetCurrent() - start) extent=\(image.extent)")
            if index == 0 {
                print("decoder=\(raw.decoderVersion) temperature=\(raw.neutralTemperature) tint=\(raw.neutralTint) baselineExposure=\(raw.baselineExposure) shadowBias=\(raw.shadowBias) localToneMapSupported=\(raw.isLocalToneMapSupported)")
            }
        }
    }
} catch { fputs("\(error.localizedDescription)\n", stderr); exit(1) }
