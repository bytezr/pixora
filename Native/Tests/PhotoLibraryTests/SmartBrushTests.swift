import CoreGraphics
import Foundation
import ImageIO
import XCTest
@testable import PhotoLibrary

final class SmartBrushTests: XCTestCase {
    private func pixels(_ values: [(UInt8,UInt8,UInt8,UInt8)]) -> [UInt8] {
        values.flatMap { [$0.0,$0.1,$0.2,$0.3] }
    }
    func testColourSelectionStopsAtSharpBoundaryAndKeepsDisconnectedColoursSeparate() throws {
        let data = pixels([(200,30,30,255),(200,30,30,255),(20,20,20,255),(200,30,30,255)])
        let first = try PhotoMaskService.colourSelection(pixels:data,width:4,height:1,seeds:[CGPoint(x:0.1,y:0)],tolerance:35)
        XCTAssertEqual(first,[255,255,0,0])
        let both = try PhotoMaskService.colourSelection(pixels:data,width:4,height:1,seeds:[CGPoint(x:0.1,y:0),CGPoint(x:0.9,y:0)],tolerance:35)
        XCTAssertEqual(both,[255,255,0,255])
    }
    func testToleranceIncludesSubtleColourChangesButDoesNotCrossStrongEdges() throws {
        let data = pixels([(100,100,100,255),(115,115,115,255),(255,255,255,255)])
        XCTAssertEqual(try PhotoMaskService.colourSelection(pixels:data,width:3,height:1,seeds:[.zero],tolerance:0),[255,0,0])
        XCTAssertEqual(try PhotoMaskService.colourSelection(pixels:data,width:3,height:1,seeds:[.zero],tolerance:80),[255,255,0])
    }
    func testSelectionIsFourConnectedAndSkipsTransparentPixels() throws {
        let data = pixels([(200,30,30,255),(0,0,0,255),(0,0,0,255),(200,30,30,255)])
        XCTAssertEqual(try PhotoMaskService.colourSelection(pixels:data,width:2,height:2,seeds:[.zero],tolerance:35),[255,0,0,0])
        let transparent = pixels([(100,100,100,255),(0,0,0,0)])
        XCTAssertEqual(try PhotoMaskService.colourSelection(pixels:transparent,width:2,height:1,seeds:[.zero],tolerance:100),[255,0])
        XCTAssertThrowsError(try PhotoMaskService.colourSelection(pixels:transparent,width:2,height:1,seeds:[CGPoint(x:0.75,y:0)],tolerance:100))
    }
    func testSeedReferencePreventsDriftAcrossLongGradients() throws {
        let data = pixels((0..<100).map { let v = UInt8(40+$0*2); return (v,v,v,255) })
        let mask = try PhotoMaskService.colourSelection(pixels:data,width:100,height:1,seeds:[.zero],tolerance:35)
        XCTAssertEqual(mask[0],255)
        XCTAssertEqual(mask[99],0)
        XCTAssertGreaterThan(mask.filter { $0 == 255 }.count,5)
    }
    func testPNGSelectionPreservesTopLeftSeedCoordinates() async throws {
        let data = pixels([(200,30,30,255),(200,30,30,255),(20,20,20,255),(20,20,20,255)])
        let provider = CGDataProvider(data:Data(data) as CFData)!
        let image = CGImage(width:2,height:2,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:8,
                            space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.premultipliedLast.rawValue),
                            provider:provider,decode:nil,shouldInterpolate:false,intent:.defaultIntent)!
        let png = try await PhotoMaskService().smartBrush(for:image,seeds:[CGPoint(x:0.25,y:0.25)],tolerance:35)
        let source = CGImageSourceCreateWithData(png as CFData,nil)!
        let mask = CGImageSourceCreateImageAtIndex(source,0,nil)!
        let bytes = Array(mask.dataProvider!.data! as Data)
        XCTAssertEqual(mask.width,2)
        XCTAssertEqual(Array(bytes.prefix(2)),[255,255])
        XCTAssertEqual(Array(bytes.dropFirst(mask.bytesPerRow).prefix(2)),[0,0])
    }
}
