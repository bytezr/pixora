import CoreImage
import ImageIO
import UniformTypeIdentifiers
import XCTest
import XpixConfig
@testable import XpixCore

extension CoreTests {
  private func maskRectangle(_ x: Double,_ y: Double,_ w: Double,_ h: Double,erase: Bool = false) -> MaskStroke {
    MaskStroke(polygons:[[MaskPoint(x:x,y:y),MaskPoint(x:x+w,y:y),MaskPoint(x:x+w,y:y+h),MaskPoint(x:x,y:y+h)]],erasing:erase)
  }
  func testManualMaskTopLeftCoordinatesAndErase() throws {
    var mask = LocalMask(name:"选区")
    mask.strokes = [maskRectangle(0,0,0.5,0.5),maskRectangle(0.1,0.1,0.1,0.1,erase:true)]
    let image = try mask.image(size:CGSize(width:100,height:100))
    XCTAssertGreaterThan(pixel(image,x:30,y:80)[0],0.99)
    XCTAssertLessThan(pixel(image,x:15,y:85)[0],0.01)
    XCTAssertLessThan(pixel(image,x:80,y:80)[0],0.01)
    XCTAssertLessThan(pixel(image,x:30,y:20)[0],0.01)
  }
  func testMaskOpacityFeatherAndInversion() throws {
    var mask = LocalMask(name:"选区")
    mask.strokes = [maskRectangle(0,0,0.5,1)]
    mask.opacity = 50
    XCTAssertEqual(pixel(try mask.image(size:CGSize(width:200,height:100)),x:20,y:50)[0],0.5,accuracy:0.01)
    mask.opacity = 100; mask.feather = 100
    let soft = try mask.image(size:CGSize(width:200,height:100))
    XCTAssertGreaterThan(pixel(soft,x:103,y:50)[0],0.1)
    XCTAssertLessThan(pixel(soft,x:96,y:50)[0],0.9)
    mask.feather = 0; mask.inverted = true
    let inverted = try mask.image(size:CGSize(width:200,height:100))
    XCTAssertLessThan(pixel(inverted,x:20,y:50)[0],0.01)
    XCTAssertGreaterThan(pixel(inverted,x:180,y:50)[0],0.99)
  }
  func testLocalExposureOnlyChangesSelectedPixelsAndCanBeDisabled() throws {
    let input = solid(0.1,0.1,0.1,width:100,height:100)
    var grade = ColorGrade(), mask = LocalMask(name:"选区")
    mask.strokes = [maskRectangle(0,0,0.5,1)]; mask.exposure = 1
    grade.masks = [mask]
    let output = try grade.apply(to:input)
    XCTAssertGreaterThan(pixel(output,x:20,y:50)[0],pixel(input,x:20,y:50)[0] * 1.8)
    XCTAssertEqual(pixel(output,x:80,y:50)[0],pixel(input,x:80,y:50)[0],accuracy:0.001)
    grade.masks[0].enabled = false
    XCTAssertEqual(pixel(try grade.apply(to:input),x:20,y:50)[0],pixel(input,x:20,y:50)[0],accuracy:0.001)
    grade.masks[0].enabled = true; grade.masks[0].opacity = 0
    XCTAssertEqual(pixel(try grade.apply(to:input),x:20,y:50)[0],pixel(input,x:20,y:50)[0],accuracy:0.001)
  }
  func testMasksFollowRotationMirrorCropAndDistortion() throws {
    let size = CGSize(width:200,height:100)
    for turn in 0...3 {
      for mirror in [false,true] {
        var grade = ColorGrade()
        grade.quarterTurns = turn; grade.mirrored = mirror; grade.angle = 13
        grade.crop = .init(x:0.1,y:0.2,width:0.7,height:0.6); grade.distortion = 30
        let p = MaskPoint(x:0.4,y:0.6), source = grade.sourcePoint(p,size:size)
        var mask = LocalMask(name:"小区域")
        mask.strokes = [maskRectangle(source.x-0.03,source.y-0.06,0.06,0.12)]
        let output = try grade.maskImage(mask,sourceSize:size)
        let value = pixel(output,x:output.extent.width * p.x,y:output.extent.height * (1-p.y))[0]
        XCTAssertGreaterThan(value,0.8,"turn=\(turn), mirror=\(mirror)")
      }
    }
  }
  func testEditSerializationKeepsGeometryEffectsAndMasksAndReadsOldEdits() throws {
    var grade = ColorGrade(), mask = LocalMask(name:"人物")
    mask.strokes = [maskRectangle(0.1,0.2,0.3,0.4)]; mask.feather = 25; mask.opacity = 70; mask.exposure = 0.5
    grade.masks = [mask]; grade.grain = 10; grade.grainType = .cubic
    grade.vignette = 20; grade.quarterTurns = 1; grade.mirrored = true; grade.angle = 5; grade.distortion = 10
    grade.crop = .init(x:0.1,y:0.2,width:0.7,height:0.6)
    XCTAssertEqual(try JSONDecoder().decode(ColorGrade.self,from:JSONEncoder().encode(grade)),grade)
    XCTAssertEqual(try JSONDecoder().decode(ColorGrade.self,from:Data("{}".utf8)),ColorGrade())
    grade.masks[0].opacity = .nan
    XCTAssertThrowsError(try grade.validate())
  }
  func testRasterMaskPreservesSoftValuesWithoutColorGamma() throws {
    let data = NSMutableData()
    let values = Data(repeating:128,count:64 * 64)
    let provider = CGDataProvider(data:values as CFData)!
    let cg = CGImage(width:64,height:64,bitsPerComponent:8,bitsPerPixel:8,bytesPerRow:64,space:CGColorSpaceCreateDeviceGray(),bitmapInfo:[],provider:provider,decode:nil,shouldInterpolate:false,intent:.defaultIntent)!
    let destination = CGImageDestinationCreateWithData(data,UTType.png.identifier as CFString,1,nil)!
    CGImageDestinationAddImage(destination,cg,nil)
    XCTAssertTrue(CGImageDestinationFinalize(destination))
    let mask = LocalMask(name:"柔软边缘",basePNG:data as Data)
    XCTAssertEqual(pixel(try mask.image(size:CGSize(width:64,height:64)),x:32,y:32)[0],128.0/255,accuracy:0.01)
  }
  func testErasingAnInvertedSelectionRemovesVisiblePixels() throws {
    var mask = LocalMask(name:"背景")
    mask.inverted = true
    mask.appendSelection(maskRectangle(0,0,0.5,1,erase:true))
    let result = try mask.image(size:CGSize(width:100,height:100))
    XCTAssertLessThan(pixel(result,x:20,y:50)[0],0.01)
    XCTAssertGreaterThan(pixel(result,x:80,y:50)[0],0.99)
    mask.appendSelection(maskRectangle(0,0,0.2,1))
    XCTAssertGreaterThan(pixel(try mask.image(size:CGSize(width:100,height:100)),x:10,y:50)[0],0.99)
  }
  func testLocalMaskStrengthBlendsBetweenOriginalAndAdjusted() throws {
    let input = solid(0.2,0.2,0.2,width:100,height:100)
    var grade = ColorGrade(), mask = LocalMask(name:"选区")
    mask.strokes = [maskRectangle(0,0,1,1)]; mask.exposure = 1
    grade.masks = [mask]
    let full = pixel(try grade.apply(to:input),x:50,y:50)[0]
    grade.masks[0].opacity = 50
    let half = pixel(try grade.apply(to:input),x:50,y:50)[0]
    XCTAssertEqual(half,(pixel(input,x:50,y:50)[0] + full)/2,accuracy:0.002)
  }
  func testLocalMaskExportKeepsFullSizeAndSelectedPixels() throws {
    let directory = try temporary(), inputURL = directory.appendingPathComponent("input.png")
    let input = solid(0.2,0.2,0.2,width:200,height:100)
    let data = try XCTUnwrap(context.pngRepresentation(of:input,format:.RGBA8,colorSpace:CGColorSpace(name:CGColorSpace.sRGB)!,options:[:]))
    try data.write(to:inputURL)
    let pipeline = Pipeline(software:true)
    var document = try pipeline.open(inputURL), grade = ColorGrade(), mask = LocalMask(name:"选区")
    mask.strokes = [maskRectangle(0,0,0.5,1)]; mask.exposure = 1
    grade.masks = [mask]
    document.image = try grade.apply(to:document.image)
    let expected = pixel(document.image,x:30,y:50)[0]
    let outputURL = directory.appendingPathComponent("output.png")
    try pipeline.write(document,to:outputURL,configuration:Configuration())
    let reopened = try pipeline.open(outputURL)
    XCTAssertEqual(reopened.image.extent.size,CGSize(width:200,height:100))
    XCTAssertEqual(pixel(reopened.image,x:30,y:50)[0],expected,accuracy:0.005)
    XCTAssertGreaterThan(pixel(reopened.image,x:30,y:50)[0],pixel(reopened.image,x:170,y:50)[0] * 1.8)
  }

