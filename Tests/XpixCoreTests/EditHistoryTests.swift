import XCTest
@testable import XpixCore

final class EditHistoryTests: XCTestCase {
  func testBehaviorSeparateDragsAndDiscreteParametersNeverMerge() {
    var history = EditHistory(), grade = ColorGrade()
    history.beginInteraction()
    for value in [Float(0.1), 0.5, 1] {
      grade.exposure = value; history.record(grade:grade,selectedMask:nil)
    }
    history.endInteraction()
    history.beginInteraction()
    grade.exposure = 2; history.record(grade:grade,selectedMask:nil)
    history.endInteraction()
    grade.saturation = 20; history.record(grade:grade,selectedMask:nil)
    XCTAssertEqual(history.undo()?.grade.saturation,0)
    XCTAssertEqual(history.undo()?.grade.exposure,1)
    XCTAssertEqual(history.undo()?.grade.exposure,0)
    XCTAssertFalse(history.canUndo)
  }
  func testBehaviorCancelledAndNoOpInteractionsPreserveRedo() {
    var history = EditHistory(), grade = ColorGrade()
    grade.exposure = 1; history.record(grade:grade,selectedMask:nil)
    _ = history.undo()
    history.beginInteraction()
    grade.exposure = 3; history.record(grade:grade,selectedMask:nil)
    XCTAssertEqual(history.cancelInteraction()?.grade.exposure,0)
    XCTAssertTrue(history.canRedo)
    history.beginInteraction()
    history.record(grade:grade,selectedMask:nil)
    history.record(grade:ColorGrade(),selectedMask:nil)
    history.endInteraction()
    XCTAssertFalse(history.canUndo)
    XCTAssertEqual(history.redo()?.grade.exposure,1)
  }
  func testBehaviorInteractionRestoresSelectionAndGeometryInOneStep() {
    var grade = ColorGrade(), history = EditHistory()
    let mask = LocalMask(name:"蒙版")
    grade.masks = [mask]; history.reset(grade:grade,selectedMask:mask.id)
    history.beginInteraction()
    grade.angle = 5; history.record(grade:grade,selectedMask:nil)
    grade.angle = 15; history.record(grade:grade,selectedMask:nil)
    history.endInteraction()
    XCTAssertEqual(history.undo()?.selectedMask,mask.id)
    XCTAssertEqual(history.current.grade.angle,0)
    XCTAssertEqual(history.redo()?.grade.angle,15)
  }
  func testBehaviorUndoCommitsPendingInteractionAndResetDropsIt() {
    var grade = ColorGrade(), history = EditHistory()
    history.beginInteraction()
    grade.exposure = 2; history.record(grade:grade,selectedMask:nil)
    XCTAssertEqual(history.undo()?.grade.exposure,0)
    XCTAssertFalse(history.isInteracting)
    history.beginInteraction()
    history.reset(grade:grade,selectedMask:nil)
    XCTAssertFalse(history.isInteracting)
    XCTAssertFalse(history.canUndo)
    XCTAssertFalse(history.canRedo)
  }
  func testDeletedLastLayerCanBeRestoredAndRedoneWithItsAdjustmentsAndSelection() {
    let layer = LocalMask(name:"人物")
    var grade = ColorGrade(); grade.masks = [layer]; grade.masks[0].exposure = 1.2
    var history = EditHistory(); history.reset(grade:grade,selectedMask:layer.id)
    history.record(grade:ColorGrade(),selectedMask:nil)
    XCTAssertTrue(history.canUndo)
    XCTAssertEqual(history.undo(),EditHistory.Snapshot(grade:grade,selectedMask:layer.id))
    XCTAssertTrue(history.canRedo)
    XCTAssertEqual(history.redo()?.grade,ColorGrade())
    XCTAssertNil(history.current.selectedMask)
  }
  func testContinuousParameterChangesCoalesceAndNewEditsInvalidateRedo() {
    var grade = ColorGrade(),history = EditHistory()
    history.reset(grade:grade,selectedMask:nil)
    history.beginInteraction()
    grade.exposure = 0.1; history.record(grade:grade,selectedMask:nil)
    grade.exposure = 0.2; history.record(grade:grade,selectedMask:nil)
    history.endInteraction()
    XCTAssertEqual(history.undo()?.grade.exposure,0)
    XCTAssertFalse(history.canUndo)
    grade.exposure = 0.3; history.record(grade:grade,selectedMask:nil)
    XCTAssertFalse(history.canRedo)
    history.reset(grade:grade,selectedMask:nil)
    XCTAssertFalse(history.canUndo)
  }
  func testStructuralOperationsRemainSeparateAndUndoRestoresPreviouslySelectedLayer() {
    var grade = ColorGrade(),history = EditHistory()
    let first = LocalMask(name:"图层 1"),second = LocalMask(name:"图层 2")
    grade.masks = [first]; history.record(grade:grade,selectedMask:first.id)
    grade.masks.append(second); history.record(grade:grade,selectedMask:second.id)
    grade.masks[1].name = "主体"; history.record(grade:grade,selectedMask:second.id)
    XCTAssertEqual(history.undo()?.grade.masks[1].name,"图层 2")
    XCTAssertEqual(history.undo()?.selectedMask,first.id)
    XCTAssertEqual(history.undo()?.grade.masks.count,0)
    XCTAssertFalse(history.canUndo)
  }
}
