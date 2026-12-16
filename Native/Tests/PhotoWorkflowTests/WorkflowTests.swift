import XCTest
import AppKit
import CoreImage
import ImageIO
import UniformTypeIdentifiers
import XpixCore
import XpixConfig
@testable import PhotoLibrary
@testable import PhotoWorkflow

final class WorkflowTests: XCTestCase {
    private func protocolFixture() async throws -> (PhotoCommandService,PhotoRepository,Asset) {
        let directory = try sandbox(), asset = try fixture(directory.appendingPathComponent("photo.png"))
        let repository = try PhotoRepository(url:directory.appendingPathComponent("library.sqlite"))
        let root = try await repository.addRoot(directory)
        var indexed = asset; indexed.rootID = root.id
        try await repository.ingest([indexed],token:"scan")
        return (PhotoCommandService(repository:repository,edits:EditSession(directory:directory.appendingPathComponent("edits"))),repository,indexed)
    }
    private func send(_ adapter: PhotoCommandProtocol,_ command: String,params: [String:Any] = [:]) async throws -> [String:Any] {
        let data = try JSONSerialization.data(withJSONObject:["version":1,"id":"request-1","command":command,"params":params])
        let response = await adapter.handle(data)
        return try XCTUnwrap(JSONSerialization.jsonObject(with:response) as? [String:Any])
    }
    func testBehaviorProtocolDiscoversContractsQueriesAndResolvesCurrentMarks() async throws {
        let (commands,_,asset) = try await protocolFixture()
        try await commands.execute(.mark(ids:[asset.id],rating:4,flag:1,label:2))
        let adapter = PhotoCommandProtocol(service:commands)
        let registry = try await send(adapter,"engine.commands")
        let descriptions = try XCTUnwrap(registry["result"] as? [[String:Any]])
        XCTAssertEqual(Set(descriptions.compactMap { $0["id"] as? String }),Set(PhotoCommand.ID.allCases.map(\.rawValue)))
        XCTAssertEqual(descriptions.first { $0["id"] as? String == "develop.save" }?["jsonSupported"] as? Bool,false)
        let query = try await send(adapter,"catalog.query",params:["minimumRating":4])
        let page = try XCTUnwrap(query["result"] as? [String:Any])
        XCTAssertEqual(page["total"] as? Int,1)
        let inspect = try await send(adapter,"photo.inspect",params:["id":asset.id])
        let value = try XCTUnwrap(inspect["result"] as? [String:Any])
        XCTAssertEqual(value["rating"] as? Int,4); XCTAssertEqual(value["flag"] as? Int,1)
        XCTAssertEqual(inspect["id"] as? String,"request-1")
        let readOnly = try await send(adapter,"photo.mark",params:["ids":[asset.id],"rating":0])
        XCTAssertEqual((readOnly["error"] as? [String:Any])?["code"] as? String,"read_only")
        let unchanged = try await send(adapter,"photo.inspect",params:["id":asset.id])
        XCTAssertEqual((unchanged["result"] as? [String:Any])?["rating"] as? Int,4)
    }
    func testBehaviorProtocolRejectsWrongTypesRangesUnknownFieldsAndForgedPaths() async throws {
        let (commands,_,asset) = try await protocolFixture()
        let adapter = PhotoCommandProtocol(service:commands,allowsMutations:true)
        for params: [String:Any] in [["ids":[asset.id],"rating":true], ["ids":[asset.id],"rating":1.5],
            ["ids":[asset.id],"rating":6], ["ids":[asset.id],"rating":0,"path":"/forged"],
            ["ids":[asset.id,asset.id],"rating":3], ["ids":[asset.id],"rating":"3"], ["ids":[asset.id]]] {
            let rejected = try await send(adapter,"photo.mark",params:params)
            XCTAssertEqual((rejected["error"] as? [String:Any])?["code"] as? String,"invalid_params")
        }
        let badQuery = try await send(adapter,"catalog.query",params:["limit":1001])
        XCTAssertEqual((badQuery["error"] as? [String:Any])?["code"] as? String,"invalid_params")
        let unknown = try await send(adapter,"invented.command")
        XCTAssertEqual((unknown["error"] as? [String:Any])?["code"] as? String,"unknown_command")
        let nativeOnly = try await send(adapter,"develop.save")
        XCTAssertEqual((nativeOnly["error"] as? [String:Any])?["code"] as? String,"unsupported_command")
        for line in ["{broken", "[]", "{\"version\":2,\"command\":\"engine.commands\"}"] {
            let data = await adapter.handle(Data(line.utf8))
            let response = try XCTUnwrap(JSONSerialization.jsonObject(with:data) as? [String:Any])
            XCTAssertEqual((response["error"] as? [String:Any])?["code"] as? String,"invalid_request")
        }
        let oversized = await adapter.handle(Data(repeating:65,count:1024 * 1024 + 1))
        let response = try XCTUnwrap(JSONSerialization.jsonObject(with:oversized) as? [String:Any])
        XCTAssertEqual((response["error"] as? [String:Any])?["code"] as? String,"invalid_request")
    }
    func testBehaviorProtocolAcceptsCaptureConditionsAndRejectsInvalidDatesFormatsAndAvailability() async throws {
        let (commands,_,_) = try await protocolFixture()
        let adapter = PhotoCommandProtocol(service:commands)
        let response = try await send(adapter,"catalog.query",params:["format":"png","availability":"available","exposure":"normal","captureDateFrom":"2024-01-01","camera":"Sony","lens":"FE"])
        XCTAssertEqual(response["ok"] as? Bool,true)
        XCTAssertEqual((response["result"] as? [String:Any])?["total"] as? Int,0)
        let pending = try await send(adapter,"catalog.query",params:["exposure":"unanalyzed"])
        XCTAssertEqual((pending["result"] as? [String:Any])?["total"] as? Int,1)
        for params: [String:Any] in [["format":"pdf"],["availability":"lost"],["exposure":"bright"],["captureDateFrom":"2023-02-29"],
                                   ["captureDateFrom":"2024-03-02","captureDateThrough":"2024-03-01"]] {
            let invalid = try await send(adapter,"catalog.query",params:params)
            XCTAssertEqual((invalid["error"] as? [String:Any])?["code"] as? String,"invalid_params")
        }
    }
    func testBehaviorProtocolMutationsUseTheSameIndexedAssetsAndAtomicMarkService() async throws {
        let (commands,repository,asset) = try await protocolFixture()
        let adapter = PhotoCommandProtocol(service:commands,allowsMutations:true)
        let marked = try await send(adapter,"photo.mark",params:["ids":[asset.id],"rating":3])
        XCTAssertEqual(marked["ok"] as? Bool,true)
        let rejected = try await send(adapter,"photo.mark",params:["ids":[asset.id,"deleted"],"rating":0])
        XCTAssertEqual(rejected["ok"] as? Bool,false)
        let persisted = try await repository.asset(id:asset.id)
        XCTAssertEqual(persisted.rating,3)
        let exported = try await send(adapter,"photo.exportMarks",params:["ids":[asset.id]])
        XCTAssertEqual((exported["result"] as? [String:Any])?["written"] as? Int,1)
        let sidecar = try String(contentsOf:PhotoMarkExport.sidecar(for:asset),encoding:.utf8)
        XCTAssertTrue(sidecar.contains("<xmp:Rating>3</xmp:Rating>"))
    }
    func testBehaviorExportCancellationReportsPartialCompletion() async throws {
        let directory = try sandbox(), destination = directory.appendingPathComponent("output")
        try FileManager.default.createDirectory(at:destination,withIntermediateDirectories:true)
        let first = try fixture(directory.appendingPathComponent("first.png")), second = try fixture(directory.appendingPathComponent("second.png"))
        let exporter = PhotoExportService()
        var settings = ExportSettings(); settings.watermarkEnabled = false; settings.filename = "{{.name}}"
        let request = try await exporter.prepare([first,second],settings:settings,configuration:Configuration(),to:destination)
        let task = Task {
            await exporter.export(request,progress: { _,_ in withUnsafeCurrentTask { $0?.cancel() } })
        }
        let report = await task.value
        XCTAssertTrue(report.cancelled); XCTAssertEqual(report.written,1); XCTAssertTrue(report.failures.isEmpty)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath:destination.path).count,1)
    }
    func testBehaviorPreparedExportCommandKeepsRecipesAndSettingsAcrossLaterUpdates() async throws {
        let directory = try sandbox(), destination = directory.appendingPathComponent("output")
        try FileManager.default.createDirectory(at:destination,withIntermediateDirectories:true)
        let first = try fixture(directory.appendingPathComponent("first.png"))
        let second = try fixture(directory.appendingPathComponent("second.png"))
        let performance = RenderPerformance()
        let exporter = PhotoExportService(performance:performance)
        let commands = PhotoCommandService(repository:try PhotoRepository(url:directory.appendingPathComponent("library.sqlite")),
            edits:EditSession(directory:directory.appendingPathComponent("edits")),exports:exporter,performance:performance)
        var grade = ColorGrade(); grade.exposure = -2
        await exporter.carry([first.id:EditSnapshot(asset:first,grade:grade),second.id:EditSnapshot(asset:second,grade:grade)])
        var settings = ExportSettings(); settings.filename = "{{.name}}"; settings.watermarkEnabled = false
        var configuration = Configuration(); configuration.output.format = "png"
        let request = try await exporter.prepare([first,second],settings:settings,configuration:configuration,to:destination)
        settings.filename = "changed"; configuration.output.format = "jpeg"
        await exporter.carry([:])
        guard case let .exported(report) = try await commands.execute(.export(request),progress: { _,_ in
            await exporter.carry([second.id:EditSnapshot(asset:second,grade:ColorGrade())])
        }) else { return XCTFail("Expected an export report") }
        XCTAssertEqual(report.written,2); XCTAssertTrue(report.failures.isEmpty)
        for asset in [first,second] {
            let source = try XCTUnwrap(CGImageSourceCreateWithURL(destination.appendingPathComponent(asset.name) as CFURL,nil))
            let exported = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source,0,nil))
            let pipeline = Pipeline(), expected = try PhotoEditService.edited(asset,grade:grade,pipeline:pipeline)
            let reference = try XCTUnwrap(pipeline.context.createCGImage(expected.image,from:expected.image.extent,
                format:.RGBA8,colorSpace:CGColorSpace(name:CGColorSpace.sRGB)))
            let a = pixels(exported), b = pixels(reference)
            XCTAssertEqual(a.count,b.count)
            XCTAssertLessThanOrEqual(zip(a,b).map { abs(Int($0) - Int($1)) }.max() ?? 255,1)
        }
        guard case let .performance(summaries) = try await commands.execute(.performance) else { return XCTFail("Expected performance") }
        XCTAssertEqual(summaries.first { $0.phase == .exportPhoto }?.completed,2)
    }
    func testBehaviorExportPreparationRejectsInvalidPresetAndExecutionRechecksSource() async throws {
        let directory = try sandbox(), asset = try fixture(directory.appendingPathComponent("photo.png"))
        let destination = directory.appendingPathComponent("output")
        try FileManager.default.createDirectory(at:destination,withIntermediateDirectories:true)
        let exporter = PhotoExportService()
        var settings = ExportSettings(); settings.preset = "does-not-exist"
        do { _ = try await exporter.prepare([asset],settings:settings,configuration:Configuration(),to:destination); XCTFail("Invalid preset") } catch {}
        settings.preset = ""; settings.watermarkEnabled = false
        let request = try await exporter.prepare([asset],settings:settings,configuration:Configuration(),to:destination)
        _ = try fixture(asset.url,width:120)
        let report = await exporter.export(request)
        XCTAssertEqual(report.written,0); XCTAssertEqual(report.failures.count,1)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath:destination.path).isEmpty)
    }
    func testBehaviorRenderMeasurementsCoverActualFramesWithoutChangingPixels() async throws {
        let directory = try sandbox(), asset = try fixture(directory.appendingPathComponent("photo.png"))
        let performance = RenderPerformance(), renderer = EditRenderer(performance:performance)
        _ = try await renderer.loadAsset(asset)
        let frame = await renderer.render(.init(asset:asset.id,grade:ColorGrade(),cropped:true,warning:false))
        XCTAssertNotNil(frame)
        let rejected = await renderer.render(.init(asset:"stale-asset",grade:ColorGrade(),cropped:true,warning:false))
        XCTAssertNil(rejected)
        let detail = await renderer.renderDetail(.init(asset:asset.id,grade:ColorGrade(),
            rect:CGRect(x:0,y:0,width:1,height:1),pixels:CGSize(width:80,height:60)))
        XCTAssertNotNil(detail)
        let summaries = performance.summaries()
        XCTAssertEqual(summaries.first { $0.phase == .sourceLoad }?.completed,1)
        XCTAssertEqual(summaries.first { $0.phase == .editPreview }?.completed,1)
        XCTAssertEqual(summaries.first { $0.phase == .editPreview }?.failed,1)
        XCTAssertEqual(summaries.first { $0.phase == .editDetail }?.completed,1)
        XCTAssertEqual(summaries.first { $0.phase == .histogram }?.completed,1)
        for summary in summaries where summary.completed > 0 {
            XCTAssertNotNil(summary.medianMS)
            XCTAssertGreaterThanOrEqual(try XCTUnwrap(summary.p95MS),try XCTUnwrap(summary.medianMS))
        }
    }
    func testBehaviorConcurrentPerformanceRecordingIsBoundedAndKeepsOutcomeCounts() async {
        let performance = RenderPerformance(sampleLimit:3)
        await withTaskGroup(of:Void.self) { group in
            for _ in 0..<100 {
                group.addTask { let token = performance.begin(.editPreview); performance.end(token,outcome:.completed) }
            }
        }
        let failed = performance.begin(.editPreview); performance.end(failed,outcome:.failed)
        let cancelled = performance.begin(.editPreview); performance.end(cancelled,outcome:.cancelled)
        let summary = performance.summaries().first { $0.phase == .editPreview }
        XCTAssertEqual(summary?.completed,100); XCTAssertEqual(summary?.failed,1); XCTAssertEqual(summary?.cancelled,1)
        XCTAssertEqual(summary?.sampleCount,3)
        XCTAssertNotNil(summary?.p95MS)
        XCTAssertNil(performance.summaries().first { $0.phase == .sourceLoad }?.medianMS)
    }
    func testBehaviorClearingDuringQueuedDecodesCannotRepopulateCache() async throws {
        let directory = try sandbox(), asset = try fixture(directory.appendingPathComponent("large.png"),width:4000,height:3000)
        let cache = directory.appendingPathComponent("cache")
        let originals = try ThumbnailService(directory:cache,decodeLimit:1)
        let tasks = (0..<8).map { _ in Task { try await originals.image(for:asset,pixels:4096) } }
        let deadline = Date().addingTimeInterval(5)
        var queued = false
        while Date() < deadline {
            if await originals.workload.queued == tasks.count - 1 { queued = true; break }
            try await Task.sleep(for:.milliseconds(1))
        }
        if !queued { for task in tasks { task.cancel() } }
        XCTAssertTrue(queued,"Clear must overlap an old generation's queued requests")
        try await originals.clear()
        var cancelled = 0
        for task in tasks {
            do { _ = try await task.value }
            catch is CancellationError { cancelled += 1 }
            catch { XCTFail("Unexpected decode error: \(error)") }
        }
        XCTAssertGreaterThan(cancelled,0)
        XCTAssertNil(originals.cachedImage(for:asset,pixels:4096))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath:cache.path).isEmpty)
        let workload = await originals.workload
        XCTAssertEqual(workload.running,0); XCTAssertEqual(workload.queued,0)
    }
    func testBehaviorCommandsValidateEntireMarkBeforeWritingAndPersistAcrossReopen() async throws {
        let directory = try sandbox(), database = directory.appendingPathComponent("library.sqlite")
        let asset = try fixture(directory.appendingPathComponent("photo.png"))
        let repository = try PhotoRepository(url:database)
        let root = try await repository.addRoot(directory)
        var indexed = asset; indexed.rootID = root.id
        try await repository.ingest([indexed],token:"scan")
        let commands = PhotoCommandService(repository:repository,edits:EditSession(directory:directory.appendingPathComponent("edits")))
        try await commands.execute(.mark(ids:[asset.id],rating:4,flag:1,label:3))
        for command in [PhotoCommand.mark(ids:[asset.id],rating:0,flag:2,label:nil),
                        .mark(ids:[asset.id],rating:6,flag:nil,label:nil),
                        .mark(ids:[asset.id],rating:nil,flag:nil,label:6),
                        .mark(ids:[asset.id,"deleted-asset"],rating:0,flag:0,label:0),
                        .mark(ids:[],rating:5,flag:nil,label:nil),
                        .mark(ids:[asset.id],rating:nil,flag:nil,label:nil)] {
            do { try await commands.execute(command); XCTFail("Invalid command must fail") } catch {}
        }
        let reopened = try PhotoRepository(url:database)
        let page = try await reopened.query(PhotoQuery())
        let persisted = try XCTUnwrap(page.assets.first)
        XCTAssertEqual(persisted.rating,4); XCTAssertEqual(persisted.flag,1); XCTAssertEqual(persisted.label,3)
        try await commands.execute(.mark(ids:[asset.id],rating:0,flag:0,label:0))
        let cleared = try await reopened.query(PhotoQuery())
        XCTAssertEqual(cleared.assets.first?.rating,0); XCTAssertEqual(cleared.assets.first?.flag,0)
        XCTAssertEqual(cleared.assets.first?.label,0)
    }
    func testBehaviorEditCommandsPreserveNewerRecipeAndNeverOverwriteOriginal() async throws {
        let directory = try sandbox(), asset = try fixture(directory.appendingPathComponent("photo.png"))
        let original = try Data(contentsOf:asset.url)
        let archive = directory.appendingPathComponent("edits")
        let session = EditSession(directory:archive)
        let commands = PhotoCommandService(repository:try PhotoRepository(url:directory.appendingPathComponent("library.sqlite")),edits:session)
        var latest = ColorGrade(); latest.exposure = 1
        try await commands.execute(.saveEdit(asset:asset,grade:latest,revision:2))
        try await commands.execute(.saveEdit(asset:asset,grade:ColorGrade(),revision:1))
        let restored = try await EditSession(directory:archive).restore(asset)
        XCTAssertEqual(restored,latest)
        guard case let .copy(first) = try await commands.execute(.saveCopy(asset:asset,grade:latest)),
              case let .copy(second) = try await commands.execute(.saveCopy(asset:asset,grade:latest)) else {
            return XCTFail("Copy command must return its output")
        }
        XCTAssertNotEqual(first,second)
        XCTAssertEqual(try Data(contentsOf:asset.url),original)
        XCTAssertNotNil(CGImageSourceCreateWithURL(first as CFURL,nil))
        var invalid = latest; invalid.exposure = .nan
        do { try await commands.execute(.saveEdit(asset:asset,grade:invalid,revision:3)); XCTFail("Invalid edit must fail") } catch {}
        let protected = try await EditSession(directory:archive).restore(asset)
        XCTAssertEqual(protected,latest)
    }
    func testBehaviorPreviewKeysFollowSourceAndRecipeRatherThanPathOrMarks() throws {
        let directory = try sandbox(), asset = try fixture(directory.appendingPathComponent("photo.png"))
        func key(_ value: Asset, version: Int = 1, pixels: Int = 512,
                 space: PreviewCacheKey.OutputSpace = .displayP3) -> PreviewCacheKey {
            PreviewCacheKey(asset:value,pixels:pixels,renderer:.edited,outputSpace:space,rendererVersion:version)
        }
        var renamed = asset; renamed.path += "-renamed"; renamed.rating = 5
        XCTAssertEqual(key(asset),key(renamed))
        XCTAssertNotEqual(key(asset),key(asset,version:2))
        XCTAssertNotEqual(key(asset),key(asset,pixels:1024))
        XCTAssertNotEqual(key(asset),key(asset,space:.source))
        var changed = asset; changed.identity += "-replacement"
        XCTAssertNotEqual(key(asset),key(changed))
        changed = asset; changed.modified += 1
        XCTAssertNotEqual(key(asset),key(changed))
        changed = asset; changed.size += 1
        XCTAssertNotEqual(key(asset),key(changed))
        changed = asset; changed.editVersion = "new-recipe"
        XCTAssertNotEqual(key(asset),key(changed))
        XCTAssertEqual(key(asset,pixels:1),key(asset,pixels:64))
        XCTAssertEqual(key(asset,pixels:9000),key(asset,pixels:8192))
    }
    func testBehaviorClearRemovesOriginalDiskAndMemoryPreviewsAndRegenerates() async throws {
        let directory = try sandbox(), asset = try fixture(directory.appendingPathComponent("photo.png"))
        let cache = directory.appendingPathComponent("cache")
        let originals = try ThumbnailService(directory:cache)
        _ = try await originals.image(for:asset,pixels:512)
        XCTAssertNotNil(originals.cachedImage(for:asset,pixels:512))
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath:cache.path).isEmpty)
        try await originals.clear()
        XCTAssertNil(originals.cachedImage(for:asset,pixels:512))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath:cache.path).isEmpty)
        let regenerated = try await originals.image(for:asset,pixels:512)
        XCTAssertEqual(regenerated.width,80); XCTAssertEqual(regenerated.height,60)
        XCTAssertNotNil(originals.cachedImage(for:asset,pixels:512))
    }
    private func sandbox() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("xpix-workflow-\(UUID())")
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        addTeardownBlock { try? FileManager.default.removeItem(at:directory) }
        return directory
    }
    private func fixture(_ url: URL, width: Int = 80, height: Int = 60, striped: Bool = false) throws -> Asset {
        let context = try XCTUnwrap(CGContext(data:nil,width:width,height:height,bitsPerComponent:8,bytesPerRow:0,
            space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue))
        if striped {
            for x in 0..<width {
                context.setFillColor(CGColor(gray:x.isMultiple(of:2) ? 0 : 1,alpha:1))
                context.fill(CGRect(x:x,y:0,width:1,height:height))
            }
        } else {
            context.setFillColor(CGColor(red:0.4,green:0.2,blue:0.1,alpha:1))
            context.fill(CGRect(x:0,y:0,width:width,height:height))
        }
        let type = url.pathExtension == "jpg" ? UTType.jpeg : UTType.png
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL,type.identifier as CFString,1,nil))
        CGImageDestinationAddImage(destination,try XCTUnwrap(context.makeImage()),nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let root = FolderRoot(id:UUID().uuidString,path:url.deletingLastPathComponent().path,bookmark:Data())
        return try PhotoIndexer.read(url,root:root)
    }
    private func pixels(_ image: CGImage) -> [UInt8] {
        let context = CGContext(data:nil,width:image.width,height:image.height,bitsPerComponent:8,bytesPerRow:image.width * 4,
            space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image,in:CGRect(x:0,y:0,width:image.width,height:image.height))
        return Array(UnsafeBufferPointer(start:context.data!.assumingMemoryBound(to:UInt8.self),count:image.width * image.height * 4))
    }
    func testBatchExportPreservesExistingFilesAndEveryInput() async throws {
        let directory = try sandbox()
        let first = try fixture(directory.appendingPathComponent("photo.png"))
        let second = try fixture(directory.appendingPathComponent("photo.jpg"))
        let firstBytes = try Data(contentsOf:first.url), secondBytes = try Data(contentsOf:second.url)
        var settings = ExportSettings(); settings.filename = "{{.name}}"; settings.watermarkEnabled = false
        let service = PhotoExportService()
        let report = await service.export([first,second],settings:settings,configuration:Configuration(),to:directory)
        XCTAssertEqual(report.written,2); XCTAssertTrue(report.failures.isEmpty)
        XCTAssertEqual(try Data(contentsOf:first.url),firstBytes)
        XCTAssertEqual(try Data(contentsOf:second.url),secondBytes)
        XCTAssertTrue(FileManager.default.fileExists(atPath:directory.appendingPathComponent("photo-2.jpg").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath:directory.appendingPathComponent("photo-3.jpg").path))
    }
    func testExportRejectsFilenamePaths() async throws {
        let directory = try sandbox(), output = directory.appendingPathComponent("output")
        try FileManager.default.createDirectory(at:output,withIntermediateDirectories:true)
        let asset = try fixture(directory.appendingPathComponent("photo.png"))
        for name in ["../escape", "/escape", "folder/photo", ".."] {
            var settings = ExportSettings(); settings.filename = name; settings.watermarkEnabled = false
            let report = await PhotoExportService().export([asset],settings:settings,configuration:Configuration(),to:output)
            XCTAssertEqual(report.written,0); XCTAssertEqual(report.failures.count,1)
        }
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath:output.path).isEmpty)
    }
    func testCreateNewCommitNeverReplacesAnExistingFileForAnyEncoder() throws {
        let directory = try sandbox(), asset = try fixture(directory.appendingPathComponent("source.png"))
        let pipeline = Pipeline(), document = try pipeline.open(asset.url)
        for ext in ["jpg","png","webp"] {
            let output = directory.appendingPathComponent("existing.\(ext)")
            let sentinel = Data("existing work".utf8); try sentinel.write(to:output)
            XCTAssertThrowsError(try pipeline.write(document,to:output,configuration:Configuration(),policy:.createNew))
            XCTAssertEqual(try Data(contentsOf:output),sentinel)
        }
    }
    func testConcurrentCreateNewHasExactlyOneWinner() async throws {
        let directory = try sandbox(), asset = try fixture(directory.appendingPathComponent("source.png"))
        let input = asset.url, output = directory.appendingPathComponent("result.png")
        let successes = await withTaskGroup(of:Bool.self) { group in
            for _ in 0..<4 {
                group.addTask {
                    do {
                        let pipeline = Pipeline()
                        try pipeline.write(pipeline.open(input),to:output,configuration:Configuration(),policy:.createNew)
                        return true
                    } catch { return false }
                }
            }
            var successes = 0
            for await written in group { if written { successes += 1 } }
            return successes
        }
        XCTAssertEqual(successes,1)
        XCTAssertNotNil(CGImageSourceCreateWithURL(output as CFURL,nil))
    }
    func testChangedSourceCannotRestoreCachedEditsOrOverwriteArchive() async throws {
        let directory = try sandbox(), url = directory.appendingPathComponent("source.png")
        let asset = try fixture(url), archive = directory.appendingPathComponent("edits")
        let session = EditSession(directory:archive)
        _ = try await session.restore(asset)
        var grade = ColorGrade(); grade.exposure = 1
        try await session.save(grade,asset:asset,revision:1)
        let editFile = archive.appendingPathComponent(asset.id).appendingPathExtension("json")
        let before = try Data(contentsOf:editFile)
        var changed = try fixture(url,width:120); changed.id = asset.id
        do { _ = try await session.restore(asset); XCTFail("Stale source should be rejected") } catch {}
        do { _ = try await session.restore(changed); XCTFail("Cached edit must not rebind to new source") } catch {}
        do { try await session.save(ColorGrade(),asset:changed,revision:2); XCTFail("Old archive must stay intact") } catch {}
        XCTAssertEqual(try Data(contentsOf:editFile),before)
    }
    func testSwitchingPhotosAndOutOfOrderSavesKeepIndependentEdits() async throws {
        let directory = try sandbox(), archive = directory.appendingPathComponent("edits")
        let first = try fixture(directory.appendingPathComponent("one.png"))
        let second = try fixture(directory.appendingPathComponent("two.png"))
        let session = EditSession(directory:archive)
        _ = try await session.restore(first); _ = try await session.restore(second)
        var a = ColorGrade(); a.exposure = 1
        var b = ColorGrade(); b.exposure = -1
        try await session.save(a,asset:first,revision:2)
        try await session.save(b,asset:second,revision:3)
        try await session.save(b,asset:first,revision:1)
        let restoredA = try await session.restore(first), restoredB = try await session.restore(second)
        XCTAssertEqual(restoredA,a); XCTAssertEqual(restoredB,b)
        let reopened = EditSession(directory:archive)
        let durable = try await reopened.restore(first)
        XCTAssertEqual(durable,a)
    }
    func testExportPreviewAndOutputUseTheSameImmutableRecipe() async throws {
        let directory = try sandbox(), asset = try fixture(directory.appendingPathComponent("source.png"))
        let renderer = EditRenderer(); _ = try await renderer.loadAsset(asset)
        let rendered = await renderer.render(.init(asset:asset.id,grade:ColorGrade(),cropped:true,warning:false))
        let old = try XCTUnwrap(rendered)
        let frame = EditPreview(asset:asset,grade:old.grade,image:old.preview)
        var grade = ColorGrade(); grade.exposure = -2
        XCTAssertNil(frame.image(for:asset,grade:grade))
        XCTAssertNotNil(frame.image(for:asset,grade:ColorGrade()))
        let service = PhotoExportService()
        await service.carry([asset.id:EditSnapshot(asset:asset,grade:grade)])
        let renderedPreview = await service.preview(asset,preset:nil,pixels:80)
        let preview = try XCTUnwrap(renderedPreview)
        let previewCG = try XCTUnwrap(preview.cgImage(forProposedRect:nil,context:nil,hints:nil))
        var settings = ExportSettings(); settings.filename = "output"; settings.watermarkEnabled = false
        var configuration = Configuration(); configuration.output.format = "png"
        let report = await service.export([asset],settings:settings,configuration:configuration,to:directory)
        XCTAssertEqual(report.written,1)
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(directory.appendingPathComponent("output.png") as CFURL,nil))
        let output = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source,0,nil))
        let a = pixels(previewCG), b = pixels(output)
        XCTAssertEqual(a.count,b.count)
        XCTAssertLessThanOrEqual(zip(a,b).map { abs(Int($0)-Int($1)) }.max() ?? 255,2)
    }
    func testDetailRenderingRetainsOriginalPixelResolutionBeyond4096() async throws {
        let directory = try sandbox()
        let asset = try fixture(directory.appendingPathComponent("stripes.png"),width:6000,height:100,striped:true)
        let renderer = EditRenderer(); _ = try await renderer.loadAsset(asset)
        let requested = EditRenderer.DetailRequest(asset:asset.id,grade:ColorGrade(),
            rect:CGRect(x:0.5,y:0,width:0.02,height:1),pixels:CGSize(width:120,height:100))
        let renderedDetail = await renderer.renderDetail(requested)
        let detail = try XCTUnwrap(renderedDetail)
        XCTAssertEqual(detail.image.width,120); XCTAssertEqual(detail.image.height,100)
        let samples = pixels(detail.image)
        for x in 0..<120 { XCTAssertEqual(Int(samples[x * 4]),x.isMultiple(of:2) ? 0 : 255,accuracy:1) }
        let other = try fixture(directory.appendingPathComponent("other.png"))
        _ = try await renderer.loadAsset(other)
        let stale = await renderer.renderDetail(requested)
        XCTAssertNil(stale, "An old photo's queued request must not render the new source")
    }
    func testComparisonDetailsKeepGeometryAlignedWithoutApplyingGradingToBefore() async throws {
        let directory = try sandbox()
        let asset = try fixture(directory.appendingPathComponent("comparison.png"),width:6000,height:200,striped:true)
        let renderer = EditRenderer(); _ = try await renderer.loadAsset(asset)
        var grade = ColorGrade()
        grade.exposure = -2
        grade.mirrored = true
        grade.crop = ColorGrade.Crop(x:0.1,y:0.1,width:0.8,height:0.8)
        let rect = CGRect(x:0.5,y:0.25,width:0.025,height:0.5)
        let size = CGSize(width:120,height:80)
        let beforeResult = await renderer.renderDetail(.init(asset:asset.id,grade:grade.geometryOnly,rect:rect,pixels:size))
        let afterResult = await renderer.renderDetail(.init(asset:asset.id,grade:grade,rect:rect,pixels:size))
        let before = try XCTUnwrap(beforeResult), after = try XCTUnwrap(afterResult)
        XCTAssertEqual(before.rect,after.rect)
        XCTAssertEqual(before.image.width,after.image.width)
        XCTAssertEqual(before.image.height,after.image.height)
        XCTAssertEqual(before.image.width,120)
        let a = pixels(before.image), b = pixels(after.image)
        let white = try XCTUnwrap((0..<before.image.width).first { a[$0 * 4] > 200 })
        XCTAssertGreaterThan(a[white * 4],b[white * 4])
        // Grading changes only the edited pane; the geometry-only detail stays reusable.
        grade.exposure = -1
        XCTAssertEqual(before.grade,grade.geometryOnly)
        XCTAssertNotEqual(after.grade,grade)
    }
    func testExportJobKeepsItsRecipeWhenCarryChangesDuringProgress() async throws {
        let directory = try sandbox(), output = directory.appendingPathComponent("output")
        try FileManager.default.createDirectory(at:output,withIntermediateDirectories:true)
        let first = try fixture(directory.appendingPathComponent("one.png"))
        let second = try fixture(directory.appendingPathComponent("two.png"))
        var grade = ColorGrade(); grade.exposure = -2
        let service = PhotoExportService()
        await service.carry([first.id:EditSnapshot(asset:first,grade:grade),second.id:EditSnapshot(asset:second,grade:grade)])
        var settings = ExportSettings(); settings.filename = "{{.name}}"; settings.watermarkEnabled = false
        var configuration = Configuration(); configuration.output.format = "png"
        let report = await service.export([first,second],settings:settings,configuration:configuration,to:output) { _,_ in
            await service.carry([:])
        }
        XCTAssertEqual(report.written,2)
        func read(_ name: String) throws -> [UInt8] {
            let source = try XCTUnwrap(CGImageSourceCreateWithURL(output.appendingPathComponent(name) as CFURL,nil))
            return pixels(try XCTUnwrap(CGImageSourceCreateImageAtIndex(source,0,nil)))
        }
        XCTAssertEqual(try read("one.png"),try read("two.png"))
    }
    func testRenamingSourceKeepsSessionAndDurableEdits() async throws {
        let directory = try sandbox(), asset = try fixture(directory.appendingPathComponent("one.png"))
        let archive = directory.appendingPathComponent("edits"), session = EditSession(directory:archive)
        _ = try await session.restore(asset)
        var grade = ColorGrade(); grade.exposure = 1
        try await session.save(grade,asset:asset,revision:1)
        let renamedURL = directory.appendingPathComponent("renamed.png")
        try FileManager.default.moveItem(at:asset.url,to:renamedURL)
        let root = FolderRoot(id:asset.rootID,path:directory.path,bookmark:Data())
        var renamed = try PhotoIndexer.read(renamedURL,root:root); renamed.id = asset.id
        let cached = try await session.restore(renamed)
        let durable = try await EditSession(directory:archive).restore(renamed)
        XCTAssertEqual(cached,grade); XCTAssertEqual(durable,grade)
    }
}
