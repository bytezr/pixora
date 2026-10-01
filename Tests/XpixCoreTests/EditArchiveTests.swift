import Foundation
import XCTest
@testable import XpixCore

extension CoreTests {
  func testEditArchiveRestoresMasksAndRejectsChangedSources() async throws {
    let folder = try temporary(), id = UUID().uuidString
    let store = EditArchive(directory:folder)
    let missing = try await store.load(id:id,modified:1,size:42)
    XCTAssertNil(missing)
    var grade = ColorGrade()
    grade.masks = [LocalMask(name:"人物")]; grade.masks[0].exposure = 0.8
    try await store.save(grade,id:id,modified:1,size:42,revision:1)
    let reopened = EditArchive(directory:folder)
    let restored = try await reopened.load(id:id,modified:1,size:42)
    XCTAssertEqual(restored,grade)
    do { _ = try await reopened.load(id:id,modified:2,size:42); XCTFail("Must reject stale source") } catch {}
    let preserved = try await reopened.load(id:id,modified:1,size:42)
    XCTAssertEqual(preserved,grade)
  }
  func testEditArchiveIgnoresOutOfOrderSaves() async throws {
    let store = EditArchive(directory:try temporary()), id = UUID().uuidString
    var newer = ColorGrade(); newer.exposure = 1
    try await store.save(newer,id:id,modified:1,size:42,revision:2)
    try await store.save(ColorGrade(),id:id,modified:1,size:42,revision:1)
    let restored = try await store.load(id:id,modified:1,size:42)
    XCTAssertEqual(restored,newer)
  }
  func testEditArchiveReportsCorruptAndFutureDocumentsWithoutChangingThem() async throws {
    let folder = try temporary(), id = UUID().uuidString, file = folder.appendingPathComponent(UUID(uuidString:id)!.uuidString + ".json")
    let store = EditArchive(directory:folder)
    for content in ["invalid JSON", "{\"version\":2,\"modified\":1,\"size\":42,\"grade\":{}}"] {
      let data = Data(content.utf8)
      try data.write(to:file)
      do { _ = try await store.load(id:id,modified:1,size:42); XCTFail("Must reject invalid document") } catch {}
      XCTAssertEqual(try Data(contentsOf:file),data)
    }
  }
}
