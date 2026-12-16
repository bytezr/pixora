import XCTest
import SQLite3
import Foundation
import ImageIO
import UniformTypeIdentifiers
@testable import PhotoLibrary

final class LibraryTests: XCTestCase {
    private func sandbox() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("xpix-library-\(UUID())")
        try FileManager.default.createDirectory(at:url,withIntermediateDirectories:true)
        addTeardownBlock { try? FileManager.default.removeItem(at:url) }; return url
    }
    private func fixture(_ url: URL) throws {
        let space = CGColorSpace(name:CGColorSpace.displayP3)!
        let context = CGContext(data:nil,width:80,height:60,bitsPerComponent:8,bytesPerRow:0,space:space,bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(colorSpace:space,components:[0.8,0.2,0.1,1])!); context.fill(CGRect(x:0,y:0,width:80,height:60))
        let destination = CGImageDestinationCreateWithURL(url as CFURL,UTType.jpeg.identifier as CFString,1,nil)!
        CGImageDestinationAddImage(destination,context.makeImage()!,[kCGImagePropertyOrientation:6] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
    }
    func testPersistenceRenameMissingAndRestore() async throws {
        let base = try sandbox(); let photos = base.appendingPathComponent("photos")
        try FileManager.default.createDirectory(at:photos,withIntermediateDirectories:true)
        let original = photos.appendingPathComponent("first.jpg"); try fixture(original)
        let originalBytes = try Data(contentsOf:original)
        let db = base.appendingPathComponent("index.sqlite")
        let repository = try PhotoRepository(url:db); let root = try await repository.addRoot(photos)
        let indexer = PhotoIndexer(repository:repository)
        try await indexer.scan(root) { _ in }
        let firstPage = try await repository.query(PhotoQuery())
        let first = try XCTUnwrap(firstPage.assets.first)
        try await repository.mark(ids:[first.id],rating:5,flag:1,label:3)
        let moved = photos.appendingPathComponent("renamed.jpg"); try FileManager.default.moveItem(at:original,to:moved)
        try await indexer.scan(root) { _ in }
        let renamedPage = try await repository.query(PhotoQuery())
        let renamed = try XCTUnwrap(renamedPage.assets.first)
        XCTAssertEqual(renamed.id,first.id); XCTAssertEqual(renamed.rating,5); XCTAssertEqual(renamed.flag,1); XCTAssertEqual(renamed.label,3); XCTAssertEqual(renamed.name,"renamed.jpg")
        let outside = base.appendingPathComponent("outside.jpg"); try FileManager.default.moveItem(at:moved,to:outside)
        try await indexer.scan(root) { _ in }
        let missing = try await repository.query(PhotoQuery()); XCTAssertTrue(missing.assets[0].missing)
        try FileManager.default.moveItem(at:outside,to:moved)
        try await indexer.scan(root) { _ in }
        let reopened = try PhotoRepository(url:db)
        var query = PhotoQuery(); query.minimumRating = 4; query.flag = 1; query.label = 3
        let restored = try await reopened.query(query)
        XCTAssertEqual(restored.total,1); XCTAssertFalse(restored.assets[0].missing); XCTAssertEqual(restored.assets[0].id,first.id)
        XCTAssertEqual(try Data(contentsOf:moved),originalBytes)
        try await repository.removeRoot(root.id)
        XCTAssertTrue(FileManager.default.fileExists(atPath:moved.path))
    }
    func testThumbnailOrientationAndColorSpaceCache() async throws {
        let base = try sandbox(); let photos = base.appendingPathComponent("photos")
        try FileManager.default.createDirectory(at:photos,withIntermediateDirectories:true)
        let url = photos.appendingPathComponent("portrait.jpg"); try fixture(url)
        let repository = try PhotoRepository(url:base.appendingPathComponent("db.sqlite")); let root = try await repository.addRoot(photos)
        let asset = try PhotoIndexer.read(url,root:root)
        let cacheURL = base.appendingPathComponent("cache")
        let service = try ThumbnailService(directory:cacheURL)
        let image = try await service.image(for:asset,pixels:512)
        XCTAssertEqual(image.width,60); XCTAssertEqual(image.height,80)
        XCTAssertEqual(image.colorSpace?.name,CGColorSpace.displayP3)
        let fresh = try ThumbnailService(directory:cacheURL)
        let cached = try await fresh.image(for:asset,pixels:512)
        XCTAssertEqual(cached.width,image.width); XCTAssertEqual(cached.colorSpace?.name,image.colorSpace?.name)
    }
    func testThumbnailConcurrentRequestsAndQueuedCancellationReleaseSlots() async throws {
        let base = try sandbox(); let photos = base.appendingPathComponent("photos")
        try FileManager.default.createDirectory(at:photos,withIntermediateDirectories:true)
        let repository = try PhotoRepository(url:base.appendingPathComponent("db.sqlite")); let root = try await repository.addRoot(photos)
        var assets: [Asset] = []
        for index in 0..<24 { let url = photos.appendingPathComponent("p\(index).jpg"); try fixture(url); assets.append(try PhotoIndexer.read(url,root:root)) }
        // One slot, so every request but the first queues and a leaked slot would hang the next call.
        let service = try ThumbnailService(directory:base.appendingPathComponent("cache"),decodeLimit:1)
        let tasks = assets.map { asset in Task { try await service.image(for:asset,pixels:256) } }
        for (index,task) in tasks.enumerated() where index % 2 == 1 { task.cancel() }
        for (index,task) in tasks.enumerated() {
            do {
                let image = try await task.value
                XCTAssertEqual(image.width,60); XCTAssertEqual(image.height,80)
            } catch is CancellationError {
                XCTAssertEqual(index % 2,1,"uncancelled request \(index) was cancelled")
            }
        }
        let after = try await service.image(for:assets[1],pixels:128)
        XCTAssertEqual(after.height,80)
    }
    func testGalleryScrollStepsOncePerNotchAndOncePerGesture() {
        var wheel = GalleryScroll()
        XCTAssertEqual(wheel.step(deltaX:0,deltaY:-1,precise:false,phase:.none),1)
        XCTAssertEqual(wheel.step(deltaX:0,deltaY:-3,precise:false,phase:.none),1)
        XCTAssertEqual(wheel.step(deltaX:0,deltaY:2,precise:false,phase:.none),-1)
        XCTAssertEqual(wheel.step(deltaX:0,deltaY:0,precise:false,phase:.none),0)
        var pad = GalleryScroll()
        XCTAssertEqual(pad.step(deltaX:0,deltaY:-10,precise:true,phase:.began),0)
        XCTAssertEqual(pad.step(deltaX:0,deltaY:-20,precise:true,phase:.changed),1)
        XCTAssertEqual(pad.step(deltaX:0,deltaY:-200,precise:true,phase:.changed),0,"a long swipe is still one photo")
        XCTAssertEqual(pad.step(deltaX:0,deltaY:-80,precise:true,phase:.momentum),0)
        XCTAssertEqual(pad.step(deltaX:0,deltaY:0,precise:true,phase:.ended),0)
        XCTAssertEqual(pad.step(deltaX:30,deltaY:-5,precise:true,phase:.began),-1,"the dominant axis decides")
    }
    func testUrgentThumbnailRequestsQueueAheadOfTheGrid() async throws {
        let base = try sandbox(); let photos = base.appendingPathComponent("photos")
        try FileManager.default.createDirectory(at:photos,withIntermediateDirectories:true)
        // Large enough that each decode takes a while; every size is its own cache entry.
        let url = photos.appendingPathComponent("large.jpg")
        let context = CGContext(data:nil,width:4000,height:3000,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue)!
        // Noise: a flat image decodes too fast for anything to queue.
        let bytes = context.data!.assumingMemoryBound(to:UInt32.self)
        var seed: UInt32 = 1
        for index in 0..<(context.bytesPerRow / 4 * 3000) { seed = seed &* 1664525 &+ 1013904223; bytes[index] = seed }
        let destination = CGImageDestinationCreateWithURL(url as CFURL,UTType.jpeg.identifier as CFString,1,nil)!
        CGImageDestinationAddImage(destination,context.makeImage()!,nil); XCTAssertTrue(CGImageDestinationFinalize(destination))
        let repository = try PhotoRepository(url:base.appendingPathComponent("db.sqlite")); let root = try await repository.addRoot(photos)
        let asset = try PhotoIndexer.read(url,root:root)
        let service = try ThumbnailService(directory:base.appendingPathComponent("cache"),decodeLimit:1)
        XCTAssertNil(service.cachedImage(for:asset,pixels:400))
        let order = OrderLog()
        let grid = (0..<8).map { n in Task { _ = try await service.image(for:asset,pixels:300 + n); await order.add("grid\(n)") } }
        try await Task.sleep(nanoseconds:30_000_000)
        let opened = try await service.image(for:asset,pixels:400,urgent:true); await order.add("urgent")
        for task in grid { _ = try await task.value }
        let finished = await order.names
        // At most the decode holding the slot, and one that took a freed slot before the urgent request queued, finish ahead of it.
        XCTAssertLessThanOrEqual(finished.firstIndex(of:"urgent")!,2,"\(finished)")
        // NSCache may evict under memory pressure (it did during a parallel build),
        // so only a hit that is there has to be the right image.
        if let cached = service.cachedImage(for:asset,pixels:400) { XCTAssertEqual(cached.width,opened.width) }
    }
    func testRemovedAssetLeavesIndexTagsAndThumbnailCache() async throws {
        let base = try sandbox(); let photos = base.appendingPathComponent("photos")
        try FileManager.default.createDirectory(at:photos,withIntermediateDirectories:true)
        for name in ["keep.jpg","gone.jpg"] { try fixture(photos.appendingPathComponent(name)) }
        let repository = try PhotoRepository(url:base.appendingPathComponent("db.sqlite")); let root = try await repository.addRoot(photos)
        try await PhotoIndexer(repository:repository).scan(root) { _ in }
        let assets = try await repository.query(PhotoQuery()).assets
        let gone = try XCTUnwrap(assets.first { $0.name == "gone.jpg" })
        try await repository.mark(ids:[gone.id],rating:5)
        try await repository.setTags([gone.id:["landscape"]])
        let cacheURL = base.appendingPathComponent("cache")
        let service = try ThumbnailService(directory:cacheURL)
        _ = try await service.image(for:gone,pixels:512)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath:cacheURL.path).count,1)
        var tagged = PhotoQuery(); tagged.tag = "landscape"
        let before = try await repository.query(tagged); XCTAssertEqual(before.total,1)
        try await repository.removeAssets(ids:[gone.id])
        await service.evict(gone)
        let left = try await repository.query(PhotoQuery())
        XCTAssertEqual(left.total,1); XCTAssertEqual(left.assets.map(\.name),["keep.jpg"])
        let tags = try await repository.query(tagged)
        XCTAssertEqual(tags.total,0)
        XCTAssertNil(service.cachedImage(for:gone,pixels:512))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath:cacheURL.path).isEmpty)
    }
    func testPaginationAndTenThousandIndex() async throws {
        let base = try sandbox(); let photos = base.appendingPathComponent("photos")
        try FileManager.default.createDirectory(at:photos,withIntermediateDirectories:true)
        let url = photos.appendingPathComponent("template.jpg"); try fixture(url)
        let repository = try PhotoRepository(url:base.appendingPathComponent("db.sqlite")); let root = try await repository.addRoot(photos)
        let original = try PhotoIndexer.read(url,root:root)
        let start = Date()
        for batch in 0..<100 {
            var assets: [Asset] = []
            for index in 0..<100 { var a = original; let n = batch * 100 + index; a.id = "asset-\(n)"; a.identity = "fixture-\(n)"; a.path = photos.appendingPathComponent(String(format:"photo-%05d.jpg",n)).path; assets.append(a) }
            try await repository.ingest(assets,token:"test")
        }
        let queryStart = Date(); let page1 = try await repository.query(PhotoQuery()); let page2 = try await repository.query(PhotoQuery(),offset:300)
        XCTAssertEqual(page1.total,10000); XCTAssertEqual(page1.assets.count,300); XCTAssertTrue(Set(page1.assets.map(\.id)).isDisjoint(with:Set(page2.assets.map(\.id))))
        print("BENCHMARK synthetic 10000 rows: write=\(queryStart.timeIntervalSince(start))s two-pages=\(Date().timeIntervalSince(queryStart))s")
        do { try await repository.mark(ids:["asset-1"],rating:6); XCTFail("invalid rating accepted") } catch {}
        let unchanged = try await repository.query(PhotoQuery()); XCTAssertTrue(unchanged.assets.allSatisfy { $0.rating == 0 })
    }
    func testParentRenameAndCoordinatedMovePreserveAnnotations() async throws {
        let base = try sandbox(); let photos = base.appendingPathComponent("photos")
        let target = base.appendingPathComponent("target")
        try FileManager.default.createDirectory(at:photos,withIntermediateDirectories:true)
        try FileManager.default.createDirectory(at:target,withIntermediateDirectories:true)
        let file = photos.appendingPathComponent("sample.jpg"); try fixture(file)
        let repo = try PhotoRepository(url:base.appendingPathComponent("db.sqlite"))
        let root = try await repo.addRoot(photos); let targetRoot = try await repo.addRoot(target)
        let indexer = PhotoIndexer(repository:repo); try await indexer.scan(root) { _ in }
        let before = try await repo.query(PhotoQuery()).assets[0]
        try await repo.mark(ids:[before.id],rating:4,flag:-1,label:5)
        let renamed = base.appendingPathComponent("renamed-parent")
        try FileManager.default.moveItem(at:photos,to:renamed)
        try await indexer.scan(root) { _ in }
        let after = try await repo.query(PhotoQuery()).assets[0]
        XCTAssertEqual(after.id,before.id); XCTAssertEqual(after.rating,4); XCTAssertEqual(after.url.resolvingSymlinksInPath(),renamed.appendingPathComponent("sample.jpg").resolvingSymlinksInPath())
        let operations = PhotoFileOperations(repository:repo)
        try await operations.move(after,to:target.appendingPathComponent("moved.jpg"),root:targetRoot)
        let moved = try await repo.query(PhotoQuery()).assets[0]
        XCTAssertEqual(moved.id,before.id); XCTAssertEqual(moved.flag,-1); XCTAssertEqual(moved.label,5); XCTAssertEqual(moved.rootID,targetRoot.id)
        XCTAssertTrue(FileManager.default.fileExists(atPath:moved.path))
    }
    func testCancelledScanNeverMarksExistingFilesMissing() async throws {
        let base = try sandbox(); let photos = base.appendingPathComponent("photos")
        try FileManager.default.createDirectory(at:photos,withIntermediateDirectories:true)
        let repo = try PhotoRepository(url:base.appendingPathComponent("db.sqlite")); let root = try await repo.addRoot(photos)
        for i in 0..<1000 { try fixture(photos.appendingPathComponent("\(i).jpg")) }
        let indexer = PhotoIndexer(repository:repo); try await indexer.scan(root) { _ in }
        let task = Task {
            try await indexer.scan(root) { progress in
                if !progress.complete { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        do { try await task.value; XCTFail("Expected cancellation") } catch is CancellationError {} catch { throw error }
        let page = try await repo.query(PhotoQuery()); XCTAssertEqual(page.total,1000); XCTAssertFalse(page.assets.contains(where: \.missing))
    }
    func testBatchMarksPersistWithoutChangingUnselectedAssets() async throws {
        let base = try sandbox(); let photos = base.appendingPathComponent("photos")
        try FileManager.default.createDirectory(at:photos,withIntermediateDirectories:true)
        for i in 0..<3 { try fixture(photos.appendingPathComponent("\(i).jpg")) }
        let database = base.appendingPathComponent("db.sqlite")
        let repo = try PhotoRepository(url:database); let root = try await repo.addRoot(photos)
        try await PhotoIndexer(repository:repo).scan(root) { _ in }
        let originals = try await repo.query(PhotoQuery()).assets
        let selected = Set(originals.prefix(2).map(\.id))
        try await repo.mark(ids:selected,rating:5,flag:1,label:4)
        let reopened = try PhotoRepository(url:database)
        var filter = PhotoQuery(); filter.minimumRating = 5; filter.flag = 1; filter.label = 4
        let marked = try await reopened.query(filter)
        XCTAssertEqual(Set(marked.assets.map(\.id)),selected)
        try await repo.mark(ids:selected,rating:0)
        let cleared = try await reopened.query(PhotoQuery()).assets
        for asset in cleared {
            XCTAssertEqual(asset.rating,0)
            XCTAssertEqual(asset.flag,selected.contains(asset.id) ? 1 : 0)
            XCTAssertEqual(asset.label,selected.contains(asset.id) ? 4 : 0)
        }
    }
    func testDirectoryQueryDoesNotIncludeDescendantsAndListsEmptyFolders() async throws {
        let base = try sandbox(); let photos = base.appendingPathComponent("photos")
        let child = photos.appendingPathComponent("child")
        let empty = photos.appendingPathComponent("empty")
        let grandchild = child.appendingPathComponent("grandchild")
        for directory in [photos,child,empty,grandchild] { try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true) }
        try fixture(photos.appendingPathComponent("root.jpg"))
        try fixture(child.appendingPathComponent("child.jpg"))
        try fixture(grandchild.appendingPathComponent("deep.jpg"))
        try FileManager.default.createSymbolicLink(at:photos.appendingPathComponent("loop"),withDestinationURL:photos)
        let repo = try PhotoRepository(url:base.appendingPathComponent("db.sqlite"))
        let root = try await repo.addRoot(photos); let access = try FolderAccess(root:root)
        try await PhotoIndexer(repository:repo).scan(root) { _ in }
        var query = PhotoQuery(); query.rootID = root.id; query.directory = access.url.path
        let first = try await repo.query(query)
        XCTAssertEqual(first.assets.map(\.name),["root.jpg"])
        let browser = DirectoryBrowser()
        let folders = try await browser.children(of:BrowserFolder(rootID:root.id,path:access.url.path))
        XCTAssertEqual(folders.map(\.name),["child","empty"])
        query.directory = folders.first!.path
        let second = try await repo.query(query)
        XCTAssertEqual(second.assets.map(\.name),["child.jpg"])
        query.search = "deep"
        let localSearch = try await repo.query(query); XCTAssertEqual(localSearch.total,0)
        query.directory = folders.last!.path; query.search = ""
        let emptyPage = try await repo.query(query); XCTAssertEqual(emptyPage.total,0)
    }
    func testSubtreeAndLibraryScopesReachDescendantsWithoutCatchingSiblings() async throws {
        let base = try sandbox(); let photos = base.appendingPathComponent("photos")
        let child = photos.appendingPathComponent("child")
        let deep = child.appendingPathComponent("deep")
        // A sibling whose name starts with the scoped directory's name: a prefix
        // range that forgot the separator would sweep it in.
        let sibling = photos.appendingPathComponent("child-extra")
        for directory in [photos,child,deep,sibling] { try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true) }
        try fixture(photos.appendingPathComponent("top.jpg"))
        try fixture(child.appendingPathComponent("mid.jpg"))
        try fixture(deep.appendingPathComponent("low.jpg"))
        try fixture(sibling.appendingPathComponent("stranger.jpg"))
        let repo = try PhotoRepository(url:base.appendingPathComponent("db.sqlite"))
        let root = try await repo.addRoot(photos); let access = try FolderAccess(root:root)
        try await PhotoIndexer(repository:repo).scan(root) { _ in }
        var query = PhotoQuery(); query.rootID = root.id
        query.directory = access.url.appendingPathComponent("child").path
        query.scope = .folder
        let folderOnly = try await repo.query(query)
        XCTAssertEqual(folderOnly.assets.map(\.name),["mid.jpg"])
        query.scope = .subtree
        let subtree = try await repo.query(query)
        XCTAssertEqual(subtree.assets.map(\.name).sorted(),["low.jpg","mid.jpg"])
        query.scope = .library
        let library = try await repo.query(query)
        XCTAssertEqual(library.total,4)
        // The library scope ignores the directory it was given, not the filters.
        query.minimumRating = 1
        let filtered = try await repo.query(query)
        XCTAssertEqual(filtered.total,0)
    }
    func testExportSettingsReadOnlyTheirOwnSection() throws {
        let settings = ExportSettings.parse(ExportSettings.template)
        XCTAssertEqual(settings.preset,"")
        XCTAssertEqual(settings.watermark,"{{.Model}}")
        XCTAssertEqual(settings.filename,"{{.name}}_{{.preset}}")
        // Keys outside [export] belong to the CLI and must not be picked up: both
        // sections have a `position`-shaped world of their own, and reading across
        // them would make one file mean two different things.
        let mixed = """
        [export]
        preset = "VV"
        [watermark]
        preset = "NN"
        opacity = 0.7
        """
        XCTAssertEqual(ExportSettings.parse(mixed).preset,"VV")
        // Comments, bare values and stray whitespace all survive.
        let loose = """
        [export]
          preset = NEG   # 尾注释
        filename = "{{.name}}"
        # watermark = "忽略我"
        """
        let parsed = ExportSettings.parse(loose)
        XCTAssertEqual(parsed.preset,"NEG")
        XCTAssertEqual(parsed.filename,"{{.name}}")
        XCTAssertEqual(parsed.watermark,"")
        // A file with no [export] section at all still yields usable defaults.
        XCTAssertEqual(ExportSettings.parse("[output]\nformat = \"png\""),ExportSettings())
    }
    /// The app edits these settings now, so the file it writes has to read back as
    /// the same settings — and has to keep the CLI's sections intact, because one
    /// file serves both programs.
    func testExportSettingsSurviveBeingWrittenAndReadBack() throws {
        var settings = ExportSettings()
        settings.preset = "VV"
        settings.watermark = "{{.Model}} · {{.FocalLength}}"
        settings.watermarkEnabled = false
        settings.filename = "{{.index}}-{{.name}}"
        let cli = """
        [watermark]
        position = "top-left"
        margin = 40

        [output]
        format = "png"
        quality = 88
        """
        let document = settings.document(configuration:cli)
        XCTAssertEqual(ExportSettings.parse(document),settings)
        // The CLI's own keys are passed through untouched.
        XCTAssertTrue(document.contains("position = \"top-left\""))
        XCTAssertTrue(document.contains("quality = 88"))
        // The switch is not the text: turning the watermark off keeps what was typed.
        XCTAssertEqual(ExportSettings.parse(document).watermark,settings.watermark)
        XCTAssertFalse(ExportSettings.parse(document).marksPhotos)
        // And an empty text means no watermark however the switch stands.
        var blank = ExportSettings(); blank.watermarkEnabled = true
        XCTAssertFalse(blank.marksPhotos)
        // The starting file the app writes is itself readable, watermark included.
        let fresh = ExportSettings.parse(ExportSettings.template)
        XCTAssertTrue(fresh.marksPhotos)
        XCTAssertEqual(fresh.watermark,"{{.Model}}")
    }
    /// A watermark holding a date format holds quotes, and quotes have to survive
    /// the file. Regression: the writer escaped them correctly and the reader
    /// handed the backslashes back, so the template engine refused the line and
    /// the photo was stamped with its own source.
    func testTemplatesWithQuotesAndSlashesSurviveTheFile() {
        var settings = ExportSettings()
        settings.watermark = "Perry | Photography © {{formatDateTime .DateTimeRaw \"2006\"}} · {{.Model}}"
        settings.filename = "{{.name}}/{{.preset}}"
        settings.preset = "NN"
        let document = settings.document(configuration:"[output]\nquality = 92")
        XCTAssertEqual(ExportSettings.parse(document),settings)
        // Escaped in the file, not raw: the CLI reads the same line.
        XCTAssertTrue(document.contains("\\\"2006\\\""))
        // A slash is written as itself — JSON would have escaped it, and `\\/` is
        // not a TOML escape, so the CLI's parser would have rejected the file.
        XCTAssertTrue(document.contains("{{.name}}/{{.preset}}"))
        // Backslashes and the escapes TOML does define come back as they went in.
        var odd = ExportSettings()
        odd.watermark = "a\\b\tc\"d"
        XCTAssertEqual(ExportSettings.parse(odd.document(configuration:"")).watermark,odd.watermark)
    }
    func testWatermarkTemplatesAreStoredByNameAndSurviveTheFile() throws {
        let folder = try sandbox()
        let url = folder.appendingPathComponent("watermarks.json")
        // Nothing stored yet is not an error; it is an empty list.
        XCTAssertEqual(WatermarkTemplateStore.load(url),[])
        var mine = WatermarkTemplate.sample
        mine.name = "我的署名"
        mine.text = "Perry | Photography © {{formatDateTime .DateTimeRaw \"2006\"}}"
        let stored = WatermarkTemplateStore.adding(mine,to:WatermarkTemplate.builtIn)
        XCTAssertEqual(stored.count,2)
        try WatermarkTemplateStore.save(stored,to:url)
        XCTAssertEqual(WatermarkTemplateStore.load(url),stored)
        // Storing under a name that exists replaces it, in place.
        var edited = mine
        edited.plate = false
        let replaced = WatermarkTemplateStore.adding(edited,to:stored)
        XCTAssertEqual(replaced.count,2)
        XCTAssertEqual(replaced.last,edited)
        XCTAssertEqual(replaced.first,WatermarkTemplate.sample)
        // A file written by something else does not take the app down with it.
        try "not json".write(to:url,atomically:true,encoding:.utf8)
        XCTAssertEqual(WatermarkTemplateStore.load(url),[])
    }
    /// Dragging the watermark snaps to the nearest of the seven positions the CLI
    /// accepts, in view coordinates: y grows downwards, so the top band is small y.
    func testDraggingTheWatermarkSnapsToAPositionTheExporterAccepts() {
        let frame = CGSize(width:300,height:300)
        func at(_ x: CGFloat,_ y: CGFloat) -> String { WatermarkPlacement.nearest(to:CGPoint(x:x,y:y),in:frame) }
        XCTAssertEqual(at(10,10),"top-left")
        XCTAssertEqual(at(150,10),"top-center")
        XCTAssertEqual(at(290,10),"top-right")
        XCTAssertEqual(at(10,290),"bottom-left")
        XCTAssertEqual(at(290,290),"bottom-right")
        XCTAssertEqual(at(150,290),"bottom-center")
        // The middle band is one position wide: there is no middle-left.
        XCTAssertEqual(at(10,150),"center")
        XCTAssertEqual(at(290,150),"center")
        // A drag that leaves the photo still lands somewhere valid.
        XCTAssertEqual(at(-500,-500),"top-left")
        XCTAssertEqual(at(900,900),"bottom-right")
        XCTAssertEqual(WatermarkPlacement.nearest(to:.zero,in:.zero),"center")
        // Everything it can return is something the CLI will accept.
        for x in stride(from:CGFloat(0),through:300,by:25) {
            for y in stride(from:CGFloat(0),through:300,by:25) {
                XCTAssertTrue(WatermarkPlacement.all.contains(at(x,y)),"\(x),\(y)")
            }
        }
    }
    func testBehaviorKeyboardTargetFollowsIdentityAndFallsBackWithinVisibleSelection() {
        let selected: Set<String> = ["otherPage","a","b"]
        XCTAssertEqual(GridSelection.currentIndex(in:["folder","a","b"],selection:selected,preferred:"b"),2)
        XCTAssertEqual(GridSelection.currentIndex(in:["b","a"],selection:selected,preferred:"b"),0)
        XCTAssertEqual(GridSelection.currentIndex(in:["folder","b","a"],selection:selected,preferred:"otherPage"),1)
        XCTAssertEqual(GridSelection.currentIndex(in:["folder","a"],selection:selected,preferred:"folder"),1)
        XCTAssertNil(GridSelection.currentIndex(in:["folder","c"],selection:selected,preferred:"a"))
        XCTAssertNil(GridSelection.currentIndex(in:[],selection:selected,preferred:nil))
    }
    func testShiftClickSelectsRunsAndKeepsWhatWasPickedOut() throws {
        // A run forwards, and the same run backwards.
        XCTAssertEqual(GridSelection.extending([3],from:3,to:5),[3,4,5])
        XCTAssertEqual(GridSelection.extending([5],from:5,to:2),[2,3,4,5])
        // Finder's rule, and the case this was written for: click 1, ⌘-click 3,
        // ⇧-click 5 keeps the 1 instead of replacing the selection with the run.
        XCTAssertEqual(GridSelection.extending([1,3],from:3,to:5),[1,3,4,5])
        // Clicking the anchor itself is a run of one, not an empty selection.
        XCTAssertEqual(GridSelection.extending([2],from:2,to:2),[2])
        // A run can be stretched again from the same anchor, and shrunk again.
        XCTAssertEqual(GridSelection.extending(GridSelection.extending([4],from:4,to:6),from:4,to:8),[4,5,6,7,8])
        // Nothing selected yet still yields the run: the anchor is an item, not a
        // selection, so a ⇧-click after a marks refresh cleared the grid works.
        XCTAssertEqual(GridSelection.extending([],from:4,to:6),[4,5,6])
    }
    func testSelectionAnchorMovesOnPlainClicksOnly() throws {
        // A plain or ⌘ click becomes the next run's start.
        XCTAssertEqual(GridSelection.anchor(after:7,extend:false,previous:2),7)
        // A ⇧-click leaves it, so the run can be restretched from where it began.
        XCTAssertEqual(GridSelection.anchor(after:9,extend:true,previous:2),2)
        // The first click in a fresh grid becomes the anchor whichever key is
        // held, or a ⇧-click would have nothing to measure from and do nothing.
        XCTAssertEqual(GridSelection.anchor(after:5,extend:true,previous:nil),5)
        XCTAssertEqual(GridSelection.anchor(after:5,extend:false,previous:nil),5)
    }
    func testClassifierMapsIdentifiersAndFacesToCategories() throws {
        // Substring matching, so a vocabulary change moves a photo rather than
        // losing it: "cityscape" has to reach 城市 without being listed itself.
        XCTAssertEqual(PhotoClassifier.categories(identifiers:["cityscape","skyscraper"],hasFace:false),["城市"])
        XCTAssertEqual(PhotoClassifier.categories(identifiers:["mountain_range","sky"],hasFace:false),["风光"])
        // A face outranks the classifier: a portrait against a hillside reads as
        // landscape far more often than as a person.
        XCTAssertTrue(PhotoClassifier.categories(identifiers:["mountain_range"],hasFace:true).contains("人像"))
        // Nothing recognised means no category at all, not a junk bucket.
        XCTAssertTrue(PhotoClassifier.categories(identifiers:["quartz","abstraction"],hasFace:false).isEmpty)
        // Substring matching filed all of these wrongly: sky/skyscraper,
        // tree/street, room/mushroom, man/germany.
        XCTAssertFalse(PhotoClassifier.categories(identifiers:["skyscraper"],hasFace:false).contains("风光"))
        XCTAssertFalse(PhotoClassifier.categories(identifiers:["street"],hasFace:false).contains("植物"))
        XCTAssertFalse(PhotoClassifier.categories(identifiers:["mushroom"],hasFace:false).contains("室内"))
        XCTAssertFalse(PhotoClassifier.categories(identifiers:["germany"],hasFace:false).contains("人像"))
    }
    func testTagFilterAndCountsFollowTheScope() async throws {
        let base = try sandbox(); let photos = base.appendingPathComponent("photos")
        let child = photos.appendingPathComponent("child")
        try FileManager.default.createDirectory(at:child,withIntermediateDirectories:true)
        try fixture(photos.appendingPathComponent("top.jpg"))
        try fixture(child.appendingPathComponent("deep.jpg"))
        let repo = try PhotoRepository(url:base.appendingPathComponent("db.sqlite"))
        let root = try await repo.addRoot(photos); let access = try FolderAccess(root:root)
        try await PhotoIndexer(repository:repo).scan(root) { _ in }
        var query = PhotoQuery(); query.rootID = root.id
        let assets = try await repo.query(query).assets
        let top = try XCTUnwrap(assets.first { $0.name == "top.jpg" })
        let deep = try XCTUnwrap(assets.first { $0.name == "deep.jpg" })
        try await repo.setTags([top.id:["城市","夜景"],deep.id:["风光"]])
        query.directory = access.url.path; query.scope = .folder
        let folderCounts = try await repo.tagCounts(query)
        XCTAssertEqual(folderCounts,[TagCount(name:"城市",count:1),TagCount(name:"夜景",count:1)])
        query.scope = .subtree
        let subtreeCounts = try await repo.tagCounts(query)
        XCTAssertEqual(subtreeCounts.map(\.name).sorted(),["城市","夜景","风光"].sorted())
        query.tag = "风光"
        let filtered = try await repo.query(query)
        XCTAssertEqual(filtered.assets.map(\.name),["deep.jpg"])
        // Counts ignore the chosen category, or picking one would empty the list.
        let countsWhileFiltered = try await repo.tagCounts(query)
        XCTAssertEqual(countsWhileFiltered.count,3)
        // Classifying again replaces an answer instead of adding to it.
        try await repo.setTags([top.id:["室内"]])
        query.tag = "城市"
        let stale = try await repo.query(query)
        XCTAssertEqual(stale.total,0)
    }
    func testBehaviorManualKeywordsAndAutomaticCategoriesShareCountsButRemoveIndependently() async throws {
        let base = try sandbox(), repo = try PhotoRepository(url:base.appendingPathComponent("db.sqlite"))
        let root = try await repo.addRoot(base)
        for name in ["one","two"] { try fixture(base.appendingPathComponent(name + ".jpg")) }
        try await PhotoIndexer(repository:repo).scan(root) { _ in }
        let assets = try await repo.query(PhotoQuery()).assets
        let first = assets[0].id, second = assets[1].id
        let ids: Set<String> = [first,second]
        try await repo.setTags([first:["城市","夜景"]])
        try await repo.setManualKeyword(" 城市 ",ids:ids,present:true)
        try await repo.setManualKeyword("城市",ids:ids,present:true)
        try await repo.setManualKeyword("周末's 相册",ids:[second],present:true)
        let manual = try await repo.manualKeywordCounts(ids:ids)
        XCTAssertEqual(manual,[TagCount(name:"周末's 相册",count:1),TagCount(name:"城市",count:2)])
        let combined = try await repo.tagCounts(PhotoQuery())
        XCTAssertEqual(combined.first { $0.name == "城市" }?.count,2)
        // Both directions of overlap: manual after automatic, then automatic after manual.
        try await repo.setTags([first:["风光"],second:["城市"]])
        try await repo.setManualKeyword("城市",ids:[second],present:false)
        var query = PhotoQuery(); query.tag = "城市"
        let both = try await repo.matchingAssetIDs(query)
        XCTAssertEqual(both,ids)
        let remaining = try await repo.manualKeywordCounts(ids:[first])
        XCTAssertEqual(remaining,[TagCount(name:"城市",count:1)])
        try await repo.setTags([second:[]])
        let single = try await repo.matchingAssetIDs(query); XCTAssertEqual(single,[first])
        query.tag = "夜景"
        let old = try await repo.query(query); XCTAssertEqual(old.total,0)
        for value in ["   ","bad\u{0}name","a\nb"] {
            do { try await repo.setManualKeyword(value,ids:ids,present:true); XCTFail("Invalid keyword") } catch {}
        }
    }
    func testBehaviorKeywordBatchesRollbackOnStaleSelectionAndPreserveOtherAssignments() async throws {
        let base = try sandbox(), repo = try PhotoRepository(url:base.appendingPathComponent("db.sqlite"))
        let root = try await repo.addRoot(base)
        let assets = (0..<550).map { index in
            Asset(id:"a\(index)",rootID:root.id,identity:"i\(index)",path:"/photos/\(index).jpg",relativePath:"\(index).jpg",
                  size:1,modified:1,created:1,metadata:PhotoMetadata())
        }
        try await repo.ingest(assets,token:"sample")
        let ids = Set(assets.map(\.id))
        try await repo.setManualKeyword("selected",ids:ids,present:true)
        let counts = try await repo.manualKeywordCounts(ids:ids)
        XCTAssertEqual(counts,[TagCount(name:"selected",count:550)])
        try await repo.archiveTrashedAsset(id:assets[10].id)
        do { try await repo.setManualKeyword("selected",ids:ids,present:false); XCTFail("Stale selection") } catch {}
        let existing = try await repo.manualKeywordCounts(ids:ids)
        XCTAssertEqual(existing,[TagCount(name:"selected",count:549)])
        try await repo.setManualKeyword("selected",ids:[assets[0].id],present:false)
        let after = try await repo.manualKeywordCounts(ids:ids)
        XCTAssertEqual(after,[TagCount(name:"selected",count:548)])
    }
    func testMarkExportWritesSidecarsOnlyForMarkedPhotos() async throws {
        let base = try sandbox(); let photos = base.appendingPathComponent("photos")
        try FileManager.default.createDirectory(at:photos,withIntermediateDirectories:true)
        try fixture(photos.appendingPathComponent("rated.jpg"))
        try fixture(photos.appendingPathComponent("plain.jpg"))
        let repo = try PhotoRepository(url:base.appendingPathComponent("db.sqlite"))
        let root = try await repo.addRoot(photos)
        try await PhotoIndexer(repository:repo).scan(root) { _ in }
        var query = PhotoQuery(); query.rootID = root.id
        let assets = try await repo.query(query).assets
        let rated = try XCTUnwrap(assets.first { $0.name == "rated.jpg" })
        try await repo.mark(ids:[rated.id],rating:3,label:2)
        let marked = try await repo.query(query).assets
        let report = await PhotoMarkExport().export(marked)
        XCTAssertEqual(report.written,1)
        XCTAssertTrue(report.failures.isEmpty)
        // The sidecar replaces the extension, and an unmarked photo gets none.
        let sidecar = photos.appendingPathComponent("rated.xmp")
        XCTAssertTrue(FileManager.default.fileExists(atPath:sidecar.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath:photos.appendingPathComponent("plain.xmp").path))
        let text = try String(contentsOf:sidecar,encoding:.utf8)
        XCTAssertTrue(text.contains("<xmp:Rating>3</xmp:Rating>"))
        XCTAssertTrue(text.contains("<xmp:Label>Yellow</xmp:Label>"))
        XCTAssertFalse(text.contains("pixora:Flag"))
        // A reject travels as Lightroom writes it, not as the star count it kept.
        var rejected = rated; rejected.rating = 4; rejected.flag = -1
        let rejectedText = PhotoMarkExport.document(for:rejected)
        XCTAssertTrue(rejectedText.contains("<xmp:Rating>-1</xmp:Rating>"))
        XCTAssertTrue(rejectedText.contains("<pixora:Flag>reject</pixora:Flag>"))
    }
    func testVersionOneMigrationPreservesMarksAndAddsDirectoryQuery() async throws {
        let base = try sandbox(); let photos = base.appendingPathComponent("photos")
        try FileManager.default.createDirectory(at:photos,withIntermediateDirectories:true)
        try fixture(photos.appendingPathComponent("sample.jpg"))
        let database = base.appendingPathComponent("db.sqlite")
        let repo = try PhotoRepository(url:database); let root = try await repo.addRoot(photos)
        try await PhotoIndexer(repository:repo).scan(root) { _ in }
        let asset = try await repo.query(PhotoQuery()).assets[0]
        try await repo.mark(ids:[asset.id],rating:4,flag:1,label:2)
        var db: OpaquePointer?; XCTAssertEqual(sqlite3_open(database.path,&db),SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(db,"DROP INDEX asset_directory; ALTER TABLE assets DROP COLUMN parent_path; ALTER TABLE assets DROP COLUMN trashed; ALTER TABLE assets DROP COLUMN exposure; ALTER TABLE asset_tags DROP COLUMN source; PRAGMA user_version=1;",nil,nil,nil),SQLITE_OK)
        sqlite3_close(db)
        let upgraded = try PhotoRepository(url:database)
        var query = PhotoQuery(); query.rootID = root.id; query.directory = asset.url.deletingLastPathComponent().path
        let result = try await upgraded.query(query)
        XCTAssertEqual(result.total,1); XCTAssertEqual(result.assets[0].id,asset.id)
        XCTAssertEqual(result.assets[0].rating,4); XCTAssertEqual(result.assets[0].flag,1); XCTAssertEqual(result.assets[0].label,2)
        let reopened = try PhotoRepository(url:database)
        let again = try await reopened.query(query); XCTAssertEqual(again.assets[0].id,asset.id)
    }
    func testBehaviorIncrementalScanReusesUnchangedMetadataAndAllowsForcedRead() async throws {
        let base = try sandbox(), photos = base.appendingPathComponent("photos")
        try FileManager.default.createDirectory(at:photos,withIntermediateDirectories:true)
        try fixture(photos.appendingPathComponent("sample.jpg"))
        let repo = try PhotoRepository(url:base.appendingPathComponent("db.sqlite")), root = try await repo.addRoot(photos)
        let indexer = PhotoIndexer(repository:repo)
        try await indexer.scan(root) { _ in }
        let first = await indexer.lastReport; XCTAssertEqual(first.reused,0)
        try await indexer.scan(root) { _ in }
        let unchanged = await indexer.lastReport; XCTAssertEqual(unchanged.reused,1)
        try await indexer.scan(root,rereadMetadata:true) { _ in }
        let forced = await indexer.lastReport; XCTAssertEqual(forced.reused,0); XCTAssertEqual(forced.failed,0)
        try FileManager.default.setAttributes([.modificationDate:Date(timeIntervalSince1970:100)],ofItemAtPath:photos.appendingPathComponent("sample.jpg").path)
        try await indexer.scan(root) { _ in }
        let changed = await indexer.lastReport; XCTAssertEqual(changed.reused,0)
    }
    func testBehaviorScanReportsFailedPathsAndRetryDoesNotMarkUnrelatedPhotosMissing() async throws {
        let base = try sandbox(), photos = base.appendingPathComponent("photos")
        try FileManager.default.createDirectory(at:photos,withIntermediateDirectories:true)
        let good = photos.appendingPathComponent("good.jpg"), broken = photos.appendingPathComponent("broken.jpg")
        try fixture(good)
        let repo = try PhotoRepository(url:base.appendingPathComponent("db.sqlite")), root = try await repo.addRoot(photos)
        let indexer = PhotoIndexer(repository:repo); try await indexer.scan(root) { _ in }
        let old = try await repo.query(PhotoQuery()).assets[0]
        try await repo.mark(ids:[old.id],rating:5)
        try Data("damaged image".utf8).write(to:broken)
        try FileManager.default.moveItem(at:good,to:base.appendingPathComponent("outside.jpg"))
        try await indexer.scan(root) { _ in }
        let report = await indexer.lastReport; XCTAssertEqual(report.failed,1)
        XCTAssertEqual(report.issues.first.map { URL(fileURLWithPath:$0.path).resolvingSymlinksInPath() },broken.resolvingSymlinksInPath())
        XCTAssertFalse(report.issues.first?.reason.isEmpty ?? true)
        let protected = try await repo.asset(id:old.id); XCTAssertFalse(protected.missing)
        try fixture(broken)
        try await indexer.retry(report.issues,roots:[root]) { _ in }
        let retried = await indexer.lastReport; XCTAssertEqual(retried.failed,0); XCTAssertEqual(retried.resolvedIssueIDs.count,1)
        let afterRetry = try await repo.asset(id:old.id); XCTAssertFalse(afterRetry.missing); XCTAssertEqual(afterRetry.rating,5)
        try await indexer.scan(root) { _ in }
        let afterFullScan = try await repo.asset(id:old.id); XCTAssertTrue(afterFullScan.missing)
    }
    func testBehaviorCrossPageSelectionResolvesAllLiveMarksAndPrunesDeletedAndFilteredAssets() async throws {
        let base = try sandbox(), photos = base.appendingPathComponent("photos")
        try FileManager.default.createDirectory(at:photos,withIntermediateDirectories:true)
        let file = photos.appendingPathComponent("template.jpg"); try fixture(file)
        let repo = try PhotoRepository(url:base.appendingPathComponent("db.sqlite")), root = try await repo.addRoot(photos)
        let template = try PhotoIndexer.read(file,root:root)
        var records: [Asset] = []
        for index in 0..<650 {
            var asset = template; asset.id = UUID().uuidString; asset.identity = "generated-\(index)"
            asset.path = photos.appendingPathComponent("photo-\(index).jpg").path; records.append(asset)
        }
        try await repo.ingest(records,token:"synthetic")
        let ids = Set(records.map(\.id))
        try await repo.mark(ids:ids,rating:4,flag:1,label:2)
        let all = try await repo.matchingAssetIDs(PhotoQuery()); XCTAssertEqual(all,ids)
        try await repo.archiveTrashedAsset(id:records[501].id)
        let selected = try await repo.selectionAssets(ids:ids)
        XCTAssertEqual(selected.count,649); XCTAssertTrue(selected.allSatisfy { $0.rating == 4 && $0.flag == 1 && $0.label == 2 })
        var query = PhotoQuery(); query.minimumRating = 5
        let filtered = try await repo.selectionAssets(ids:ids,matching:query); XCTAssertTrue(filtered.isEmpty)
    }
    func testBehaviorModifiedClicksKeepOtherPagesAndPlainClicksReplaceFullSelection() {
        XCTAssertEqual(GridSelection.mergingPages(["page1","page2-a"],visibleIDs:["page2-a","page2-b"],visibleSelection:["page2-b"],extend:true),["page1","page2-b"])
        XCTAssertEqual(GridSelection.mergingPages(["page1","page2-a"],visibleIDs:["page2-a","page2-b"],visibleSelection:["page2-b"],extend:false),["page2-b"])
        XCTAssertEqual(GridSelection.mergingPages(["page1"],visibleIDs:["page2"],visibleSelection:["invalid"],extend:true),["page1"])
    }
    func testBehaviorCameraLensFormatAndInclusiveCaptureDatesCombineAcrossQuerySelectionAndCounts() async throws {
        let base = try sandbox(), photos = base.appendingPathComponent("photos")
        try FileManager.default.createDirectory(at:photos,withIntermediateDirectories:true)
        let file = photos.appendingPathComponent("template.jpg"); try fixture(file)
        let repo = try PhotoRepository(url:base.appendingPathComponent("db.sqlite")), root = try await repo.addRoot(photos)
        let template = try PhotoIndexer.read(file,root:root)
        var records: [Asset] = []
        for (index,name) in ["end.ARW","jpeg.jpg","nikon.NEF","april.arw","undated.arw","other-lens.arw"].enumerated() {
            var asset = template; asset.id = UUID().uuidString; asset.identity = "metadata-\(index)"
            asset.path = photos.appendingPathComponent(name).path
            asset.metadata.camera = index == 2 ? "Nikon Z8" : "Sony ILCE-7M4"
            asset.metadata.lens = index == 5 ? "Other lens" : "FE 35mm F1.8"
            asset.metadata.captureTime = index == 3 ? "2024:04:01 00:00:00" : index == 4 ? "" : "2024:03:31 23:59:59"
            records.append(asset)
        }
        try await repo.ingest(records,token:"metadata")
        try await repo.setTags([records[0].id:["landscape"],records[1].id:["landscape"]])
        var query = PhotoQuery(); query.camera = "SONY"; query.lens = "fe 35"; query.format = .raw
        query.captureDateFrom = "2024-03-01"; query.captureDateThrough = "2024-03-31"
        let page = try await repo.query(query); XCTAssertEqual(page.assets.map(\.id),[records[0].id])
        let ids = try await repo.matchingAssetIDs(query); XCTAssertEqual(ids,[records[0].id])
        let selected = try await repo.selectionAssets(ids:Set(records.map(\.id)),matching:query)
        XCTAssertEqual(selected.map(\.id),[records[0].id])
        let counts = try await repo.tagCounts(query); XCTAssertEqual(counts,[TagCount(name:"landscape",count:1)])
    }
    func testBehaviorCaptureDatesRejectInvalidCalendarDatesAndReversedRanges() {
        var query = PhotoQuery(); query.captureDateFrom = "2024-02-29"; query.captureDateThrough = "2024-03-01"
        XCTAssertTrue(query.validDateRange)
        query.captureDateFrom = "2023-02-29"; XCTAssertFalse(query.validDateRange)
        query.captureDateFrom = "2024-03-02"; XCTAssertFalse(query.validDateRange)
        query.captureDateFrom = "2024-2-01"; XCTAssertFalse(query.validDateRange)
        query.captureDateFrom = nil; XCTAssertTrue(query.validDateRange)
    }
    func testProvidedRAWEmbeddedPreviews() async throws {
        guard let directory = ProcessInfo.processInfo.environment["XPIX_RAW_DIR"] else { throw XCTSkip("Set XPIX_RAW_DIR to validate private Sony/Panasonic fixtures") }
        let base = try sandbox(); let repository = try PhotoRepository(url:base.appendingPathComponent("db.sqlite"))
        let root = try await repository.addRoot(URL(fileURLWithPath:directory))
        let indexer = PhotoIndexer(repository:repository); try await indexer.scan(root) { _ in }
        let assets = try await repository.query(PhotoQuery()).assets
        XCTAssertEqual(assets.count,2)
        let service = try ThumbnailService(directory:base.appendingPathComponent("cache"))
        for asset in assets {
            let start = Date(); let thumbnail = try await service.image(for:asset,pixels:512)
            let preview = try await service.image(for:asset,pixels:4096)
            XCTAssertGreaterThan(thumbnail.width,0); XCTAssertGreaterThan(preview.width,0)
            print("RAW \(asset.name): thumb=\(thumbnail.width)x\(thumbnail.height) preview=\(preview.width)x\(preview.height) total=\(Date().timeIntervalSince(start))s")
            if let output = ProcessInfo.processInfo.environment["XPIX_PREVIEW_OUTPUT"] {
                try FileManager.default.createDirectory(atPath:output,withIntermediateDirectories:true)
                let url = URL(fileURLWithPath:output).appendingPathComponent(asset.name + ".jpg")
                let dest = CGImageDestinationCreateWithURL(url as CFURL,UTType.jpeg.identifier as CFString,1,nil)!
                CGImageDestinationAddImage(dest,preview,nil); XCTAssertTrue(CGImageDestinationFinalize(dest))
            }
        }
    }
    private func solid(_ components: [CGFloat],space: CGColorSpace? = nil,size: Int = 40) throws -> CGImage {
        let space = space ?? CGColorSpace(name:CGColorSpace.sRGB)!
        let context = CGContext(data:nil,width:size,height:size,bitsPerComponent:8,bytesPerRow:0,space:space,bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(colorSpace:space,components:components + [1])!)
        context.fill(CGRect(x:0,y:0,width:size,height:size))
        return context.makeImage()!
    }
    func testPreviewStagesPutARAWsEmbeddedPreviewBetweenThumbnailAndFullDecode() throws {
        let root = FolderRoot(id:"root",path:"/photos",bookmark:Data())
        func asset(_ name: String) -> Asset { Asset(id:name,rootID:root.id,identity:name,path:"/photos/" + name,relativePath:name,size:1,modified:0,created:0,metadata:PhotoMetadata()) }
        XCTAssertEqual(ThumbnailService.previewStages(for:asset("a.ARW")),[512,ThumbnailService.embeddedPreviewLimit,4096])
        XCTAssertEqual(ThumbnailService.previewStages(for:asset("a.jpg")),[512,4096])
        // The middle stage must never be large enough to decode the RAW itself.
        XCTAssertLessThan(ThumbnailService.embeddedPreviewLimit,4096)
    }
    func testRAWPreviewTrimsOnlyFullyBlackEdgesWithinTwoPercent() throws {
        func frame(_ paint: (CGContext) -> Void) -> CGImage {
            let context = CGContext(data:nil,width:1000,height:600,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue)!
            context.setFillColor(gray:0.5,alpha:1); context.fill(CGRect(x:0,y:0,width:1000,height:600))
            context.setFillColor(gray:0,alpha:1); paint(context)
            return context.makeImage()!
        }
        // The decoder's band, right and bottom (CGContext's y runs up from the bottom),
        // plus a third of its width for the colour fringe beside it.
        let banded = ThumbnailService.trimBlackEdges(frame { $0.fill(CGRect(x:980,y:0,width:20,height:600)); $0.fill(CGRect(x:0,y:0,width:1000,height:10)) })
        XCTAssertEqual(banded.width,973); XCTAssertEqual(banded.height,586)
        // A black night sky is capped at 2% a side (plus fringe), not cropped away.
        let black = ThumbnailService.trimBlackEdges(frame { $0.fill(CGRect(x:0,y:0,width:1000,height:600)) })
        XCTAssertEqual(black.width,946); XCTAssertEqual(black.height,568)
        // Dark but not black, or black along only part of the edge, is picture.
        let dark = frame { $0.setFillColor(gray:0.04,alpha:1); $0.fill(CGRect(x:980,y:0,width:20,height:600)) }
        XCTAssertEqual(ThumbnailService.trimBlackEdges(dark).width,1000)
        let partial = frame { $0.fill(CGRect(x:0,y:0,width:20,height:300)) }
        XCTAssertEqual(ThumbnailService.trimBlackEdges(partial).width,1000)
    }
    func testBehaviorExposureFiltersUseOriginalPreviewsAndKeepFailuresUnanalyzed() async throws {
        let base = try sandbox(), photos = base.appendingPathComponent("photos")
        try FileManager.default.createDirectory(at:photos,withIntermediateDirectories:true)
        let repo = try PhotoRepository(url:base.appendingPathComponent("db.sqlite"))
        let root = try await repo.addRoot(photos)
        let cache = try ThumbnailService(directory:base.appendingPathComponent("cache"))
        for (name,level) in [("white",1.0),("grey",0.5),("black",0.0),("unreadable",0.5),("outside",0.5)] {
            let url = photos.appendingPathComponent(name + ".png")
            let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL,UTType.png.identifier as CFString,1,nil))
            CGImageDestinationAddImage(destination,try solid(Array(repeating:CGFloat(level),count:3)),nil)
            XCTAssertTrue(CGImageDestinationFinalize(destination))
        }
        try await PhotoIndexer(repository:repo).scan(root) { _ in }
        let all = try await repo.query(PhotoQuery()).assets
        let rated = Set(all.filter { $0.name != "outside.png" }.map(\.id))
        try await repo.mark(ids:rated,rating:5)
        try await repo.setTags(Dictionary(uniqueKeysWithValues:rated.map { ($0,["风光"]) }))
        try FileManager.default.removeItem(at:photos.appendingPathComponent("unreadable.png"))
        var query = PhotoQuery(); query.minimumRating = 5; query.exposure = .overexposed
        let report = try await ExposureAnalysis.run(matching:query,repository:repo,originals:cache)
        XCTAssertEqual(report.total,4); XCTAssertEqual(report.saved,3); XCTAssertEqual(report.failed,1)
        for (filter,name) in [(ExposureFilter.overexposed,"white"),(.underexposed,"black"),(.normal,"grey"),(.unanalyzed,"unreadable")] {
            query.exposure = filter
            let page = try await repo.query(query)
            XCTAssertEqual(page.assets.map(\.name),[name + ".png"])
            let ids = try await repo.matchingAssetIDs(query)
            let selection = try await repo.selectionAssets(ids:rated,matching:query)
            XCTAssertEqual(ids,Set(page.assets.map(\.id)))
            XCTAssertEqual(selection.map(\.id),page.assets.map(\.id))
            let counts = try await repo.tagCounts(query)
            XCTAssertEqual(counts,[TagCount(name:"风光",count:1)])
        }
        query.minimumRating = 0
        let unknown = try await repo.query(query)
        XCTAssertEqual(unknown.total,2)
        let retry = try await ExposureAnalysis.run(matching:query,repository:repo,originals:cache)
        XCTAssertEqual(retry.total,2); XCTAssertEqual(retry.saved,1)
    }
    func testBehaviorExposureThresholdCanMatchBothEndsAndInvalidatesOnSourceChange() async throws {
        let base = try sandbox(), repo = try PhotoRepository(url:base.appendingPathComponent("db.sqlite"))
        let root = try await repo.addRoot(base), url = base.appendingPathComponent("first.jpg")
        try fixture(url)
        var asset = try PhotoIndexer.read(url,root:root)
        try await repo.ingest([asset],token:"a")
        var histogram = try HistogramService.count(try solid([0.5,0.5,0.5]))
        histogram.luma[0] = 32; histogram.luma[255] = 32; histogram.luma[128] -= 64
        let reading = ExposureReading(histogram)
        let saved = try await repo.saveExposure([(asset,reading)])
        XCTAssertEqual(saved,1)
        var query = PhotoQuery()
        for filter in [ExposureFilter.overexposed,.underexposed,.normal,.unanalyzed] {
            query.exposure = filter
            let page = try await repo.query(query)
            XCTAssertEqual(page.total,filter == .normal || filter == .unanalyzed ? 0 : 1)
        }
        asset.path = base.appendingPathComponent("second.jpg").path
        try await repo.relocate(id:asset.id,to:asset)
        try await repo.ingest([asset],token:"b")
        let renamed = try await repo.query(query); XCTAssertEqual(renamed.total,0)
        let previous = asset
        asset.size += 1
        try await repo.ingest([asset],token:"c")
        let late = try await repo.saveExposure([(previous,reading)])
        XCTAssertEqual(late,0)
        let changed = try await repo.query(query); XCTAssertEqual(changed.total,1)
        _ = try await repo.saveExposure([(asset,reading)])
        asset.identity = "other-volume"
        try await repo.relocate(id:asset.id,to:asset)
        let relinked = try await repo.query(query); XCTAssertEqual(relinked.total,1)
    }
    func testBehaviorExposureCancellationCommitsCompletedBatchAndResumeDoesNotSkipRows() async throws {
        let base = try sandbox(), photos = base.appendingPathComponent("photos")
        try FileManager.default.createDirectory(at:photos,withIntermediateDirectories:true)
        let repo = try PhotoRepository(url:base.appendingPathComponent("db.sqlite"))
        let root = try await repo.addRoot(photos)
        for i in 0..<65 { try fixture(photos.appendingPathComponent("\(i).jpg")) }
        try await PhotoIndexer(repository:repo).scan(root) { _ in }
        let cache = try ThumbnailService(directory:base.appendingPathComponent("cache"))
        let first = try await Task {
            try await ExposureAnalysis.run(matching:PhotoQuery(),repository:repo,originals:cache) { _ in
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }.value
        XCTAssertGreaterThan(first.saved,0); XCTAssertLessThan(first.saved,65)
        let resumed = try await ExposureAnalysis.run(matching:PhotoQuery(),repository:repo,originals:cache)
        XCTAssertEqual(first.saved + resumed.saved,65)
        let empty = try await ExposureAnalysis.run(matching:PhotoQuery(),repository:repo,originals:cache)
        XCTAssertEqual(empty.total,0)
    }
    func testHistogramCountsChannelsLumaClippingAndPeak() throws {
        let grey = try HistogramService.count(try solid([0.5,0.5,0.5]))
        XCTAssertEqual(grey.counted,1600)
        XCTAssertEqual(grey.red.firstIndex(where: { $0 == 1600 }),128)
        XCTAssertEqual(grey.green[128],1600); XCTAssertEqual(grey.blue[128],1600); XCTAssertEqual(grey.luma[128],1600)
        XCTAssertEqual(grey.red.reduce(0,+),1600)
        XCTAssertEqual(grey.tonalShare.midtones,1,accuracy:0.001)
        // A mid-tone bin is interior, so it is the scale for the plot.
        XCTAssertEqual(grey.peak([.luma]),1600)

        // Rec. 709 luma: pure red sits near the bottom of the grey curve, not at 255.
        let red = try HistogramService.count(try solid([1,0,0]))
        XCTAssertEqual(red.red[255],1600); XCTAssertEqual(red.green[0],1600); XCTAssertEqual(red.blue[0],1600)
        XCTAssertEqual(red.luma[54],1600)
        XCTAssertEqual(red.tonalShare.shadows,1,accuracy:0.001)

        // Half black, half white: both ends clip, and with every interior bin empty
        // the plot falls back to the tallest bin overall instead of scaling by zero.
        let space = CGColorSpace(name:CGColorSpace.sRGB)!
        let context = CGContext(data:nil,width:40,height:40,bitsPerComponent:8,bytesPerRow:0,space:space,bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(colorSpace:space,components:[0,0,0,1])!); context.fill(CGRect(x:0,y:0,width:40,height:20))
        context.setFillColor(CGColor(colorSpace:space,components:[1,1,1,1])!); context.fill(CGRect(x:0,y:20,width:40,height:20))
        let split = try HistogramService.count(context.makeImage()!)
        XCTAssertEqual(split.shadowClipping,0.5,accuracy:0.001)
        XCTAssertEqual(split.highlightClipping,0.5,accuracy:0.001)
        XCTAssertEqual(split.peak([.luma]),800)

        // Wide-gamut originals are counted in display space, so out-of-gamut red
        // clips to the top bin instead of reporting values the screen cannot show.
        let wide = try HistogramService.count(try solid([1,0,0],space:CGColorSpace(name:CGColorSpace.displayP3)!))
        XCTAssertEqual(wide.red.firstIndex(of:wide.red.max()!),255)
        XCTAssertLessThan(wide.green.firstIndex(of:wide.green.max()!)!,40)
    }
    func testEditingHistogramBoundsConversionAndPreservesChannelCounts() throws {
        let space = CGColorSpace(name:CGColorSpace.sRGB)!
        let context = CGContext(data:nil,width:2560,height:1280,bitsPerComponent:8,bytesPerRow:0,
                                space:space,bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(colorSpace:space,components:[1,0,0,1])!)
        context.fill(CGRect(x:0,y:0,width:2560,height:1280))
        let histogram = try HistogramService.count(context.makeImage()!,maxDimension:640)
        XCTAssertEqual(histogram.counted,640 * 320)
        XCTAssertEqual(histogram.red[255],histogram.counted)
        XCTAssertEqual(histogram.green[0],histogram.counted)
        XCTAssertEqual(histogram.blue[0],histogram.counted)
        let small = try HistogramService.count(try solid([0.5,0.5,0.5]),maxDimension:640)
        XCTAssertEqual(small.counted,1600) // Small images are never enlarged.
    }
    func testHistogramServiceCachesPerAssetVersion() async throws {
        let counter = PreviewCallCounter()
        let service = HistogramService(provider:StubPreviewProvider(source:try solid([0.5,0.5,0.5]),counter:counter))
        var asset = Asset(id:"a",rootID:"r",identity:"i",path:"/tmp/a.jpg",relativePath:"a.jpg",size:10,modified:1,created:1,metadata:PhotoMetadata())
        let first = try await service.histogram(for:asset)
        let second = try await service.histogram(for:asset)
        XCTAssertEqual(first,second)
        let afterRepeat = await counter.calls
        XCTAssertEqual(afterRepeat,1)
        // Editing the file must not serve the old curve.
        asset.modified = 2
        _ = try await service.histogram(for:asset)
        let afterEdit = await counter.calls
        XCTAssertEqual(afterEdit,2)
    }
}

actor PreviewCallCounter {
    var calls = 0
    func bump() { calls += 1 }
}
struct StubPreviewProvider: PhotoPreviewProvider {
    let source: CGImage
    let counter: PreviewCallCounter
    func image(for asset: Asset,pixels: Int) async throws -> CGImage {
        await counter.bump(); return source
    }
}
private actor OrderLog {
    var names: [String] = []
    func add(_ name: String) { names.append(name) }
}
