import Foundation

/// Session history; snapshots share immutable PNG data through Swift value semantics.
public struct EditHistory: Sendable {
  public struct Snapshot: Equatable, Sendable {
    public var grade: ColorGrade
    public var selectedMask: UUID?
    public init(grade: ColorGrade,selectedMask: UUID?) { self.grade = grade; self.selectedMask = selectedMask }
  }
  public private(set) var current = Snapshot(grade:ColorGrade(),selectedMask:nil)
  private var undoStack: [Snapshot] = []
  private var redoStack: [Snapshot] = []
  private var interactionStart: Snapshot?
  public var isInteracting: Bool { interactionStart != nil }
  public var canUndo: Bool { !undoStack.isEmpty }
  public var canRedo: Bool { !redoStack.isEmpty }
  public init() {}
  public mutating func reset(grade: ColorGrade,selectedMask: UUID?) {
    current = Snapshot(grade:grade,selectedMask:selectedMask)
    undoStack = []; redoStack = []; interactionStart = nil
  }
  public mutating func select(_ id: UUID?) { current.selectedMask = id }
  /// Every discrete edit is a step. Continuous controls explicitly bracket updates
  /// with begin/end; elapsed time cannot distinguish a slow drag from two edits.
  public mutating func record(grade: ColorGrade,selectedMask: UUID?) {
    guard grade != current.grade else { select(selectedMask); return }
    if !isInteracting { pushUndo(current); redoStack = [] }
    current = Snapshot(grade:grade,selectedMask:selectedMask)
  }
  public mutating func beginInteraction() {
    endInteraction()
    interactionStart = current
  }
  public mutating func endInteraction() {
    guard let start = interactionStart else { return }
    interactionStart = nil
    guard start.grade != current.grade else { return }
    pushUndo(start); redoStack = []
  }
  /// Cancellation restores both the recipe and selection without destroying redo.
  @discardableResult public mutating func cancelInteraction() -> Snapshot? {
    guard let start = interactionStart else { return nil }
    interactionStart = nil; current = start
    return start
  }
  private mutating func pushUndo(_ snapshot: Snapshot) {
    undoStack.append(snapshot)
    if undoStack.count > 100 { undoStack.removeFirst() }
  }
  public mutating func undo() -> Snapshot? {
    endInteraction()
    guard let previous = undoStack.popLast() else { return nil }
    redoStack.append(current); current = previous
    return current
  }
  public mutating func redo() -> Snapshot? {
    endInteraction()
    guard let next = redoStack.popLast() else { return nil }
    pushUndo(current); current = next
    return current
  }
}
