import SwiftUI

/// Menu commands keep Command-number shortcuts available when focus leaves the grid.
struct PhotoCommands: Commands {
    @ObservedObject var model: LibraryModel
    var body: some Commands {
        CommandMenu("照片标记") {
            ForEach(0...5,id:\.self) { rating in
                Button(rating == 0 ? "清除评分" : "\(rating) 星") { model.mark(rating:rating) }
                    .keyboardShortcut(KeyEquivalent(Character(String(rating))),modifiers:.command)
                    .disabled(model.selected.isEmpty)
            }
            Divider()
            Button("保留") { model.mark(flag:1) }.disabled(model.selected.isEmpty)
            Button("拒绝") { model.mark(flag:-1) }.disabled(model.selected.isEmpty)
            Button("清除旗标") { model.mark(flag:0) }.disabled(model.selected.isEmpty)
            Menu("色标") {
                ForEach(0...5,id:\.self) { label in
                    Button(labelNames[label]) { model.mark(label:label) }.disabled(model.selected.isEmpty)
                }
            }
        }
        CommandMenu("照片筛选") {
            ForEach(1...5,id:\.self) { rating in
                Button("\(rating) 星及以上") {
                    model.query.minimumRating = rating
                }.keyboardShortcut(KeyEquivalent(Character(String(rating))),modifiers:[.command,.option])
            }
            Button("清除筛选") {
                model.query.minimumRating = 0; model.query.flag = nil; model.query.label = nil
            }.keyboardShortcut("a",modifiers:[.command,.option])
        }
    }
}
