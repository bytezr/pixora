import CoreImage
import ImageIO
import XCTest
import Vision
@testable import PhotoLibrary

final class MaskServiceTests: XCTestCase {
    func testPeopleLayersContainCombinedSelectionAndEveryIndependentInstance() {
        let instances = IndexSet([2,5,9])
        let groups = PhotoMaskService.instanceGroups(for:.people,instances:instances)
        XCTAssertEqual(groups.map(\.name),["全体人物","人物 1","人物 2","人物 3"])
        XCTAssertEqual(groups.first?.instances,instances)
        XCTAssertEqual(groups.dropFirst().map(\.instances),[IndexSet(integer:2),IndexSet(integer:5),IndexSet(integer:9)])
        XCTAssertEqual(groups.dropFirst().reduce(into:IndexSet()) { $0.formUnion($1.instances) },groups.first?.instances)
    }
    func testSinglePersonStillHasCombinedAndIndividualLayersAndEmptyDetectionHasNone() {
        let groups = PhotoMaskService.instanceGroups(for:.people,instances:IndexSet(integer:4))
        XCTAssertEqual(groups.map(\.name),["全体人物","人物 1"])
        XCTAssertEqual(groups.map(\.instances),[IndexSet(integer:4),IndexSet(integer:4)])
        XCTAssertTrue(PhotoMaskService.instanceGroups(for:.people,instances:[]).isEmpty)
    }
    func testSubjectAndBackgroundRemainSingleCombinedSelections() {
        let instances = IndexSet([1,3])
        for (kind,name) in [(PhotoMaskService.Kind.subject,"主体"),(.background,"背景")] {
            let groups = PhotoMaskService.instanceGroups(for:kind,instances:instances)
            XCTAssertEqual(groups.count,1)
            XCTAssertEqual(groups.first?.name,name)
            XCTAssertEqual(groups.first?.instances,instances)
        }
    }
    func testCategoryLayersUseOnlyMatchedInstancesAndKeepCombinedLayerFirst() {
        for kind in [PhotoMaskService.Kind.animals,.birds,.buildings,.cars] {
            let groups = PhotoMaskService.instanceGroups(for:kind,instances:IndexSet([2,7]))
            XCTAssertEqual(groups.map(\.name),["全体" + kind.title,kind.title + " 1",kind.title + " 2"])
            XCTAssertEqual(groups.first?.instances,IndexSet([2,7]))
            XCTAssertEqual(groups.dropFirst().map(\.instances),[IndexSet(integer:2),IndexSet(integer:7)])
        }
    }
    func testCategoryMatchingRejectsSimilarNamesLowConfidenceAndToyObjects() {
        XCTAssertTrue(PhotoMaskService.matches(.animals,classifications:[("animal",0.8)]))
        XCTAssertTrue(PhotoMaskService.matches(.animals,classifications:[("bird",0.8)]))
        XCTAssertTrue(PhotoMaskService.matches(.birds,classifications:[("hummingbird",0.8)]))
        XCTAssertTrue(PhotoMaskService.matches(.cars,classifications:[("police_car",0.8)]))
        XCTAssertTrue(PhotoMaskService.matches(.buildings,classifications:[("building",0.8)]))
        XCTAssertFalse(PhotoMaskService.matches(.birds,classifications:[("birdhouse",0.9)]))
        XCTAssertFalse(PhotoMaskService.matches(.cars,classifications:[("car_seat",0.9),("car",0.2)]))
        XCTAssertFalse(PhotoMaskService.matches(.cars,classifications:[("car",0.7),("vehicle_toy",0.9)]))
        XCTAssertFalse(PhotoMaskService.matches(.animals,classifications:[("animal",0.7),("stuffed_animals",0.9)]))
        XCTAssertFalse(PhotoMaskService.matches(.buildings,classifications:[("building",0.1)]))
        XCTAssertFalse(PhotoMaskService.matches(.birds,classifications:[("cat",0.9)]))
        XCTAssertFalse(PhotoMaskService.matches(.cars,classifications:[]))
    }
    func testSystemClassifierSupportsPrimaryCategoryLabels() throws {
        let identifiers = Set(try VNClassifyImageRequest().supportedIdentifiers())
        for label in ["animal","bird","building","car"] { XCTAssertTrue(identifiers.contains(label),label) }
    }
    func testSoftMaskPNGPreservesCoverageWithoutGammaConversion() async throws {
        let service = PhotoMaskService()
        let mask = CIImage(color:CIColor(red:0.5,green:0.5,blue:0.5)).cropped(to:CGRect(x:0,y:0,width:8,height:8))
        let data = try await service.encodeMask(mask)
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData,nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source,0,nil))
        XCTAssertEqual(image.width,8); XCTAssertEqual(image.height,8)
        XCTAssertEqual(image.bitsPerPixel,8)
        let bytes = try XCTUnwrap(image.dataProvider?.data)
        XCTAssertEqual(Int(CFDataGetBytePtr(bytes)![0]),128,accuracy:1)
    }
}
