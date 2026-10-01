import CoreVideo
import XCTest
@testable import PhotoLibrary

final class AIBrushTests: XCTestCase {
    private func mask(width: Int,height: Int,labels: [UInt8]) throws -> CVPixelBuffer {
        var result: CVPixelBuffer?
        XCTAssertEqual(CVPixelBufferCreate(kCFAllocatorDefault,width,height,kCVPixelFormatType_OneComponent8,
                                          [kCVPixelBufferBytesPerRowAlignmentKey:64] as CFDictionary,&result),kCVReturnSuccess)
        let buffer = try XCTUnwrap(result)
        CVPixelBufferLockBaseAddress(buffer,[])
        defer { CVPixelBufferUnlockBaseAddress(buffer,[]) }
        let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(buffer)).assumingMemoryBound(to:UInt8.self)
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        for y in 0..<height { for x in 0..<width { base[y*stride+x] = labels[y*width+x] } }
        return buffer
    }
    func testStrokeCrossesMultipleInstancesBetweenSparseEventsWithoutSelectingBackground() throws {
        let buffer = try mask(width:8,height:2,labels:[0,1,0,3,0,7,0,0,0,0,0,0,0,0,0,0])
        let result = try PhotoMaskService.brushedInstances(in:buffer,path:[CGPoint(x:0,y:0.1),CGPoint(x:1,y:0.1)])
        XCTAssertEqual(result,IndexSet([1,3,7]))
        XCTAssertTrue(try PhotoMaskService.brushedInstances(in:buffer,path:[CGPoint(x:0,y:0.9),CGPoint(x:1,y:0.9)]).isEmpty)
    }
    func testPointPromptUsesTopLeftCoordinatesIncludingImageEdgesAndRowPadding() throws {
        let buffer = try mask(width:2,height:2,labels:[2,4,6,9])
        XCTAssertEqual(try PhotoMaskService.brushedInstances(in:buffer,path:[.zero]),IndexSet(integer:2))
        XCTAssertEqual(try PhotoMaskService.brushedInstances(in:buffer,path:[CGPoint(x:1,y:1)]),IndexSet(integer:9))
        XCTAssertEqual(try PhotoMaskService.brushedInstances(in:buffer,path:[CGPoint(x:0,y:1)]),IndexSet(integer:6))
    }
    func testInvalidPointsBreakStrokeAndNeverSelectUnrelatedInstances() throws {
        let buffer = try mask(width:5,height:1,labels:[1,2,3,4,5])
        let path = [CGPoint(x:0,y:0),CGPoint(x:CGFloat.nan,y:0),CGPoint(x:1,y:0)]
        XCTAssertEqual(try PhotoMaskService.brushedInstances(in:buffer,path:path),IndexSet([1,5]))
        XCTAssertTrue(try PhotoMaskService.brushedInstances(in:buffer,path:[CGPoint(x:-1,y:0),CGPoint(x:2,y:0)]).isEmpty)
    }
    func testFloatInstanceLabelsAreReadAsIdentifiersRatherThanCoverage() throws {
        var result: CVPixelBuffer?
        XCTAssertEqual(CVPixelBufferCreate(kCFAllocatorDefault,2,1,kCVPixelFormatType_OneComponent32Float,nil,&result),kCVReturnSuccess)
        let buffer = try XCTUnwrap(result)
        CVPixelBufferLockBaseAddress(buffer,[])
        let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(buffer)).assumingMemoryBound(to:Float.self)
        base[0] = 0; base[1] = 12
        CVPixelBufferUnlockBaseAddress(buffer,[])
        XCTAssertEqual(try PhotoMaskService.brushedInstances(in:buffer,path:[CGPoint(x:1,y:0)]),IndexSet(integer:12))
    }
}
