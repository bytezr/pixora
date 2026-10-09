import XCTest
@testable import PhotoLibrary

final class XMPMarkMergeTests: XCTestCase {
    private let xmp = "http://ns.adobe.com/xap/1.0/"
    private let rdf = "http://www.w3.org/1999/02/22-rdf-syntax-ns#"
    private func asset(_ url: URL) -> Asset {
        Asset(id:UUID().uuidString,rootID:"root",identity:UUID().uuidString,path:url.path,
              relativePath:url.lastPathComponent,size:8,modified:0,created:0,metadata:PhotoMetadata())
    }
    private func sandbox() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("xpix-xmp-\(UUID())")
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        addTeardownBlock { try? FileManager.default.removeItem(at:directory) }
        return directory
    }
    private func values(_ data: Data,namespace: String,name: String) throws -> [String] {
        let document = try XMLDocument(data:data)
        var pending: [XMLNode] = document.children ?? []
        var result: [String] = []
        while let node = pending.popLast() {
            if node.uri == namespace, node.localName == name, let value = node.stringValue { result.append(value) }
            pending.append(contentsOf:node.children ?? [])
            pending.append(contentsOf:(node as? XMLElement)?.attributes ?? [])
        }
        return result
    }
    func testBehaviorMergeUsesNamespaceURIsAndPreservesForeignMetadata() throws {
        let directory = try sandbox()
        var photo = asset(directory.appendingPathComponent("photo.arw")); photo.rating = 4; photo.label = 3
        let existing = Data("""
        <?xpacket begin=""?>
        <meta xmlns="adobe:ns:meta/" xmlns:r="\(rdf)">
          <r:RDF><r:Description r:about="" xmlns:stars="\(xmp)"
            xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/" xmlns:dc="http://purl.org/dc/elements/1.1/"
            stars:Rating="2" crs:Exposure2012="1.25" dc:format="image/x-sony-arw">
            <!-- user annotation -->
            <stars:Label>Red</stars:Label>
            <crs:ToneCurvePV2012><r:Seq><r:li>0, 10</r:li><r:li>255, 250</r:li></r:Seq></crs:ToneCurvePV2012>
            <dc:subject><r:Bag><r:li>山与海 &amp; 家庭</r:li></r:Bag></dc:subject>
            <stars:CreatorTool>Other editor</stars:CreatorTool>
            <mm:History xmlns:mm="http://ns.adobe.com/xap/1.0/mm/"><r:Seq><r:li>saved by other editor</r:li></r:Seq></mm:History>
          </r:Description></r:RDF>
        </meta><?xpacket end="w"?>
        """.utf8)
        let merged = try XMPMarkMerge.merge(existing,marks:photo)
        XCTAssertEqual(try values(merged,namespace:xmp,name:"Rating"),["4"])
        XCTAssertEqual(try values(merged,namespace:xmp,name:"Label"),["Green"])
        for (namespace,name) in [("http://ns.adobe.com/camera-raw-settings/1.0/","Exposure2012"),
                                 ("http://ns.adobe.com/camera-raw-settings/1.0/","ToneCurvePV2012"),
                                 ("http://purl.org/dc/elements/1.1/","subject"),(xmp,"CreatorTool"),
                                 ("http://ns.adobe.com/xap/1.0/mm/","History")] {
            XCTAssertEqual(try values(merged,namespace:namespace,name:name),try values(existing,namespace:namespace,name:name))
        }
        XCTAssertTrue(String(decoding:merged,as:UTF8.self).contains("user annotation"))
    }
    func testBehaviorClearingFieldsRemovesOldAttributesAndElementsWithoutAccumulatingDescriptions() throws {
        let directory = try sandbox(); var photo = asset(directory.appendingPathComponent("photo.nef"))
        photo.rating = 3; photo.flag = 1; photo.label = 5
        let marked = Data(PhotoMarkExport.document(for:photo).utf8)
        photo.flag = 0; photo.label = 0
        var merged = try XMPMarkMerge.merge(marked,marks:photo)
        for _ in 0..<5 { merged = try XMPMarkMerge.merge(merged,marks:photo) }
        XCTAssertEqual(try values(merged,namespace:xmp,name:"Rating"),["3"])
        XCTAssertTrue(try values(merged,namespace:xmp,name:"Label").isEmpty)
        XCTAssertTrue(try values(merged,namespace:"https://xpix.local/ns/1.0/",name:"Flag").isEmpty)
        let document = try XMLDocument(data:merged)
        XCTAssertEqual(try document.nodes(forXPath:"//*[local-name()='Description']").count,1)
    }
    func testBehaviorForeignPrefixesAndOtherRDFSubjectsAreUntouched() throws {
        let directory = try sandbox(); var photo = asset(directory.appendingPathComponent("photo.rw2")); photo.rating = 5
        let existing = Data("""
        <m xmlns:r="\(rdf)"><r:RDF>
          <r:Description r:about="urn:another-object" xmlns:a="\(xmp)" a:Rating="2"/>
          <r:Description r:about="" xmlns:xmp="urn:foreign" xmp:Rating="keep"/>
        </r:RDF></m>
        """.utf8)
        let merged = try XMPMarkMerge.merge(existing,marks:photo)
        XCTAssertEqual(try values(merged,namespace:"urn:foreign",name:"Rating"),["keep"])
        XCTAssertEqual(Set(try values(merged,namespace:xmp,name:"Rating")),["2","5"])
    }
    func testBehaviorDamagedOversizedOrEntityDocumentsAreRejected() throws {
        let directory = try sandbox(); let photo = asset(directory.appendingPathComponent("photo.cr3"))
        for data in [Data("<broken>".utf8), Data("<root/>".utf8), Data(repeating:65,count:2 * 1024 * 1024 + 1),
                     Data("<!DOCTYPE x [<!ENTITY a SYSTEM 'file:///etc/passwd'>]><x>&a;</x>".utf8),
                     Data((String(repeating:"<x>",count:70) + String(repeating:"</x>",count:70)).utf8)] {
            XCTAssertThrowsError(try XMPMarkMerge.merge(data,marks:photo))
        }
    }
    func testBehaviorSidecarExportKeepsDamagedFilesAndOriginalsAndReportsStemCollisions() async throws {
        let directory = try sandbox(); var photo = asset(directory.appendingPathComponent("photo.arw")); photo.rating = 3
        let original = Data("original".utf8); try original.write(to:photo.url)
        let sidecar = PhotoMarkExport.sidecar(for:photo), damaged = Data("<broken>".utf8)
        try damaged.write(to:sidecar)
        let service = PhotoMarkExport()
        let report = await service.export([photo])
        XCTAssertEqual(report.written,0); XCTAssertEqual(report.failures.count,1)
        XCTAssertEqual(try Data(contentsOf:sidecar),damaged)
        XCTAssertEqual(try Data(contentsOf:photo.url),original)
        var jpeg = asset(directory.appendingPathComponent("photo.jpg")); jpeg.rating = 4
        let collisions = await service.export([photo,jpeg])
        XCTAssertEqual(collisions.written,0); XCTAssertEqual(collisions.failures.count,2)
        XCTAssertEqual(try Data(contentsOf:sidecar),damaged)
    }
    func testBehaviorExplicitUnmarkedExportClearsExistingMarksWithoutCreatingEmptySidecars() async throws {
        let directory = try sandbox(); var photo = asset(directory.appendingPathComponent("photo.arw")); photo.rating = 5
        let service = PhotoMarkExport()
        _ = await service.export([photo])
        photo.rating = 0
        let plain = asset(directory.appendingPathComponent("plain.arw"))
        let report = await service.export([photo,plain],includeUnmarked:true)
        XCTAssertEqual(report.written,1); XCTAssertTrue(report.failures.isEmpty)
        XCTAssertEqual(try values(Data(contentsOf:PhotoMarkExport.sidecar(for:photo)),namespace:xmp,name:"Rating"),["0"])
        XCTAssertFalse(FileManager.default.fileExists(atPath:PhotoMarkExport.sidecar(for:plain).path))
    }
    func testBehaviorXMPExportCancellationReportsPartialCompletion() async throws {
        let directory = try sandbox()
        var first = asset(directory.appendingPathComponent("first.arw")), second = asset(directory.appendingPathComponent("second.arw"))
        first.rating = 3; second.rating = 4
        let task = Task {
            await PhotoMarkExport().export([first,second],progress: { _,_ in withUnsafeCurrentTask { $0?.cancel() } })
        }
        let report = await task.value
        XCTAssertTrue(report.cancelled); XCTAssertEqual(report.written,1); XCTAssertTrue(report.failures.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath:PhotoMarkExport.sidecar(for:second).path))
    }
}
