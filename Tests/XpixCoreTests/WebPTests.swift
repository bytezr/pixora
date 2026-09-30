import CoreImage
import ImageIO
import UniformTypeIdentifiers
import XCTest
import XpixConfig

@testable import XpixCore

extension CoreTests {
  func testWebPWriteKeepsSizeOrientationExifAndProfile() throws {
    let dir = try temporary()
    let input = dir.appendingPathComponent("input.jpg")
    let cg = context.createCGImage(
      solid(0.7, 0.1, 0.2, width: 12, height: 8), from: CGRect(x: 0, y: 0, width: 12, height: 8))!
    let dest = CGImageDestinationCreateWithURL(input as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(
      dest, cg,
      [
        kCGImagePropertyOrientation: 6,
        kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "TEST"],
        kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2025:08:30 18:40:41"],
      ] as CFDictionary)
    XCTAssertTrue(CGImageDestinationFinalize(dest))
    let pipeline = Pipeline(software: true)
    let document = try pipeline.open(input)
    var config = Configuration()
    config.output.format = "webp"
    XCTAssertNoThrow(try config.validate())
    let out = try Pipeline.outputURL(input: input, output: nil, suffix: "_adjusted", configuration: config)
    XCTAssertEqual(out.lastPathComponent, "input_adjusted.webp")
    try pipeline.write(document, to: out, configuration: config)
    // A real RIFF/WebP file, read back by ImageIO.
    let bytes = try Data(contentsOf: out)
    XCTAssertEqual(Array(bytes.prefix(4)), Array("RIFF".utf8))
    XCTAssertEqual(Array(bytes[8..<12]), Array("WEBP".utf8))
    let source = CGImageSourceCreateWithURL(out as CFURL, nil)!
    XCTAssertEqual(CGImageSourceGetType(source) as String?, UTType.webP.identifier)
    let read = try pipeline.open(out)
    XCTAssertEqual(read.image.extent.size, CGSize(width: 8, height: 12))
    XCTAssertEqual(read.metadata.variables["Make"], "TEST")
    XCTAssertEqual(read.metadata.variables["Orientation"], "1")
    let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] ?? [:]
    let exif = properties[kCGImagePropertyExifDictionary as String] as? [String: Any] ?? [:]
    XCTAssertEqual(exif[kCGImagePropertyExifDateTimeOriginal as String] as? String, "2025:08:30 18:40:41")
    XCTAssertEqual(properties[kCGImagePropertyProfileName as String] as? String, "sRGB IEC61966-2.1")
    // Colour survives lossy encoding within a few levels.
    let red = pixel(read.image, x: 4, y: 6)
    XCTAssertGreaterThan(red[0], red[1] + 0.2)
    // The extension has to agree with an explicit format.
    XCTAssertThrowsError(try pipeline.write(document, to: dir.appendingPathComponent("wrong.jpg"), configuration: config))
  }
}
