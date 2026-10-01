import AppKit
import Observation
import SwiftUI

@MainActor @Observable final class EditHistoryActions {
    var canUndo = false
    var canRedo = false
    @ObservationIgnored var undoAction: (() -> Void)?
    @ObservationIgnored var redoAction: (() -> Void)?
    func undo() { undoAction?() }
    func redo() { redoAction?() }
}
private struct EditHistoryFocusKey: FocusedValueKey { typealias Value = EditHistoryActions }
extension FocusedValues {
    var photoEditHistory: EditHistoryActions? {
        get { self[EditHistoryFocusKey.self] }
        set { self[EditHistoryFocusKey.self] = newValue }
    }
}
struct PhotoEditHistoryCommands: Commands {
    @FocusedValue(\.photoEditHistory) private var actions
    private var textEditor: NSTextView? { NSApp.keyWindow?.firstResponder as? NSTextView }
    var body: some Commands {
        CommandGroup(replacing:.undoRedo) {
            Button("撤销") {
                if let editor = textEditor,editor.isEditable { editor.undoManager?.undo() }
                else { actions?.undo() }
            }.keyboardShortcut("z",modifiers:.command)
                .disabled(textEditor?.undoManager?.canUndo != true && actions?.canUndo != true)
            Button("重做") {
                if let editor = textEditor,editor.isEditable { editor.undoManager?.redo() }
                else { actions?.redo() }
            }.keyboardShortcut("z",modifiers:[.command,.shift])
                .disabled(textEditor?.undoManager?.canRedo != true && actions?.canRedo != true)
        }
    }
}
