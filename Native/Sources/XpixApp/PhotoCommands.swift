import SwiftUI
import PhotoLibrary

/// Every action the window offers needs a menu or keyboard entry point, so the
/// toolbar-only and mouse-only controls are mirrored here.
struct PhotoCommands: Commands {
    @Bindable var model: LibraryModel
    @Environment(\.openWindow) private var openWindow
    var body: some Commands {
        // The single-key shortcuts cannot be menu items, so the full list is here.
        CommandGroup(replacing:.help) {
            Button("键盘快捷键") { openWindow(id:"shortcuts") }
                .keyboardShortcut("/",modifiers:.command)
        }
        CommandGroup(after:.textEditing) {
            Button("查找文件名…") { model.navigator = .search; model.searchFocusRequest += 1 }
                .keyboardShortcut("f",modifiers:.command)
        }
        CommandGroup(after:.sidebar) {
            Picker("视图",selection:$model.viewMode) {
                ForEach(ViewMode.allCases) { mode in Text(mode.title).tag(mode) }
            }
            Divider()
            Button(model.infoExpanded ? "折叠拍摄信息" : "展开拍摄信息") { model.infoExpanded.toggle() }
                .keyboardShortcut("i",modifiers:[.command,.option])
            Button(model.histogramExpanded ? "折叠直方图" : "展开直方图") { model.histogramExpanded.toggle() }
            Picker("直方图通道",selection:$model.histogramMode) {
                ForEach(HistogramMode.allCases) { mode in Text(mode.title).tag(mode) }
            }
            Divider()
            Button("放大缩略图") { model.zoomThumbnails(10) }
                .keyboardShortcut("+",modifiers:.command).disabled(model.thumbnailSize >= 240)
            Button("缩小缩略图") { model.zoomThumbnails(-10) }
                .keyboardShortcut("-",modifiers:.command).disabled(model.thumbnailSize <= 130)
        }
        CommandMenu("浏览") {
            Button("查看所选照片") { model.inspect() }
                .disabled(model.assets.isEmpty)
            Divider()
            Picker("搜索与筛选范围",selection:$model.query.scope) {
                ForEach(PhotoScope.allCases) { scope in Text(scope.title).tag(scope) }
            }
            Divider()
            Button("返回上一级") { model.goUp() }
                .keyboardShortcut(.upArrow,modifiers:.command).disabled(!model.canGoUp)
            Button("显示所有位置") { model.openFolder(nil) }
            Button("重新扫描") { model.scan() }
                .keyboardShortcut("r",modifiers:.command)
                .disabled(model.scanning || model.operating || model.roots.isEmpty || model.exporting || model.editing)
            Divider()
            Button("上一页") { model.showPage(-1) }
                .keyboardShortcut(.leftArrow,modifiers:[.command,.option]).disabled(model.page == 0)
            Button("下一页") { model.showPage(1) }
                .keyboardShortcut(.rightArrow,modifiers:[.command,.option]).disabled(model.page + 1 >= model.pageCount)
        }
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
            Divider()
            Button(model.editing ? "结束编辑" : "编辑照片") { model.editing ? model.closeEdit() : model.beginEdit() }
                .keyboardShortcut("e",modifiers:.command)
                .disabled(model.editing ? model.editBusy
                                        : (model.exporting || model.selection.isEmpty || model.scanning || model.operating))
            // While editing, exporting carries the edit into the export drawer.
            Button("导出照片…") { model.editing ? model.exportEdit() : model.beginExport() }
                .keyboardShortcut("e",modifiers:[.command,.shift])
                .disabled(model.editing ? model.editBusy
                                        : (model.exporting || model.selection.isEmpty || model.scanning || model.operating))
            Button("导出标记为 XMP 边车…") { model.exportMarks() }
                .disabled(model.scanning || model.operating)
            Divider()
            Button("移到废纸篓…") { model.trashSelected() }
                .keyboardShortcut(.delete,modifiers:.command).disabled(model.selected.isEmpty)
        }
        CommandMenu("照片筛选") {
            ForEach(1...5,id:\.self) { rating in
                Button("\(rating) 星及以上") {
                    model.query.minimumRating = rating
                }.keyboardShortcut(KeyEquivalent(Character(String(rating))),modifiers:[.command,.option])
            }
            Divider()
            Button("为当前范围分类") { model.classify() }
                .disabled(model.scanning || model.operating)
            Button("显示全部分类") { model.query.tag = nil }.disabled(model.query.tag == nil)
            Divider()
            Button("清除筛选") {
                model.query.minimumRating = 0; model.query.flag = nil; model.query.label = nil; model.query.tag = nil
            }.keyboardShortcut("a",modifiers:[.command,.option])
        }
    }
}