  func testFullLocalAdjustmentsUseGlobalPipelineOnlyInsideSelection() throws {
    let input = solid(0.3,0.14,0.08,width:200,height:100)
    let edits: [(String,(inout ColorGrade) -> Void)] = [
      ("contrast",{ $0.contrast = 45; $0.whites = 20; $0.blacks = -15 }),
      ("white balance",{ $0.temperature = 80; $0.tint = 50 }),
      ("colour",{ $0.vibrance = 40; $0.saturation = -30 }),
      ("curves",{ $0.redCurve = [.init(x:0,y:0.1),.init(x:1,y:0.9)]; $0.lumaCurve = [.init(x:0,y:0.1),.init(x:1,y:1)] }),
      ("HSL",{ $0.hsl[ColorGrade.Band.red.rawValue].hue = 70; $0.hsl[ColorGrade.Band.orange.rawValue].saturation = -60 }),
      ("balance",{ $0.grading[1].hue = 220; $0.grading[1].saturation = 70 }),
      ("effects",{ $0.texture = 30; $0.clarity = 40; $0.dehaze = 35 }),
      ("grain",{ $0.grain = 50; $0.grainSize = 40; $0.grainType = .harsh }),
      ("vignette",{ $0.vignette = 70; $0.vignetteMidpoint = 20 }),
      ("detail",{ $0.sharpness = 40; $0.noiseReduction = 30; $0.colorNoiseReduction = 20 })
    ]
    for (name,edit) in edits {
      var grade = ColorGrade(), mask = LocalMask(name:name)
      mask.strokes = [maskRectangle(0,0,0.5,1)]
      edit(&mask.adjustments)
      grade.masks = [mask]
      let local = try grade.apply(to:input), expected = try mask.adjustments.apply(to:input)
      for channel in 0..<3 {
        XCTAssertEqual(pixel(local,x:25,y:50)[channel],pixel(expected,x:25,y:50)[channel],accuracy:0.002,name)
        XCTAssertEqual(pixel(local,x:175,y:50)[channel],pixel(input,x:175,y:50)[channel],accuracy:0.002,name)
      }
      XCTAssertEqual(try JSONDecoder().decode(ColorGrade.self,from:JSONEncoder().encode(grade)),grade,name)
    }
  }
  func testLegacyLocalAdjustmentsMigrateAndDisallowGeometryOrNestedLayers() throws {
    let id = UUID()
    let old = Data("""
      {"id":"\(id)","name":"旧蒙版","opacity":70,"exposure":1.5,"highlights":20,"shadows":30,"temperature":40,"saturation":50}
      """.utf8)
    var mask = try JSONDecoder().decode(LocalMask.self,from:old)
    XCTAssertEqual(mask.id,id)
    XCTAssertEqual(mask.adjustments.exposure,1.5)
    XCTAssertEqual(mask.adjustments.highlights,20)
    XCTAssertEqual(mask.adjustments.shadows,30)
    XCTAssertEqual(mask.adjustments.temperature,40)
    XCTAssertEqual(mask.adjustments.saturation,50)
    XCTAssertEqual(mask.adjustments.hsl,ColorGrade().hsl)
    XCTAssertEqual(try JSONDecoder().decode(LocalMask.self,from:JSONEncoder().encode(mask)),mask)
    mask.adjustments.distortion = 10
    XCTAssertThrowsError(try mask.validate())
    mask.adjustments.distortion = 0; mask.adjustments.crop.width = 0.5
    XCTAssertThrowsError(try mask.validate())
    mask.adjustments = ColorGrade(); mask.adjustments.masks = [LocalMask(name:"嵌套")]
    XCTAssertThrowsError(try mask.validate())
    mask.adjustments = ColorGrade(); mask.adjustments.hsl = []
    XCTAssertThrowsError(try mask.validate())
  }

