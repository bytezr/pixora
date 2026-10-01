import CoreImage
import XCTest
@testable import XpixCore

extension CoreTests {
  func testRectangleAndRadialGradientsHaveSoftCentreToEdgeCoverage() throws {
    let size = CGSize(width:200,height:200)
    for kind in [MaskGradient.Kind.rectangle,.radial] {
      let gradient = MaskGradient(kind:kind,start:.init(x:0.1,y:0.1),end:.init(x:0.9,y:0.9))
      let image = try gradient.image(size:size)
      XCTAssertGreaterThan(pixel(image,x:100,y:100)[0],0.97)
      XCTAssertEqual(pixel(image,x:140,y:100)[0],0.5,accuracy:0.025)
      XCTAssertLessThan(pixel(image,x:185,y:100)[0],0.01)
      let diagonal = pixel(image,x:140,y:60)[0]
      XCTAssertEqual(diagonal,kind == .rectangle ? 0.5 : 1-sqrt(0.5),accuracy:0.025)
      let reversed = MaskGradient(kind:kind,start:.init(x:0.9,y:0.9),end:.init(x:0.1,y:0.1))
      XCTAssertEqual(pixel(try reversed.image(size:size),x:140,y:100)[0],pixel(image,x:140,y:100)[0],accuracy:0.001)
    }
  }
  func testGradientsPreserveTopLeftPositionAndExportScale() throws {
    let gradient = MaskGradient(kind:.radial,start:.init(x:0.1,y:0.1),end:.init(x:0.5,y:0.5))
    for scale in [1,3] {
      let image = try gradient.image(size:CGSize(width:200*scale,height:100*scale))
      XCTAssertGreaterThan(pixel(image,x:Double(60*scale),y:Double(70*scale))[0],0.95)
      XCTAssertEqual(pixel(image,x:Double(80*scale),y:Double(70*scale))[0],0.5,accuracy:0.04)
      XCTAssertLessThan(pixel(image,x:Double(60*scale),y:Double(30*scale))[0],0.01)
    }
  }
  func testGradientCreationGeometryMapsSelectionBackToSource() throws {
    let size = CGSize(width:200,height:100)
    for turn in 0...3 {
      for mirror in [false,true] {
        var grade = ColorGrade()
        grade.quarterTurns = turn; grade.mirrored = mirror; grade.angle = 13; grade.distortion = 30
        grade.crop = .init(x:0.1,y:0.2,width:0.7,height:0.6)
        let gradient = MaskGradient(kind:.radial,start:.init(x:0.2,y:0.2),end:.init(x:0.8,y:0.8),geometry:grade)
        var mask = LocalMask(name:"渐变")
        mask.strokes = [MaskStroke(gradient:gradient)]
        let image = try grade.maskImage(mask,sourceSize:size)
        XCTAssertGreaterThan(pixel(image,x:image.extent.width*0.5,y:image.extent.height*0.5)[0],0.88,"turn=\(turn), mirror=\(mirror)")
        XCTAssertLessThan(pixel(image,x:image.extent.width*0.05,y:image.extent.height*0.5)[0],0.05)
      }
    }
  }
  func testGradientEraseInvertUndoOpacityAndLegacyStrokeDecoding() throws {
    let gradient = MaskGradient(kind:.rectangle,start:.init(x:0.1,y:0.1),end:.init(x:0.9,y:0.9))
    var mask = LocalMask(name:"渐变")
    mask.appendSelection(MaskStroke(gradient:gradient))
    let size = CGSize(width:200,height:200)
    let initial = pixel(try mask.image(size:size),x:140,y:100)[0]
    mask.appendSelection(MaskStroke(erasing:true,gradient:gradient))
    XCTAssertEqual(pixel(try mask.image(size:size),x:140,y:100)[0],initial*(1-initial),accuracy:0.01)
    mask.strokes.removeLast(); mask.opacity = 50
    XCTAssertEqual(pixel(try mask.image(size:size),x:140,y:100)[0],initial/2,accuracy:0.01)
    mask.opacity = 100; mask.inverted = true
    XCTAssertEqual(pixel(try mask.image(size:size),x:140,y:100)[0],1-initial,accuracy:0.01)
    XCTAssertEqual(try JSONDecoder().decode(LocalMask.self,from:JSONEncoder().encode(mask)),mask)
    let old = try JSONDecoder().decode(MaskStroke.self,from:Data("{\"polygons\":[],\"erasing\":false}".utf8))
    XCTAssertNil(old.gradient)
    mask.strokes = [MaskStroke(gradient:MaskGradient(kind:.radial,start:.init(x:0,y:0),end:.init(x:0,y:0.5)))]
    XCTAssertThrowsError(try mask.validate())
  }
}
