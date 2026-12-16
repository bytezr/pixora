import XCTest
import Foundation
import ImageIO
import UniformTypeIdentifiers
import SQLite3
import PhotoLibrary
import XpixCore
@testable import PhotoWorkflow

final class LibraryMaintenanceTests: XCTestCase {
    private func fixture() async throws -> (URL,PhotoRepository,FolderRoot,Asset,EditSession) {
        let base = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("pixora-maintenance-\(UUID())")
        let library = base.appendingPathComponent("library"), photos = base.appendingPathComponent("photos")
        try FileManager.default.createDirectory(at:photos,withIntermediateDirectories:true)
        addTeardownBlock { try? FileManager.default.removeItem(at:base) }
        let url = photos.appendingPathComponent("photo.png")
        let context = CGContext(data:nil,width:16,height:12,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue)!
        let output = CGImageDestinationCreateWithURL(url as CFURL,UTType.png.identifier as CFString,1,nil)!
        CGImageDestinationAddImage(output,context.makeImage()!,nil); XCTAssertTrue(CGImageDestinationFinalize(output))
        let repository = try PhotoRepository(url:library.appendingPathComponent("library.sqlite"))
        let root = try await repository.addRoot(photos), asset = try PhotoIndexer.read(url,root:root)
        try await repository.ingest([asset],token:"initial")
        try await repository.mark(ids:[asset.id],rating:4,flag:1,label:2)
        try await repository.setTags([asset.id:["landscape"]])
        let edits = EditSession(directory:library.appendingPathComponent("Edits"))
        var grade = ColorGrade(); grade.exposure = 0.7
        try await edits.save(grade,asset:asset,revision:1)
        return (base,repository,root,asset,edits)
    }
    func testBehaviorBackupRestoresCommittedWALMarksEditsAndSettingsAndKeepsRollback() async throws {
        let (base,repository,_,asset,edits) = try await fixture()
        let library = base.appendingPathComponent("library"), backup = base.appendingPathComponent("saved.pixorabackup")
        let settings = Data("settings before".utf8), watermarks = Data("[]".utf8)
        try settings.write(to:library.appendingPathComponent("export.toml"))
        try watermarks.write(to:library.appendingPathComponent("watermarks.json"))
        let service = LibraryBackup(directory:library,repository:repository)
        try await service.create(at:backup)
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath:backup.path)),["library.sqlite","Edits","export.toml","watermarks.json","manifest.json"])
        let summary = try await service.inspect(backup); XCTAssertEqual(summary.fileCount,4)
        XCTAssertFalse(FileManager.default.fileExists(atPath:backup.appendingPathComponent("photos").path))
        try await repository.mark(ids:[asset.id],rating:1)
        var changed = ColorGrade(); changed.exposure = 1.8
        try await edits.save(changed,asset:asset,revision:2)
        try Data("settings after".utf8).write(to:library.appendingPathComponent("export.toml"))
        let rollback = try await service.restore(from:backup)
        let restored = try await repository.asset(id:asset.id); XCTAssertEqual(restored.rating,4)
        let restoredGrade = try await EditSession(directory:library.appendingPathComponent("Edits")).restore(restored)
        XCTAssertEqual(restoredGrade?.exposure,0.7)
        XCTAssertEqual(try Data(contentsOf:library.appendingPathComponent("export.toml")),settings)
        let previous = try PhotoRepository(url:rollback.appendingPathComponent("library.sqlite"))
        let previousAsset = try await previous.asset(id:asset.id); XCTAssertEqual(previousAsset.rating,1)
        XCTAssertTrue(FileManager.default.fileExists(atPath:asset.path))
    }
    func testBehaviorDamagedBackupNeverChangesLiveLibrary() async throws {
        let (base,repository,_,asset,_) = try await fixture()
        let library = base.appendingPathComponent("library"), backup = base.appendingPathComponent("saved.pixorabackup")
        let service = LibraryBackup(directory:library,repository:repository)
        try await service.create(at:backup)
        try Data("tampered".utf8).write(to:backup.appendingPathComponent("library.sqlite"))
        do { _ = try await service.restore(from:backup); XCTFail("Tampered backup must fail") } catch {}
        let untouched = try await repository.asset(id:asset.id); XCTAssertEqual(untouched.rating,4)
        XCTAssertFalse(FileManager.default.fileExists(atPath:library.appendingPathComponent("RestoreWork").path))
    }
    func testBehaviorStartupRecoveryRollsBackInterruptedRestore() async throws {
        let (base,repository,_,asset,_) = try await fixture()
        let library = base.appendingPathComponent("library")
        let rollback = library.appendingPathComponent("Backups/before-restore-\(UUID()).pixorabackup")
        try FileManager.default.createDirectory(at:rollback.deletingLastPathComponent(),withIntermediateDirectories:true)
        let service = LibraryBackup(directory:library,repository:repository)
        try await service.create(at:rollback)
        try await repository.mark(ids:[asset.id],rating:0)
        let work = library.appendingPathComponent("RestoreWork")
        try FileManager.default.createDirectory(at:work,withIntermediateDirectories:true)
        try Data(rollback.lastPathComponent.utf8).write(to:work.appendingPathComponent("rollback.txt"))
        try await service.recoverInterruptedRestore()
        let recovered = try await repository.asset(id:asset.id); XCTAssertEqual(recovered.rating,4)
        XCTAssertFalse(FileManager.default.fileExists(atPath:work.path))
        try await service.recoverInterruptedRestore()
    }
    private func modifyFixture(_ url: URL, sql: String) throws {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(url.path,&db,SQLITE_OPEN_READWRITE,nil) == SQLITE_OK,
              sqlite3_exec(db,sql,nil,nil,nil) == SQLITE_OK else {
            throw LibraryError.database("无法准备测试索引")
        }
    }
    func testBehaviorMismatchedBackupSchemaCannotReplaceLiveMarks() async throws {
        let (base,repository,_,asset,_) = try await fixture()
        let backup = base.appendingPathComponent("incomplete.sqlite")
        try await repository.backup(to:backup)
        try modifyFixture(backup,sql:"ALTER TABLE asset_tags DROP COLUMN source;")
        try await repository.mark(ids:[asset.id],rating:1)
        XCTAssertThrowsError(try PhotoRepository.validateBackup(backup))
        do {
            try await repository.restore(from:backup)
            XCTFail("Incomplete schema must be rejected before the copy")
        } catch LibraryError.database {}
        let live = try await repository.asset(id:asset.id)
        XCTAssertEqual(live.rating,1)
    }
    func testBehaviorNewerIndexVersionIsRejectedOnOpenAndRestore() async throws {
        let (base,repository,_,_,_) = try await fixture()
        let backup = base.appendingPathComponent("newer.sqlite")
        try await repository.backup(to:backup)
        try modifyFixture(backup,sql:"PRAGMA user_version=999;")
        XCTAssertThrowsError(try PhotoRepository(url:backup))
        XCTAssertThrowsError(try PhotoRepository.validateBackup(backup))
    }
    func testBehaviorFailedMultiVersionUpgradeRollsBackEarlierSteps() async throws {
        let (base,repository,_,asset,_) = try await fixture()
        let legacy = base.appendingPathComponent("partial.sqlite")
        try await repository.backup(to:legacy)
        // A leftover source column makes the final v4 ALTER fail after adding v3's trashed column.
        try modifyFixture(legacy,sql:"ALTER TABLE assets DROP COLUMN trashed; ALTER TABLE assets DROP COLUMN exposure; PRAGMA user_version=2;")
        XCTAssertThrowsError(try PhotoRepository(url:legacy))
        try modifyFixture(legacy,sql:"ALTER TABLE asset_tags DROP COLUMN source;")
        // An intact v2 baseline can now be validated and upgraded from scratch.
        try PhotoRepository.validateBackup(legacy)
        let upgraded = try PhotoRepository(url:legacy)
        let restored = try await upgraded.asset(id:asset.id)
        XCTAssertEqual(restored.rating,4)
    }
    func testBehaviorVersionTwoDatabaseRestoreMigratesWithoutLosingMarks() async throws {
        let (base,repository,_,asset,_) = try await fixture()
        let legacy = base.appendingPathComponent("legacy.sqlite")
        try await repository.backup(to:legacy)
        try modifyFixture(legacy,sql:"ALTER TABLE assets DROP COLUMN trashed; ALTER TABLE assets DROP COLUMN exposure; ALTER TABLE asset_tags DROP COLUMN source; PRAGMA user_version=2;")
        try await repository.mark(ids:[asset.id],rating:1)
        try await repository.restore(from:legacy)
        let restored = try await repository.asset(id:asset.id); XCTAssertEqual(restored.rating,4)
        try await repository.archiveTrashedAsset(id:asset.id)
        let hidden = try await repository.query(PhotoQuery()); XCTAssertEqual(hidden.total,0)
    }
    func testBehaviorVersionThreeUpgradeAndBackupKeepTagSourcesExposureAndMarks() async throws {
        let (base,repository,_,asset,_) = try await fixture()
        let legacy = base.appendingPathComponent("legacy.sqlite")
        try await repository.backup(to:legacy)
        try modifyFixture(legacy,sql:"ALTER TABLE assets DROP COLUMN exposure; ALTER TABLE asset_tags DROP COLUMN source; PRAGMA user_version=3;")
        try await repository.restore(from:legacy)
        var query = PhotoQuery(); query.exposure = .unanalyzed; query.tag = "landscape"
        let original = try await repository.query(query)
        XCTAssertEqual(original.assets.first?.id,asset.id)
        XCTAssertEqual(original.assets.first?.rating,4); XCTAssertEqual(original.assets.first?.flag,1); XCTAssertEqual(original.assets.first?.label,2)
        let manual = try await repository.manualKeywordCounts(ids:[asset.id]); XCTAssertTrue(manual.isEmpty)
        try await repository.setManualKeyword("landscape",ids:[asset.id],present:true)
        let thumbnails = try ThumbnailService(directory:base.appendingPathComponent("cache"))
        let report = try await ExposureAnalysis.run(matching:query,repository:repository,originals:thumbnails)
        XCTAssertEqual(report.saved,1)
        let current = base.appendingPathComponent("new.sqlite")
        try await repository.backup(to:current)
        try await repository.setManualKeyword("landscape",ids:[asset.id],present:false)
        try await repository.restore(from:current)
        try await repository.setTags([asset.id:[]])
        query.exposure = .underexposed
        let restored = try await repository.query(query)
        XCTAssertEqual(restored.assets.first?.id,asset.id)
        XCTAssertEqual(restored.assets.first?.rating,4)
    }
    private func moved(_ base: URL,_ repository: PhotoRepository,_ root: FolderRoot,_ asset: Asset) async throws -> (FolderRoot,URL) {
        let folder = base.appendingPathComponent("relocated")
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        let target = folder.appendingPathComponent(asset.name)
        // Copy then remove deliberately changes filesystem identity, like a cross-volume move.
        try FileManager.default.copyItem(at:asset.url,to:target)
        try FileManager.default.removeItem(at:asset.url)
        let destinationRoot = try await repository.addRoot(folder)
        try await PhotoIndexer(repository:repository).scan(root) { _ in }
        try await PhotoIndexer(repository:repository).scan(destinationRoot) { _ in }
        return (destinationRoot,target)
    }
    func testBehaviorRelinkMergesUnmarkedDiscoveryAndRetainsOldIDMarksTagsAndEdits() async throws {
        let (base,repository,root,asset,edits) = try await fixture()
        let (destinationRoot,target) = try await moved(base,repository,root,asset)
        let service = LibraryRelinkService(repository:repository,edits:edits)
        let restored = try await service.reconnect(id:asset.id,to:target,root:destinationRoot)
        XCTAssertEqual(restored.id,asset.id); XCTAssertEqual(restored.url.resolvingSymlinksInPath(),target.resolvingSymlinksInPath())
        XCTAssertEqual(restored.rating,4); XCTAssertEqual(restored.flag,1); XCTAssertFalse(restored.missing)
        let page = try await repository.query(PhotoQuery()); XCTAssertEqual(page.total,1)
        let counts = try await repository.tagCounts(PhotoQuery()); XCTAssertEqual(counts,[TagCount(name:"landscape",count:1)])
        let grade = try await edits.restore(restored); XCTAssertEqual(grade?.exposure,0.7)
    }
    func testBehaviorRelinkNeverDiscardsTargetMarksOrEdits() async throws {
        let (base,repository,root,asset,edits) = try await fixture()
        let (destinationRoot,target) = try await moved(base,repository,root,asset)
        let discoveredValue = try await repository.asset(identity:PhotoIndexer.read(target,root:destinationRoot).identity)
        let discovered = try XCTUnwrap(discoveredValue)
        let service = LibraryRelinkService(repository:repository,edits:edits)
        try await repository.mark(ids:[discovered.id],rating:2)
        do { _ = try await service.reconnect(id:asset.id,to:target,root:destinationRoot); XCTFail("Must preserve target markings") } catch {}
        let old = try await repository.asset(id:asset.id); XCTAssertTrue(old.missing); XCTAssertEqual(old.rating,4)
        try await repository.mark(ids:[discovered.id],rating:0)
        var grade = ColorGrade(); grade.exposure = 1.2
        try await edits.save(grade,asset:discovered,revision:1)
        do { _ = try await service.reconnect(id:asset.id,to:target,root:destinationRoot); XCTFail("Must preserve target edits") } catch {}
        let stillThere = try await repository.asset(id:discovered.id); XCTAssertEqual(stillThere.url.resolvingSymlinksInPath(),target.resolvingSymlinksInPath())
    }
    func testBehaviorAvailabilityQueryShowsMissingAndAvailableSeparately() async throws {
        let (base,repository,root,asset,_) = try await fixture()
        let (destinationRoot,target) = try await moved(base,repository,root,asset)
        var query = PhotoQuery(); query.availability = .missing
        let missing = try await repository.query(query); XCTAssertEqual(missing.assets.map(\.id),[asset.id])
        query.availability = .available
        let available = try await repository.query(query); XCTAssertEqual(available.assets.map { $0.url.resolvingSymlinksInPath() },[target.resolvingSymlinksInPath()])
        XCTAssertEqual(available.assets.first?.rootID,destinationRoot.id)
    }
}
