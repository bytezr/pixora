import XCTest
@testable import XpixCore

final class EditHistoryTests: XCTestCase {
  func testDeletedLastLayerCanBeRestoredAndRedoneWithItsAdjustmentsAndSelection() {
    let layer = LocalMask(name:"人物")
    var grade = ColorGrade(); grade.masks = [layer]; grade.masks[0].exposure = 1.2
    var history = EditHistory(); history.reset(grade:grade,selectedMask:layer.id)
    history.record(grade:ColorGrade(),selectedMask:nil,time:1)
    XCTAssertTrue(history.canUndo)
    XCTAssertEqual(history.undo(),EditHistory.Snapshot(grade:grade,selectedMask:layer.id))
    XCTAssertTrue(history.canRedo)
    XCTAssertEqual(history.redo()?.grade,ColorGrade())
    XCTAssertNil(history.current.selectedMask)
  }
  func testContinuousParameterChangesCoalesceAndNewEditsInvalidateRedo() {
    var grade = ColorGrade(),history = EditHistory()
    history.reset(grade:grade,selectedMask:nil)
    grade.exposure = 0.1; history.record(grade:grade,selectedMask:nil,time:1)
    grade.exposure = 0.2; history.record(grade:grade,selectedMask:nil,time:1.2)
    XCTAssertEqual(history.undo()?.grade.exposure,0)
    XCTAssertFalse(history.canUndo)
    grade.exposure = 0.3; history.record(grade:grade,selectedMask:nil,time:2)
    XCTAssertFalse(history.canRedo)
    history.reset(grade:grade,selectedMask:nil)
    XCTAssertFalse(history.canUndo)
  }
  func testStructuralOperationsRemainSeparateAndUndoRestoresPreviouslySelectedLayer() {
    var grade = ColorGrade(),history = EditHistory()
    let first = LocalMask(name:"图层 1"),second = LocalMask(name:"图层 2")
    grade.masks = [first]; history.record(grade:grade,selectedMask:first.id,time:1)
    grade.masks.append(second); history.record(grade:grade,selectedMask:second.id,time:1.1)
    grade.masks[1].name = "主体"; history.record(grade:grade,selectedMask:second.id,time:1.2)
    XCTAssertEqual(history.undo()?.grade.masks[1].name,"图层 2")
    XCTAssertEqual(history.undo()?.selectedMask,first.id)
    XCTAssertEqual(history.undo()?.grade.masks.count,0)
    XCTAssertFalse(history.canUndo)
  }
}
