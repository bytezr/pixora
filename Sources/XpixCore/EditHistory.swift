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
  private var lastParameterTarget: UUID?
  private var lastChange: Double = -.infinity
  public var canUndo: Bool { !undoStack.isEmpty }
  public var canRedo: Bool { !redoStack.isEmpty }
  public init() {}
  public mutating func reset(grade: ColorGrade,selectedMask: UUID?) {
    current = Snapshot(grade:grade,selectedMask:selectedMask)
    undoStack = []; redoStack = []; lastChange = -.infinity
  }
  public mutating func select(_ id: UUID?) { current.selectedMask = id }
  public mutating func record(grade: ColorGrade,selectedMask: UUID?,time: Double) {
    guard grade != current.grade else { select(selectedMask); return }
    let parameterOnly = Self.parameterOnly(from:current.grade,to:grade)
    let coalesce = parameterOnly && lastParameterTarget == selectedMask && time-lastChange < 0.5 && time >= lastChange
    if !coalesce {
      undoStack.append(current)
      if undoStack.count > 100 { undoStack.removeFirst() }
    }
    redoStack = []
    current = Snapshot(grade:grade,selectedMask:selectedMask)
    lastParameterTarget = selectedMask
    lastChange = parameterOnly ? time : -.infinity
  }
  public mutating func undo() -> Snapshot? {
    guard let previous = undoStack.popLast() else { return nil }
    redoStack.append(current); current = previous; lastChange = -.infinity
    return current
  }
  public mutating func redo() -> Snapshot? {
    guard let next = redoStack.popLast() else { return nil }
    undoStack.append(current); current = next; lastChange = -.infinity
    return current
  }
  private static func parameterOnly(from old: ColorGrade,to new: ColorGrade) -> Bool {
    guard old.geometryOnly == new.geometryOnly,old.distortion == new.distortion,old.masks.map(\.id) == new.masks.map(\.id) else { return false }
    return zip(old.masks,new.masks).allSatisfy { a,b in
      a.strokes == b.strokes && a.basePNG == b.basePNG && a.name == b.name && a.enabled == b.enabled && a.inverted == b.inverted
    }
  }
}