  func testSmartBrushRasterComposesInOrderWithManualStrokesAndUndo() throws {
    let size = CGSize(width:100,height:100)
    let rectangle = solid(1,1,1,width:20,height:20).transformed(by:CGAffineTransform(translationX:10,y:70))
    let black = solid(0,0,0,width:100,height:100)
    let raster = rectangle.composited(over:black)
    let png = try XCTUnwrap(context.pngRepresentation(of:raster,format:.RGBA8,colorSpace:CGColorSpace(name:CGColorSpace.sRGB)!,options:[:]))
    var mask = LocalMask(name:"智能画笔")
    mask.appendSelection(maskRectangle(0,0,0.5,1))
    mask.appendSelection(MaskStroke(erasing:true,rasterPNG:png))
    XCTAssertLessThan(pixel(try mask.image(size:size),x:20,y:80)[0],0.01)
    XCTAssertGreaterThan(pixel(try mask.image(size:size),x:40,y:80)[0],0.99)
    mask.appendSelection(maskRectangle(0.1,0.1,0.2,0.2))
    XCTAssertGreaterThan(pixel(try mask.image(size:size),x:20,y:80)[0],0.99)
    mask.strokes.removeLast()
    XCTAssertLessThan(pixel(try mask.image(size:size),x:20,y:80)[0],0.01)
    mask.strokes.removeLast()
    XCTAssertGreaterThan(pixel(try mask.image(size:size),x:20,y:80)[0],0.99)
    var inverted = LocalMask(name:"反转")
    inverted.inverted = true
    inverted.appendSelection(MaskStroke(erasing:true,rasterPNG:png))
    XCTAssertLessThan(pixel(try inverted.image(size:size),x:20,y:80)[0],0.01)
    XCTAssertGreaterThan(pixel(try inverted.image(size:size),x:40,y:80)[0],0.99)
    XCTAssertEqual(try JSONDecoder().decode(LocalMask.self,from:JSONEncoder().encode(inverted)),inverted)
  }

}
