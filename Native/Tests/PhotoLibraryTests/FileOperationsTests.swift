import XCTest
import Foundation
import ImageIO
import UniformTypeIdentifiers
@testable import PhotoLibrary

final class FileOperationsTests: XCTestCase {
    private func fixture() async throws -> (URL, PhotoRepository, FolderRoot, Asset) {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("pixora-files-\(UUID())")
        let photos = base.appendingPathComponent("photos")
        try FileManager.default.createDirectory(at:photos,withIntermediateDirectories:true)
        addTeardownBlock { try? FileManager.default.removeItem(at:base) }
        let url = photos.appendingPathComponent("sample.jpg")
        let context = CGContext(data:nil,width:8,height:8,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue)!
        let output = CGImageDestinationCreateWithURL(url as CFURL,UTType.jpeg.identifier as CFString,1,nil)!
        CGImageDestinationAddImage(output,context.makeImage()!,nil)
        XCTAssertTrue(CGImageDestinationFinalize(output))
        let repository = try PhotoRepository(url:base.appendingPathComponent("library.sqlite"))
        let root = try await repository.addRoot(photos)
        let asset = try PhotoIndexer.read(url,root:root)
        try await repository.ingest([asset],token:"test")
        try await repository.mark(ids:[asset.id],rating:4,flag:1,label:3)
        try await repository.setTags([asset.id:["landscape"]])
        return (base,repository,root,asset)
    }
    private func xmp(_ asset: Asset) throws -> URL {
        let url = asset.url.deletingPathExtension().appendingPathExtension("xmp")
        try Data("<xmp>preserve all bytes</xmp>".utf8).write(to:url)
        return url
    }
    private func copy(_ asset: Asset, to url: URL, repository: PhotoRepository, root: FolderRoot) async throws -> Asset {
        try FileManager.default.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
        try FileManager.default.copyItem(at:asset.url,to:url)
        let copied = try PhotoIndexer.read(url,root:root)
        try await repository.ingest([copied],token:"copy")
        return copied
    }
    func testRenameMovesSidecarAndPreservesIdentityAndMarks() async throws {
        let (_,repository,root,asset) = try await fixture()
        let sidecar = try xmp(asset), bytes = try Data(contentsOf:sidecar)
        let target = asset.url.deletingLastPathComponent().appendingPathComponent("renamed.jpg")
        try await PhotoFileOperations(repository:repository).move(asset,to:target,root:root)
        XCTAssertFalse(FileManager.default.fileExists(atPath:sidecar.path))
        XCTAssertEqual(try Data(contentsOf:target.deletingPathExtension().appendingPathExtension("xmp")),bytes)
        let moved = try await repository.asset(id:asset.id)
        XCTAssertEqual(moved.path,target.path); XCTAssertEqual(moved.rating,4)
        XCTAssertEqual(moved.flag,1); XCTAssertEqual(moved.label,3)
        let counts = try await repository.tagCounts(PhotoQuery())
        XCTAssertEqual(counts,[TagCount(name:"landscape",count:1)])
    }
    func testMoveToAnotherRootCarriesUppercaseSidecar() async throws {
        let (base,repository,_,asset) = try await fixture()
        let source = asset.url.deletingPathExtension().appendingPathExtension("XMP")
        let bytes = Data("external metadata".utf8); try bytes.write(to:source)
        let folder = base.appendingPathComponent("target")
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        let root = try await repository.addRoot(folder), target = folder.appendingPathComponent("moved.jpg")
        try await PhotoFileOperations(repository:repository).move(asset,to:target,root:root)
        let moved = try await repository.asset(id:asset.id)
        XCTAssertEqual(moved.rootID,root.id); XCTAssertEqual(moved.rating,4)
        XCTAssertEqual(try Data(contentsOf:folder.appendingPathComponent("moved.xmp")),bytes)
    }
    func testSidecarConflictLeavesBothFilesAndIndexUntouched() async throws {
        let (_,repository,root,asset) = try await fixture()
        let sidecar = try xmp(asset), bytes = try Data(contentsOf:sidecar)
        let target = asset.url.deletingLastPathComponent().appendingPathComponent("renamed.jpg")
        let conflict = target.deletingPathExtension().appendingPathExtension("XMP")
        let other = Data("other photo".utf8); try other.write(to:conflict)
        do { try await PhotoFileOperations(repository:repository).move(asset,to:target,root:root); XCTFail("Must reject conflict") } catch {}
        XCTAssertTrue(FileManager.default.fileExists(atPath:asset.path))
        XCTAssertEqual(try Data(contentsOf:sidecar),bytes); XCTAssertEqual(try Data(contentsOf:conflict),other)
        let unchanged = try await repository.asset(id:asset.id); XCTAssertEqual(unchanged.path,asset.path)
    }
    func testUnrelatedSameStemDocumentDoesNotBlockSidecarMove() async throws {
        let (_,repository,root,asset) = try await fixture()
        _ = try xmp(asset)
        let target = asset.url.deletingLastPathComponent().appendingPathComponent("renamed.jpg")
        let document = target.deletingPathExtension().appendingPathExtension("txt")
        let bytes = Data("notes".utf8); try bytes.write(to:document)
        try await PhotoFileOperations(repository:repository).move(asset,to:target,root:root)
        XCTAssertEqual(try Data(contentsOf:document),bytes)
        XCTAssertTrue(FileManager.default.fileExists(atPath:target.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath:target.deletingPathExtension().appendingPathExtension("xmp").path))
    }
    func testSharedSidecarRejectsMoveAndTrash() async throws {
        let (_,repository,root,asset) = try await fixture()
        let sidecar = try xmp(asset)
        let raw = asset.url.deletingPathExtension().appendingPathExtension("dng")
        try Data("raw placeholder".utf8).write(to:raw)
        let operations = PhotoFileOperations(repository:repository,trashItem:{ _ in XCTFail("Must not trash shared files"); throw LibraryError.inaccessible("unexpected") })
        do { try await operations.move(asset,to:asset.url.deletingLastPathComponent().appendingPathComponent("renamed.jpg"),root:root); XCTFail("Must reject shared XMP") } catch {}
        do { try await operations.trash(asset); XCTFail("Must reject shared XMP") } catch {}
        XCTAssertTrue(FileManager.default.fileExists(atPath:asset.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath:sidecar.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath:raw.path))
    }
    func testIndexFailureRollsBackOriginalAndSidecar() async throws {
        let (_,repository,root,asset) = try await fixture()
        let sidecar = try xmp(asset)
        try await repository.removeAssets(ids:[asset.id])
        let target = asset.url.deletingLastPathComponent().appendingPathComponent("renamed.jpg")
        do { try await PhotoFileOperations(repository:repository).move(asset,to:target,root:root); XCTFail("Must fail for deleted index row") } catch {}
        XCTAssertTrue(FileManager.default.fileExists(atPath:asset.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath:sidecar.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath:target.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath:target.deletingPathExtension().appendingPathExtension("xmp").path))
    }
    func testTrashMovesPairAndRemovesIndexOnlyAfterSuccess() async throws {
        let (base,repository,_,asset) = try await fixture()
        let sidecar = try xmp(asset), trash = base.appendingPathComponent("trash")
        try FileManager.default.createDirectory(at:trash,withIntermediateDirectories:true)
        let operations = PhotoFileOperations(repository:repository,trashItem:{ source in
            let target = trash.appendingPathComponent(source.lastPathComponent)
            try FileManager.default.moveItem(at:source,to:target); return target
        })
        try await operations.trash(asset)
        XCTAssertFalse(FileManager.default.fileExists(atPath:asset.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath:sidecar.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath:trash.appendingPathComponent("sample.xmp").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath:trash.appendingPathComponent("sample.jpg").path))
        let page = try await repository.query(PhotoQuery()); XCTAssertEqual(page.total,0)
    }
    func testTrashFailureRestoresSidecarAndRetainsMarks() async throws {
        let (base,repository,_,asset) = try await fixture()
        let sidecar = try xmp(asset), bytes = try Data(contentsOf:sidecar)
        let trash = base.appendingPathComponent("trash")
        try FileManager.default.createDirectory(at:trash,withIntermediateDirectories:true)
        let operations = PhotoFileOperations(repository:repository,trashItem:{ source in
            if source.pathExtension == "jpg" { throw LibraryError.inaccessible("simulated failure") }
            let target = trash.appendingPathComponent(source.lastPathComponent)
            try FileManager.default.moveItem(at:source,to:target); return target
        })
        do { try await operations.trash(asset); XCTFail("Must fail") } catch {}
        XCTAssertTrue(FileManager.default.fileExists(atPath:asset.path))
        XCTAssertEqual(try Data(contentsOf:sidecar),bytes)
        let retained = try await repository.asset(id:asset.id); XCTAssertEqual(retained.rating,4)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath:trash.path),[])
    }
    func testBehaviorRestoreFromTrashRecoversStableIDMarksAndCategoriesAfterReopen() async throws {
        let (base,repository,root,asset) = try await fixture()
        let trash = base.appendingPathComponent("trash")
        try FileManager.default.createDirectory(at:trash,withIntermediateDirectories:true)
        let operations = PhotoFileOperations(repository:repository,trashItem:{ source in
            let target = trash.appendingPathComponent(source.lastPathComponent)
            try FileManager.default.moveItem(at:source,to:target); return target
        })
        try await operations.trash(asset)
        try await PhotoIndexer(repository:repository).scan(root) { _ in }
        let hidden = try await repository.query(PhotoQuery()); XCTAssertEqual(hidden.total,0)
        do { _ = try await repository.asset(id:asset.id); XCTFail("Trashed asset must not be inspectable") } catch {}
        try FileManager.default.moveItem(at:trash.appendingPathComponent(asset.name),to:asset.url)
        let reopened = try PhotoRepository(url:base.appendingPathComponent("library.sqlite"))
        try await PhotoIndexer(repository:reopened).scan(root) { _ in }
        let restored = try await reopened.asset(id:asset.id)
        XCTAssertEqual(restored.id,asset.id); XCTAssertEqual(restored.rating,4)
        XCTAssertEqual(restored.flag,1); XCTAssertEqual(restored.label,3); XCTAssertFalse(restored.missing)
        let counts = try await reopened.tagCounts(PhotoQuery())
        XCTAssertEqual(counts,[TagCount(name:"landscape",count:1)])
    }
    func testBehaviorReplacementAtOldPathDoesNotInheritTrashedMarks() async throws {
        let (base,repository,root,asset) = try await fixture()
        try FileManager.default.moveItem(at:asset.url,to:base.appendingPathComponent("old.jpg"))
        try await repository.archiveTrashedAsset(id:asset.id)
        try FileManager.default.copyItem(at:base.appendingPathComponent("old.jpg"),to:asset.url)
        try await PhotoIndexer(repository:repository).scan(root) { _ in }
        let replacement = try await repository.query(PhotoQuery()).assets[0]
        XCTAssertNotEqual(replacement.id,asset.id); XCTAssertEqual(replacement.rating,0)
        let counts = try await repository.tagCounts(PhotoQuery()); XCTAssertTrue(counts.isEmpty)
    }
    func testBehaviorStaleIndexCannotMoveOrTrashReplacementFile() async throws {
        let (base,repository,root,asset) = try await fixture()
        let sidecar = try xmp(asset)
        let original = base.appendingPathComponent("original.jpg")
        try FileManager.default.moveItem(at:asset.url,to:original)
        try FileManager.default.copyItem(at:original,to:asset.url)
        let operations = PhotoFileOperations(repository:repository,trashItem:{ _ in XCTFail("Must not trash replacement"); throw LibraryError.inaccessible("unexpected") })
        do { try await operations.move(asset,to:asset.url.deletingLastPathComponent().appendingPathComponent("renamed.jpg"),root:root); XCTFail("Must reject replacement") } catch {}
        do { try await operations.trash(asset); XCTFail("Must reject replacement") } catch {}
        XCTAssertTrue(FileManager.default.fileExists(atPath:asset.path)); XCTAssertTrue(FileManager.default.fileExists(atPath:sidecar.path))
        let retained = try await repository.asset(id:asset.id); XCTAssertEqual(retained.rating,4)
    }
    func testBehaviorBatchMoveContinuesAfterConflictWithoutOverwritingOtherFiles() async throws {
        let (base,repository,root,asset) = try await fixture()
        let good = try await copy(asset,to:asset.url.deletingLastPathComponent().appendingPathComponent("good.jpg"),repository:repository,root:root)
        let companion = try xmp(good)
        let target = base.appendingPathComponent("target")
        try FileManager.default.createDirectory(at:target,withIntermediateDirectories:true)
        let targetRoot = try await repository.addRoot(target)
        let conflict = target.appendingPathComponent(asset.name), existing = Data("existing photo".utf8)
        try existing.write(to:conflict)
        let report = await PhotoFileOperations(repository:repository).moveBatch([asset,good],to:target,root:targetRoot)
        XCTAssertEqual(report.succeededIDs,[good.id]); XCTAssertEqual(report.failures.count,1); XCTAssertFalse(report.cancelled)
        XCTAssertEqual(try Data(contentsOf:conflict),existing)
        XCTAssertTrue(FileManager.default.fileExists(atPath:asset.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath:companion.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath:target.appendingPathComponent("good.xmp").path))
    }
    func testBehaviorBatchMoveRejectsAllCollidingNamesBeforeMovingEitherPhoto() async throws {
        let (base,repository,root,asset) = try await fixture()
        let other = try await copy(asset,to:asset.url.deletingLastPathComponent().appendingPathComponent("nested/sample.jpg"),repository:repository,root:root)
        let target = base.appendingPathComponent("target")
        try FileManager.default.createDirectory(at:target,withIntermediateDirectories:true)
        let targetRoot = try await repository.addRoot(target)
        let report = await PhotoFileOperations(repository:repository).moveBatch([asset,other],to:target,root:targetRoot)
        XCTAssertTrue(report.succeededIDs.isEmpty); XCTAssertEqual(report.failures.count,2)
        XCTAssertTrue(FileManager.default.fileExists(atPath:asset.path)); XCTAssertTrue(FileManager.default.fileExists(atPath:other.path))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath:target.path).isEmpty)
    }
    func testBehaviorBatchCancellationKeepsCompletedMoveAndLeavesRemainingPhotoUntouched() async throws {
        let (base,repository,root,asset) = try await fixture()
        let other = try await copy(asset,to:asset.url.deletingLastPathComponent().appendingPathComponent("other.jpg"),repository:repository,root:root)
        let target = base.appendingPathComponent("target")
        try FileManager.default.createDirectory(at:target,withIntermediateDirectories:true)
        let targetRoot = try await repository.addRoot(target), operations = PhotoFileOperations(repository:repository)
        let task = Task {
            await operations.moveBatch([asset,other],to:target,root:targetRoot) { done,_ in
                if done == 1 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        let report = await task.value
        XCTAssertTrue(report.cancelled); XCTAssertEqual(report.succeededIDs,[asset.id])
        XCTAssertTrue(FileManager.default.fileExists(atPath:target.appendingPathComponent(asset.name).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath:other.path))
        let completed = try await repository.asset(id:asset.id); XCTAssertEqual(completed.rating,4)
    }
    func testBehaviorBatchTrashFailureKeepsFailedPhotoAndContinuesToNextPhoto() async throws {
        let (base,repository,root,asset) = try await fixture()
        let other = try await copy(asset,to:asset.url.deletingLastPathComponent().appendingPathComponent("other.jpg"),repository:repository,root:root)
        let trash = base.appendingPathComponent("trash")
        try FileManager.default.createDirectory(at:trash,withIntermediateDirectories:true)
        let operations = PhotoFileOperations(repository:repository,trashItem:{ source in
            if source.lastPathComponent == "sample.jpg" { throw LibraryError.inaccessible("simulated permission failure") }
            let target = trash.appendingPathComponent(source.lastPathComponent)
            try FileManager.default.moveItem(at:source,to:target); return target
        })
        let report = await operations.trashBatch([asset,other])
        XCTAssertEqual(report.succeededIDs,[other.id]); XCTAssertEqual(report.failures.count,1)
        let left = try await repository.query(PhotoQuery()); XCTAssertEqual(left.assets.map(\.id),[asset.id])
        XCTAssertTrue(FileManager.default.fileExists(atPath:asset.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath:trash.appendingPathComponent(other.name).path))
    }
}
