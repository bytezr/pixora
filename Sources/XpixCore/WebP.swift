import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import libwebp

/// ImageIO reads WebP but has no encoder for it, so WebP goes through Google's
/// libwebp. The metadata `Pipeline.write` would hand ImageIO is carried the way
/// the format defines: an `EXIF` chunk holding the same TIFF-structured block a
/// JPEG's APP1 carries, and the output profile as an `ICCP` chunk.
enum WebPEncoder {
  static func encode(_ image: CGImage, quality: Int, properties: [String: Any]) throws -> Data {
    let width = image.width, height = image.height
    let space = image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
    // Straight RGBA is what libwebp takes. An opaque image is the same premultiplied
    // or not, and a photo is opaque.
    guard
      let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
        space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
      let pixels = context.data?.assumingMemoryBound(to: UInt8.self)
    else { throw XpixError("WebP 编码失败：无法分配像素缓冲") }
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    // The simple API is single-threaded at method 4: 6.9 s for a 33 MP photo.
    // Threads and method 2 cost little in size for a photo encoded once.
    var config = WebPConfig()
    guard WebPConfigInit(&config) != 0 else { throw XpixError("WebP 编码失败") }
    config.quality = Float(quality)
    config.method = 2
    config.thread_level = 1
    var picture = WebPPicture()
    guard WebPPictureInit(&picture) != 0 else { throw XpixError("WebP 编码失败") }
    picture.use_argb = 1
    picture.width = Int32(width)
    picture.height = Int32(height)
    guard WebPPictureImportRGBA(&picture, pixels, Int32(width * 4)) != 0 else { throw XpixError("WebP 编码失败：内存不足") }
    defer { WebPPictureFree(&picture) }
    var writer = WebPMemoryWriter()
    WebPMemoryWriterInit(&writer)
    defer { WebPMemoryWriterClear(&writer) }
    picture.writer = WebPMemoryWrite
    try withUnsafeMutablePointer(to: &writer) { pointer in
      picture.custom_ptr = UnsafeMutableRawPointer(pointer)
      guard WebPEncode(&config, &picture) != 0 else { throw XpixError("WebP 编码失败（\(picture.error_code.rawValue)）") }
    }
    guard writer.size > 0, let encoded = writer.mem else { throw XpixError("WebP 编码失败") }

    guard let mux = WebPMuxNew() else { throw XpixError("WebP 封装失败") }
    defer { WebPMuxDelete(mux) }
    var bitstream = WebPData(bytes: encoded, size: writer.size)
    guard WebPMuxSetImage(mux, &bitstream, 1) == WEBP_MUX_OK else { throw XpixError("WebP 封装失败") }
    func chunk(_ tag: String, _ data: Data) throws {
      try data.withUnsafeBytes { raw in
        var payload = WebPData(bytes: raw.bindMemory(to: UInt8.self).baseAddress, size: raw.count)
        guard WebPMuxSetChunk(mux, tag, &payload, 1) == WEBP_MUX_OK else { throw XpixError("WebP 写入 \(tag) 失败") }
      }
    }
    if let exif = exifBlock(properties), !exif.isEmpty { try chunk("EXIF", exif) }
    if let icc = space.copyICCData() as Data? { try chunk("ICCP", icc) }
    var assembled = WebPData()
    guard WebPMuxAssemble(mux, &assembled) == WEBP_MUX_OK, let bytes = assembled.bytes else {
      throw XpixError("WebP 封装失败")
    }
    defer { WebPDataClear(&assembled) }
    return Data(bytes: bytes, count: assembled.size)
  }

  /// The EXIF block ImageIO would write, taken from a one-pixel JPEG's APP1
  /// segment: ImageIO has no call that serialises EXIF on its own, and writing a
  /// TIFF structure by hand would be a second, worse EXIF writer.
  static func exifBlock(_ properties: [String: Any]) -> Data? {
    guard
      let context = CGContext(
        data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
      let pixel = context.makeImage()
    else { return nil }
    let data = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
    else { return nil }
    CGImageDestinationAddImage(destination, pixel, properties as CFDictionary)
    guard CGImageDestinationFinalize(destination) else { return nil }
    let bytes = [UInt8](data as Data)
    // Walk the JPEG markers to APP1 "Exif\0\0"; its body after that header is the block.
    var index = 2
    while index + 4 <= bytes.count, bytes[index] == 0xFF {
      let marker = bytes[index + 1]
      let length = Int(bytes[index + 2]) << 8 | Int(bytes[index + 3])
      let body = index + 4
      if marker == 0xE1, body + 6 <= bytes.count, Array(bytes[body..<body + 6]) == [0x45, 0x78, 0x69, 0x66, 0, 0] {
        return Data(bytes[(body + 6)..<min(index + 2 + length, bytes.count)])
      }
      if marker == 0xDA { break }
      index += 2 + length
    }
    return nil
  }
}
