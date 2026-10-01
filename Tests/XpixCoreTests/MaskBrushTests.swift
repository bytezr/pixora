import CoreImage
import XCTest
@testable import XpixCore

extension CoreTests {
  func testSoftEraserHardnessStrengthOverlapAndUndo() throws {
    let size = CGSize(width:200,height:200)
    let soft = MaskGradient(kind:.radial,start:.init(x:0.1,y:0.1),end:.init(x:0.9,y:0.9),hardness:0)
    let hard = MaskGradient(kind:.radial,start:.init(x:0.1,y:0.1),end:.init(x:0.9,y:0.9),hardness:100)
    var mask = LocalMask(name:"蒙版")
    mask.strokes = [MaskStroke(polygons:[[.init(x:0,y:0),.init(x:1,y:0),.init(x:1,y:1),.init(x:0,y:1)]])]
    mask.appendSelection(MaskStroke(erasing:true,brush:MaskBrush(dabs:[soft,soft],strength:50)))
    let image = try mask.image(size:size)
    XCTAssertEqual(pixel(image,x:100,y:100)[0],0.5,accuracy:0.03)
    XCTAssertEqual(pixel(image,x:140,y:100)[0],0.75,accuracy:0.04)
    XCTAssertGreaterThan(pixel(image,x:195,y:100)[0],0.99)
    mask.strokes.removeLast()
    XCTAssertGreaterThan(pixel(try mask.image(size:size),x:100,y:100)[0],0.99)
    mask.appendSelection(MaskStroke(erasing:true,brush:MaskBrush(dabs:[hard],strength:100)))
    XCTAssertLessThan(pixel(try mask.image(size:size),x:140,y:100)[0],0.02)
    XCTAssertEqual(try JSONDecoder().decode(LocalMask.self,from:JSONEncoder().encode(mask)),mask)
  }
  func testSoftEraserHandlesInvertedMaskAndPhotoEdges() throws {
    let dab = MaskGradient(kind:.radial,start:.init(x:-0.2,y:-0.2),end:.init(x:0.2,y:0.2),hardness:100)
    var mask = LocalMask(name:"反转")
    mask.inverted = true
    mask.appendSelection(MaskStroke(erasing:true,brush:MaskBrush(dabs:[dab],strength:100)))
    let image = try mask.image(size:CGSize(width:100,height:100))
    XCTAssertLessThan(pixel(image,x:2,y:98)[0],0.02)
    XCTAssertGreaterThan(pixel(image,x:90,y:10)[0],0.99)
    mask.strokes[0].brush?.strength = .nan
    XCTAssertThrowsError(try mask.validate())
  }
}
