import SwiftUI
import AppKit
import PhotoLibrary

@main struct XpixApplication: App {
    @NSApplicationDelegateAdaptor(XpixAppDelegate.self) private var appDelegate
    private let result: Result<LibraryModel,Error>
    init() { result = Result { try LibraryModel() } }
    var body: some Scene {
        Window("Pixora",id:"library") {
            switch result {
            case .success(let model): LibraryView(model:model).frame(minWidth:1050,minHeight:650)
            case .failure(let error): ContentUnavailableView("无法打开照片库",systemImage:"exclamationmark.triangle",description:Text(error.localizedDescription))
            }
        }.defaultSize(width:1400,height:900)
        .windowToolbarStyle(.unified)
        .commands {
            PhotoEditHistoryCommands()
            if case .success(let model) = result { PhotoCommands(model:model) }
        }
        Window("键盘快捷键",id:"shortcuts") { ShortcutsView() }
            .windowResizability(.contentSize)
    }
}

/// Text input is debounced, while changing a filter reloads the first page immediately.
private struct LibraryQueryChanges: ViewModifier {
    let model: LibraryModel

    func body(content: Content) -> some View {
        content
            .onChange(of:model.versionChoice) { reload() }
            .task(id:[model.query.search,model.query.camera,model.query.lens]) {
                do {
                    try await Task.sleep(for:.milliseconds(250))
                    try Task.checkCancellation()
                    await model.refresh(resetPage:true)
                } catch is CancellationError {} catch {}
            }
            .onChange(of:model.query.minimumRating) { reload() }
            .onChange(of:model.query.flag) { reload() }
            .onChange(of:model.query.label) { reload() }
            .onChange(of:model.query.sort) { reload() }
            .onChange(of:model.query.scope) { reload() }
            .onChange(of:model.query.tag) { reload() }
            .onChange(of:model.query.availability) { reload() }
            .onChange(of:model.query.exposure) { reload() }
            .onChange(of:model.query.format) { reload() }
            .onChange(of:model.query.captureDateFrom) { reload() }
            .onChange(of:model.query.captureDateThrough) { reload() }
    }

    private func reload() { Task { await model.refresh(resetPage:true) } }
}

struct LibraryView: View {
    @Bindable var model: LibraryModel
    @State private var pendingRemoval: FolderRoot?
    @FocusState private var searchFocused: Bool
    @State private var dropTargeted = false

    var body: some View {
        workspace
            .modifier(LibraryQueryChanges(model:model))
            .alert("操作未完成",isPresented:errorPresented) {
                Button("好") { model.error = nil }
            } message: {
                Text(model.error ?? "")
            }
            .confirmationDialog("移除目录的索引与标记？原文件不受影响。",isPresented:removalPresented) {
                Button("移除资料库目录",role:.destructive) {
                    if let root = pendingRemoval { model.remove(root) }
                    pendingRemoval = nil
                }
            }
    }

    private var errorPresented: Binding<Bool> {
        Binding(get:{ model.error != nil },set:{ visible in
            if !visible && model.error != nil { model.error = nil }
        })
    }

    private var removalPresented: Binding<Bool> {
        Binding(get:{ pendingRemoval != nil },set:{ visible in
            if !visible && pendingRemoval != nil { pendingRemoval = nil }
        })
    }

    private var workspace: some View {
        NavigationSplitView { sidebar } detail: { detail }
        // Anywhere in the window: a folder dragged from Finder is added to the
        // library as if chosen with 添加文件夹. Files are ignored — the library is
        // made of folders.
        .dropDestination(for:URL.self) { urls,_ in
            let folders = urls.filter { (try? $0.resourceValues(forKeys:[.isDirectoryKey]).isDirectory) == true }
            guard !folders.isEmpty,!model.scanning,!model.operating else { return false }
            model.addFolders(folders)
            return true
        } isTargeted: { dropTargeted = $0 }
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius:12).strokeBorder(Color.accentColor,lineWidth:3)
                    .overlay {
                        Label("松开以添加文件夹",systemImage:"folder.badge.plus")
                            .font(.headline).padding(.horizontal,16).padding(.vertical,10)
                            .background(.regularMaterial,in:Capsule())
                    }
                    .padding(6).ignoresSafeArea().allowsHitTesting(false)
            }
        }
        .task { await model.start() }
        .sheet(item:$model.scanDiagnostics) { report in
            ScanDiagnosticsView(report:report,canRetry:model.canMaintainLibrary,
                                retry:model.retryFailedFiles,rescan:{ model.scan() })
        }
    }

    // MARK: Sidebar

    /// The sidebar column is a plain `List` in every mode. `NavigationSplitView`
    /// gives a sidebar the translucent material itself, including behind the title
    /// bar; wrapping the column in a `VStack` with a hand-placed `NSVisualEffectView`
    /// suppressed that and left the title row as a separate opaque band.
    private var sidebar: some View {
        navigatorTabs
            // The inset reaches the lists only as a scroll content inset: their
            // scroll views still run the full column height, so rows scrolled down
            // drew under the unbacked panels. The mask stops the navigator at the
            // panels' top edge; above, it still reaches under the title bar.
            .mask { Rectangle().ignoresSafeArea(edges:.top) }
            .safeAreaInset(edge:.bottom) {
                VStack(spacing:0) {
                    SidebarPanel(title:"拍摄信息",symbol:"info.circle",expanded:$model.infoExpanded) { informationPanel }
                    SidebarPanel(title:"直方图",symbol:"chart.bar.xaxis",expanded:$model.histogramExpanded) { HistogramPanel(model:model) }
                    sidebarFooter
                }
            }
            .navigationSplitViewColumnWidth(min:220,ideal:280,max:380)
            .toolbar {
                ToolbarItemGroup(placement:.navigation) {
                    Button(action:model.addFolder) { Label("添加文件夹",systemImage:"folder.badge.plus") }
                        .disabled(model.scanning || model.operating).help("添加文件夹")
                }
                // Separates the sidebar's group from the detail column's, which is
                // what stops the leading item being clipped against the divider.
                if #available(macOS 26.0, *) { ToolbarSpacer(.fixed,placement:.navigation) }
            }
    }
    /// A real `TabView`, with the system's own strip. On macOS that strip draws
    /// titles only: `.automatic`, `.grouped` and `.tabBarOnly` were each tried and
    /// every one of them dropped the `Tab` symbols. The symbols stay in the calls
    /// for the accessibility label and for the pre-15 `.tabItem` path; nobody
    /// should spend another afternoon looking for a style that shows them.
    @ViewBuilder private var navigatorTabs: some View {
        if #available(macOS 15.0, *) {
            TabView(selection:$model.navigator) {
                Tab(NavigatorMode.folders.title,systemImage:NavigatorMode.folders.symbol,value:NavigatorMode.folders) { folderTree }
                Tab(NavigatorMode.search.title,systemImage:NavigatorMode.search.symbol,value:NavigatorMode.search) { searchList }
                Tab(NavigatorMode.filter.title,systemImage:NavigatorMode.filter.symbol,value:NavigatorMode.filter) { filterList }
                Tab(NavigatorMode.tags.title,systemImage:NavigatorMode.tags.symbol,value:NavigatorMode.tags) { tagList }
            }
        } else {
            TabView(selection:$model.navigator) {
                folderTree.tabItem { Label(NavigatorMode.folders.title,systemImage:NavigatorMode.folders.symbol) }.tag(NavigatorMode.folders)
                searchList.tabItem { Label(NavigatorMode.search.title,systemImage:NavigatorMode.search.symbol) }.tag(NavigatorMode.search)
                filterList.tabItem { Label(NavigatorMode.filter.title,systemImage:NavigatorMode.filter.symbol) }.tag(NavigatorMode.filter)
                tagList.tabItem { Label(NavigatorMode.tags.title,systemImage:NavigatorMode.tags.symbol) }.tag(NavigatorMode.tags)
            }
        }
    }

    /// Selection lives in the List itself so the sidebar keeps the system highlight,
    /// arrow-key navigation and inactive-window appearance.
    private var folderSelection: Binding<String?> {
        Binding(get:{ model.currentFolder?.id }) { id in
            guard let id, let folder = model.folderIndex[id], folder.id != model.currentFolder?.id else { return }
            Task { @MainActor in model.openFolder(folder) }
        }
    }
    private var folderTree: some View {
        List(selection:folderSelection) {
            Section("位置") {
                ForEach(model.rootFolders) { folder in
                    FolderTreeRow(folder:folder,model:model)
                        .contextMenu {
                            if let root = model.roots.first(where: { $0.id == folder.rootID }) {
                                Button("重新授权…") { model.restore(root) }
                                Button("移除目录…",role:.destructive) { pendingRemoval = root }.disabled(model.scanning || model.operating)
                            }
                        }
                }
            }
        }.listStyle(.sidebar)
    }
    private var searchList: some View {
        List {
            Section("搜索") {
                TextField("搜索文件名",text:$model.query.search)
                    .textFieldStyle(.roundedBorder).focused($searchFocused)
                    .accessibilityLabel("搜索文件名")
                control("范围") { scopePicker }
                Text(scopeDescription).font(.caption).foregroundStyle(.secondary)
                if !model.query.search.isEmpty { Button("清除搜索") { model.query.search = "" } }
            }
            Section("拍摄条件") {
                TextField("相机名称",text:$model.query.camera).textFieldStyle(.roundedBorder).accessibilityLabel("按相机名称筛选")
                TextField("镜头名称",text:$model.query.lens).textFieldStyle(.roundedBorder).accessibilityLabel("按镜头名称筛选")
                control("格式") {
                    Picker("图片格式",selection:$model.query.format) {
                        Text("全部").tag(PhotoFormat?.none)
                        ForEach(PhotoFormat.allCases) { format in Text(format.title).tag(PhotoFormat?(format)) }
                    }
                }
                Toggle("拍摄日期范围",isOn:Binding(get:{ model.query.captureDateFrom != nil || model.query.captureDateThrough != nil },set:{ enabled in
                    let today = PhotoQuery.captureDate(Date())
                    model.query.captureDateFrom = enabled ? today : nil
                    model.query.captureDateThrough = enabled ? today : nil
                }))
                if model.query.captureDateFrom != nil || model.query.captureDateThrough != nil {
                    DatePicker("从",selection:captureDateBinding(\.captureDateFrom),displayedComponents:.date)
                    DatePicker("至",selection:captureDateBinding(\.captureDateThrough),displayedComponents:.date)
                }
                if !model.query.camera.isEmpty || !model.query.lens.isEmpty || model.query.format != nil || model.query.captureDateFrom != nil || model.query.captureDateThrough != nil {
                    Button("清除拍摄条件") {
                        model.query.camera = ""; model.query.lens = ""; model.query.format = nil
                        model.query.captureDateFrom = nil; model.query.captureDateThrough = nil
                    }
                }
            }
        }.listStyle(.sidebar)
            .onAppear { searchFocused = true }
            .onChange(of:model.searchFocusRequest) { searchFocused = true }
    }
    private func captureDateBinding(_ key: WritableKeyPath<PhotoQuery,String?>) -> Binding<Date> {
        Binding(get:{ model.query[keyPath:key].flatMap { PhotoQuery.date(from:$0) } ?? Date() },set:{ date in
            let value = PhotoQuery.captureDate(date)
            model.query[keyPath:key] = value
            if key == \.captureDateFrom, let through = model.query.captureDateThrough, value > through { model.query.captureDateThrough = value }
            if key == \.captureDateThrough, let from = model.query.captureDateFrom, value < from { model.query.captureDateFrom = value }
        })
    }
    /// One row shape for every navigator control: a fixed label column and a
    /// control that takes all the rest. Left to themselves the pop-ups size to
    /// their own widest title, so the scope, rating, flag and label rows each
    /// ended up a different width.
    private func control<Content: View>(_ title: String,@ViewBuilder content: () -> Content) -> some View {
        HStack(spacing:8) {
            Text(title).font(.callout).foregroundStyle(.secondary)
                .frame(width:36,alignment:.leading)
            Spacer(minLength:0)
            // The system pop-up keeps its own width — it is an `NSPopUpButton` and
            // sizes to its widest title — so the row aligns it to the trailing edge
            // instead, with nothing between it and the section margin.
            content().labelsHidden().fixedSize()
        }
    }
    /// The scope governs both the search and the filters, so it sits in both
    /// navigator tabs instead of hiding in one of them.
    private var scopePicker: some View {
        Picker("范围",selection:$model.query.scope) {
            ForEach(PhotoScope.allCases) { scope in Text(scope.title).tag(scope) }
        }
    }
    private var scopeDescription: String {
        switch model.query.scope {
        case .folder: "范围：\(model.currentFolder?.name ?? "请先选择文件夹")，不含子文件夹。"
        case .subtree: "范围：\(model.currentFolder?.name ?? "请先选择文件夹") 及其全部子文件夹。"
        case .library: "范围：资料库中的所有目录。"
        }
    }
    private var filterList: some View {
        List {
            Section("筛选") {
                control("范围") { scopePicker }
                control("评分") {
                    Picker("评分",selection:$model.query.minimumRating) { Text("全部").tag(0); ForEach(1...5,id:\.self) { Text("\($0) 星及以上").tag($0) } }
                }
                control("旗标") {
                    Picker("旗标",selection:$model.query.flag) { Text("全部").tag(Int?.none); Text("保留").tag(Int?(1)); Text("未标记").tag(Int?(0)); Text("拒绝").tag(Int?(-1)) }
                }
                control("色标") {
                    Picker("色标",selection:$model.query.label) { Text("全部").tag(Int?.none); ForEach(0...5,id:\.self) { Text(labelNames[$0]).tag(Int?($0)) } }
                }
                control("曝光") {
                    Picker("曝光",selection:$model.query.exposure) {
                        ForEach(ExposureFilter.allCases) { state in Text(state.title).tag(state) }
                    }
                }
                control("文件") {
                    Picker("文件状态",selection:$model.query.availability) {
                        ForEach(PhotoAvailability.allCases) { state in Text(state.title).tag(state) }
                    }
                }
                Button("清除筛选",action:model.clearFilters)
                    .disabled(!model.filtersActive)
            }
            Section("曝光分析") {
                Button("分析当前范围",action:model.analyzeExposure)
                    .disabled(!model.canAnalyzeExposure)
                    .help("仅分析符合其他筛选条件、尚未分析的可用原片，包含其他页")
                Text("原片预览中，最亮或最暗像素占比达到 \(ExposureAnalysis.clippingPercent)% 时，分别提示可能过曝或欠曝。")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(nil).fixedSize(horizontal:false,vertical:true)
            }
        }.listStyle(.sidebar)
    }
    private var tagList: some View {
        List(selection:Binding(get:{ model.query.tag }) { name in
            guard let name, name != model.query.tag else { return }
            model.query.tag = name
        }) {
            Section("手动关键词") {
                KeywordEditor(model:model)
            }
            Section("分类与关键词") {
                if model.query.tag != nil { Button("显示全部分类") { model.query.tag = nil } }
                if model.tagCounts.isEmpty {
                    Text("添加关键词或在本机自动分类后，可在这里筛选照片。")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(nil).fixedSize(horizontal:false,vertical:true)
                } else {
                    ForEach(model.tagCounts) { tag in
                        HStack {
                            Label(tag.name,systemImage:"tag").lineLimit(1).truncationMode(.middle).help(tag.name)
                            Spacer(minLength:8)
                            Text("\(tag.count)").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                        }.tag(tag.name)
                    }
                }
            }
            Section("自动分类") {
                Button(model.hasSelectedPhotos ? "为所选照片分类" : "为当前范围分类") { model.classify() }
                    .disabled(!model.canMaintainLibrary)
                Text(scopeDescription).font(.caption).foregroundStyle(.secondary)
            }
        }.listStyle(.sidebar)
    }
    /// The shooting information moved out of the floating bottom bar and into the
    /// sidebar, where a narrow column suits label/value rows better than one wide
    /// scrolling line. The height is fixed; the rows scroll inside it.
    @ViewBuilder private var informationPanel: some View {
        Group {
            if let asset = model.selected.first {
                ScrollView {
                    VStack(alignment:.leading,spacing:6) {
                        HStack(spacing:8) {
                            Text(model.selected.count == 1 ? asset.name : "\(model.selected.count) 张照片")
                                .font(.subheadline.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                                .textSelection(.enabled).help(asset.path)
                            Spacer(minLength:0)
                            Menu {
                                Button("在 Finder 中显示") { NSWorkspace.shared.activateFileViewerSelecting(model.selected.map(\.url)) }
                                Button("用默认应用打开") { NSWorkspace.shared.open(asset.url) }.disabled(model.selected.count != 1)
                                Button("移动到…",action:model.moveSelected).disabled(model.scanning || model.operating)
                            } label: { Image(systemName:"ellipsis.circle") }
                                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                                .accessibilityLabel("更多文件操作")
                        }
                        if model.selected.count > 1 {
                            Text("总大小 " + ByteCountFormatter.string(fromByteCount:model.selected.reduce(0) { $0 + $1.size },countStyle:.file))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        if model.selected.contains(where:\.missing) {
                            Label("部分原文件不可访问",systemImage:"exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                        }
                        info("分辨率",common { "\($0.metadata.width) × \($0.metadata.height)" })
                        info("拍摄时间",common { $0.metadata.captureTime })
                        info("相机",common { $0.metadata.camera })
                        info("镜头",common { $0.metadata.lens })
                        info("ISO",common { $0.metadata.iso })
                        info("光圈",common { $0.metadata.aperture })
                        info("快门",common { $0.metadata.shutter })
                        info("焦距",common { $0.metadata.focalLength })
                        info("色彩空间",common { $0.metadata.colorSpace })
                    }.padding(.horizontal,12).padding(.vertical,8)
                }
            } else {
                Label("选择照片查看拍摄信息",systemImage:"info.circle")
                    .font(.caption).foregroundStyle(.secondary)
                    .padding(.horizontal,12).frame(maxWidth:.infinity,alignment:.leading)
            }
        }.frame(height:ChromeMetrics.infoPanel,alignment:.top)
    }
    private var sidebarFooter: some View {
        HStack(spacing:8) {
            Button { model.openFolder(nil) } label: { Image(systemName:"square.grid.2x2") }
                .help("显示所有位置").accessibilityLabel("显示所有位置")
            Button { model.goUp() } label: { Image(systemName:"arrow.up") }
                .help("返回上一级 ⌘↑").accessibilityLabel("返回上一级").disabled(!model.canGoUp)
            Spacer()
            if model.filtersActive || !model.query.search.isEmpty {
                Button("清除") { model.clearSearchAndFilters() }
            }
        }.buttonStyle(.borderless).font(.caption).foregroundStyle(.secondary)
            .padding(.horizontal,12).frame(height:32)
    }

    // MARK: Detail

    /// The bars float over the grid rather than stacking above and below it, so the
    /// photos scroll under Liquid Glass the way system apps do. `ChromeMetrics` is
    /// both the padding used here and the scroll insets handed to `PhotoGrid`.
    private var detail: some View {
        LibraryWorkspace(away:model.exporting || model.editing,browse:browseColumn,drawers:Group {
            // Everything the column owns travels together: its action bar, its
            // marking bar, the photos and the status bar are one block that slides
            // out, and the drawer is one block that slides in. Nothing cross-fades
            // and nothing is left standing in an empty toolbar, because none of it
            // is in the toolbar any more. The sidebar is untouched — it is how you
            // change what is about to be exported.
            if model.exporting {
                ExportDrawer(model:model)
                    .frame(maxWidth:.infinity)
                    .transition(.move(edge:.trailing))
            }
            if model.editing {
                // To and from the export drawer it moves like a page underneath one
                // pushed on top: out to the left, back in from the left.
                EditDrawer(model:model)
                    .frame(maxWidth:.infinity)
                    .transition(.move(edge:model.exportFromEdit ? .leading : .trailing))
            }
        })
        // While editing the window is about one photo, so it is named after it, and
        // the subtitle carries what saving is doing.
        .navigationTitle(model.editing ? (model.editingAsset?.name ?? "编辑") : (model.currentFolder?.name ?? "Pixora"))
        .navigationSubtitle(model.editing ? model.editStatus : "")
        // The toolbar belongs to the window, not to the column, so it cannot
        // travel with the drawer — what it can do is change what its buttons
        // mean. The slots stay put and their contents swap, which is the only
        // shape NSToolbar animates: an item that is added or removed makes the
        // whole row reshuffle, while a symbol replacing another inside a
        // standing item is a morph in place.
        .toolbar {
            ToolbarItem(placement:.navigation) {
                let away = model.exporting || model.editing
                Button { model.exporting ? model.closeExport() : model.editing ? model.closeEdit() : model.scan() } label: {
                    Label(away ? "返回" : "重新扫描",systemImage:away ? "chevron.left" : "arrow.clockwise")
                        .contentTransition(.symbolEffect(.replace))
                }
                .disabled(model.exporting ? model.exportBusy : model.editing ? model.editBusy
                                          : (model.scanning || model.operating || model.roots.isEmpty))
                .help(away ? "返回照片浏览 Esc" : "重新扫描 ⌘R")
                .accessibilityLabel(away ? "返回" : "重新扫描")
            }
            // Editing sits in the middle, apart from 导出: it is a place to go,
            // not something done to the selection. Empty while exporting.
            // Editing tools: geometry, local masks, and comparison/display options.
            if model.editing {
                ToolbarItemGroup(placement:.principal) {
                    Toggle(isOn:$model.editTransforming.animation(.snappy(duration:0.2))) {
                        Label("变换",systemImage:"crop.rotate")
                    }
                    .toggleStyle(.button)
                    .help(model.editTransforming ? "完成变换 Esc" : "变换：裁剪、旋转与镜像")
                    .accessibilityLabel("变换")
                    Toggle(isOn:$model.editMasking) { Label("蒙版",systemImage:"square.3.layers.3d") }
                        .toggleStyle(.button).help("智能与手动选区蒙版").accessibilityLabel("蒙版")
                    Menu {
                        Picker("对比方式",selection:$model.editComparison) {
                            ForEach(EditComparison.allCases) { mode in
                                Label(mode.title,systemImage:mode.symbol).tag(mode)
                            }
                        }.pickerStyle(.inline).labelsHidden()
                        Divider()
                        Toggle(isOn:$model.editGuides) { Label("参考线",systemImage:"grid") }
                        Toggle(isOn:$model.editClipWarning) { Label("曝光警告",systemImage:"exclamationmark.triangle") }
                    } label: {
                        Label("显示",systemImage:model.editComparison == .off ? "eye" : model.editComparison.symbol)
                    }
                    .disabled(model.editTransforming)
                    .help("对比修改前后、三分参考线、高光与暗部溢出警告")
                    .accessibilityLabel("显示")
                }
            } else {
                ToolbarItem(placement:.principal) {
                    if !model.exporting {
                        Button { model.beginEdit() } label: {
                            Label("编辑",systemImage:"slider.horizontal.3")
                        }
                        .disabled(model.selection.isEmpty || model.scanning || model.operating)
                        .help("调整所选照片的曝光、阴影、HSL、锐度、清晰度与饱和度 ⌘E")
                        .accessibilityLabel("编辑")
                    }
                }
            }
            // Empty while exporting rather than absent: an item that leaves takes
            // the items beside it along for the ride.
            ToolbarItem(placement:.primaryAction) { if !model.exporting && !model.editing { viewModePicker } }
            if #available(macOS 26.0, *) { ToolbarSpacer(.fixed,placement:.primaryAction) }
            ToolbarItemGroup(placement:.primaryAction) {
                // One button, two halves of the same verb: open the drawer, then
                // run what the drawer is showing.
                if model.editing {
                    Button { model.exportEdit() } label: {
                        Label("导出",systemImage:"square.and.arrow.up")
                    }
                    .disabled(model.editBusy)
                    .help("带着当前调整进入导出：胶片预设、水印与文件名模板 ⇧⌘E")
                    .accessibilityLabel("导出")
                } else {
                    Button { model.exporting ? model.runExport() : model.beginExport() } label: {
                        Label(model.exporting ? "开始导出" : "导出",systemImage:"square.and.arrow.up")
                    }
                    .disabled(model.exporting ? !model.canExport
                                              : (model.selection.isEmpty || model.scanning || model.operating))
                    .help(model.exporting ? "按当前设置导出所选照片" : "导出所选照片：胶片预设、水印与文件名模板 ⇧⌘E")
                    .accessibilityLabel(model.exporting ? "开始导出" : "导出")
                }
            }
        }
    }
    /// The browsing column as one block: its own bars included, so it leaves in one
    /// movement rather than dissolving a piece at a time.
    private var browseColumn: some View {
        VStack(spacing:0) {
            ZStack {
                content
                GlassGroup(spacing:0) {
                    VStack(spacing:0) {
                        markingBar
                        Spacer(minLength:0)
                    }
                }
            }
            statusBar
        }
    }
    /// Finder's view switcher: one segmented control, icons only, top right.
    private var viewModePicker: some View {
        Picker("视图",selection:$model.viewMode) {
            ForEach(ViewMode.allCases) { mode in
                Image(systemName:mode.symbol).accessibilityLabel(mode.title).tag(mode)
            }
        }.pickerStyle(.segmented).labelsHidden()
            .help("切换视图：缩略图 / 画廊").accessibilityLabel("视图模式")
    }
    @ViewBuilder private var content: some View {
        if model.assets.isEmpty && model.visibleFolders.isEmpty { emptyState }
        else if model.viewMode == .gallery {
            GalleryView(model:model,open:{ model.inspect($0) },key:handleKey)
        }
        else {
            PhotoGrid(assets:model.assets,folders:model.visibleFolders,selection:$model.selection,
                      currentID:$model.gridCurrentID,focusRequest:model.gridFocusRequest,
                      thumbnailSize:model.thumbnailSize,service:model.thumbnails,
                      topInset:ChromeMetrics.top,bottomInset:ChromeMetrics.bottom,
                      resetToken:"\(model.currentFolder?.path ?? "")#\(model.page)",
                      open:{ model.inspect($0) },edit:{ model.edit($0) },
                      openFolder:{ model.openFolder($0) },key:handleKey,rename:model.rename,trash:model.trashSelected,locate:model.locate)
        }
    }
    /// Every empty state names its scope and offers the action that leaves it.
    @ViewBuilder private var emptyState: some View {
        if model.roots.isEmpty {
            ContentUnavailableView { Label("从文件夹开始",systemImage:"folder") }
                description: { Text("添加文件夹以开始浏览照片。") }
                actions: { Button("添加文件夹…",action:model.addFolder) }
        } else if !model.query.search.isEmpty || model.filtersActive {
            ContentUnavailableView { Label("没有匹配的照片",systemImage:"magnifyingglass") }
                description: { Text(scopeDescription) }
                actions: {
                    if !model.query.search.isEmpty { Button("清除搜索") { model.query.search = "" } }
                    if model.filtersActive { Button("清除筛选",action:model.clearFilters) }
                }
        } else if let folder = model.currentFolder, let message = model.folderErrors[folder.id] {
            ContentUnavailableView { Label(folder.name,systemImage:"exclamationmark.triangle") }
                description: { Text(message) }
                actions: {
                    if let root = model.roots.first(where: { $0.id == folder.rootID }) { Button("重新授权…") { model.restore(root) } }
                }
        } else {
            ContentUnavailableView("此文件夹没有可显示的照片",systemImage:"folder",description:Text("子文件夹仍可在左侧目录树中打开。"))
        }
    }
    private var markingBar: some View {
        HStack(spacing:12) {
            Text(model.selected.isEmpty ? "标记" : "已选 \(model.selected.count) 张\(model.selectedOnOtherPages > 0 ? "（其他页 \(model.selectedOnOtherPages) 张）" : "")")
                .font(.caption).foregroundStyle(.secondary).monospacedDigit()
            HStack(spacing:4) {
                Button { model.mark(rating:0) } label: { Image(systemName:"star.slash") }.help("清除评分 0 或 ⌘0")
                ForEach(1...5,id:\.self) { value in
                    Button { model.mark(rating:value) } label: { Image(systemName:!model.selected.isEmpty && model.selected.allSatisfy { $0.rating >= value } ? "star.fill" : "star") }
                        .help("设为 \(value) 星 \(value) 或 ⌘\(value)").accessibilityLabel("\(value) 星")
                }
            }.disabled(model.selected.isEmpty)
            HStack(spacing:4) {
                Button { model.mark(flag:1) } label: { Image(systemName:"flag.fill") }.help("保留 P")
                Button { model.mark(flag:-1) } label: { Image(systemName:"xmark") }.help("拒绝 X")
                Button { model.mark(flag:0) } label: { Image(systemName:"flag.slash") }.help("清除旗标 U")
            }.disabled(model.selected.isEmpty)
            HStack(spacing:4) {
                ForEach(0...5,id:\.self) { value in
                    Button { model.mark(label:value) } label: {
                        LabelSwatch(color:labelColors[value],isNone:value == 0,isSelected:!model.selected.isEmpty && model.selected.allSatisfy { $0.label == value })
                    }.buttonStyle(.plain).help(labelNames[value]).accessibilityLabel(labelNames[value])
                }
            }.disabled(model.selected.isEmpty)
            Spacer(minLength:8)
            Button { model.navigator = .filter } label: {
                Image(systemName:model.filtersActive ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
            }.help("显示筛选导航").accessibilityLabel("显示筛选导航")
            Picker("排序",selection:$model.query.sort) {
                Text("文件名").tag(PhotoSort.filename); Text("拍摄时间").tag(PhotoSort.captureTime)
                Text("修改时间").tag(PhotoSort.modified); Text("评分").tag(PhotoSort.rating)
            }.labelsHidden().frame(width:104).accessibilityLabel("排序方式")
        }.secondaryToolPanel(compact:true,maximumWidth:nil)
    }
    private func common(_ value: (Asset)->String) -> String { let values = Set(model.selected.map(value)); return values.count == 1 ? values.first! : "多个值" }
    private func info(_ title: String,_ value: String) -> some View {
        HStack(alignment:.firstTextBaseline,spacing:6) {
            Text(title).font(.caption).foregroundStyle(.secondary).frame(width:52,alignment:.leading)
            Text(value.isEmpty ? "—" : value).font(.caption).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
            Spacer(minLength:0)
        }
    }
    /// A real status bar: fixed below the content, opaque and one line high. It is
    /// not one of the floating glass bars, so photos stop above it instead of
    /// scrolling under it.
    private var statusBar: some View {
        HStack(spacing:14) {
            Text("\(model.visibleFolders.count) 个文件夹 · \(model.total) 张照片").monospacedDigit().fixedSize()
            if model.scanning {
                ProgressView().controlSize(.mini).scaleEffect(0.7).frame(width:12,height:12)
                ScanStatusText(status:model.scanStatus)
                Button("取消",action:model.cancelScan)
            }
            statusReserved
            if model.canCancelFileOperation { Button("取消文件操作",action:model.cancelFileOperation) }
            if model.scanFailureCount > 0 {
                Button("失败 \(model.scanFailureCount) 项…",action:model.showScanDiagnostics)
                    .help("查看扫描失败详情")
            }
            if model.total > 300 {
                Button { model.showPage(-1) } label: { Image(systemName:"chevron.left") }
                    .disabled(model.page == 0).help("上一页 ⌥⌘←").accessibilityLabel("上一页")
                Text("第 \(model.page + 1) / \(model.pageCount) 页").monospacedDigit().fixedSize()
                Button { model.showPage(1) } label: { Image(systemName:"chevron.right") }
                    .disabled(model.page + 1 >= model.pageCount).help("下一页 ⌥⌘→").accessibilityLabel("下一页")
            }
            if model.usesFilmstripSizing {
                Image(systemName:"squares.below.rectangle")
                Slider(value:$model.filmstripThumbnailSize,in:130...240).controlSize(.mini).frame(width:96)
                    .help("胶片带大小 ⌘+ / ⌘-").accessibilityLabel("胶片带大小")
            } else {
                Image(systemName:"square.grid.3x3")
                Slider(value:$model.thumbnailSize,in:130...240).controlSize(.mini).frame(width:96)
                    .help("缩略图大小 ⌘+ / ⌘-").accessibilityLabel("缩略图大小")
            }
        }.font(.caption).foregroundStyle(.secondary).buttonStyle(.borderless).lineLimit(1)
            .padding(.horizontal,12).frame(height:ChromeMetrics.statusHeight)
            .background(StatusCanvas.color)
    }
    /// Reserved slot. Further status — selection size, disk state, index age — goes
    /// here, between the counts and the view controls, so adding a field later
    /// moves neither of them. It holds its space while empty.
    private var statusReserved: some View {
        Group {
            if model.scanning { Spacer(minLength:0) }
            else { ScanStatusText(status:model.scanStatus).frame(maxWidth:.infinity,alignment:.leading) }
        }
    }
    private func handleKey(_ event: NSEvent) -> Bool {
        // Deleting originals needs Command, so a stray Delete in the grid cannot trash files.
        if event.keyCode == 51 || event.keyCode == 117 {
            guard event.modifierFlags.contains(.command) else { return false }
            model.trashSelected(); return true
        }
        guard event.modifierFlags.intersection([.command,.control,.option]).isEmpty else { return false }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "0","1","2","3","4","5": model.mark(rating:Int(event.charactersIgnoringModifiers!)!); return true
        case "p": model.mark(flag:1); return true
        case "x": model.mark(flag:-1); return true
        case "u": model.mark(flag:0); return true
        case " ": model.inspect(); return true
        default: return false
        }
    }
}

/// Scoped to the scan status object so a scan redraws two labels, not the window.
struct ScanStatusText: View {
    var status: ScanStatus
    var body: some View { Text(status.text).lineLimit(1) }
}

/// "No label" is drawn as an outlined swatch, not a grey dot that reads like a
/// sixth colour. The 24 pt frame is the hit target; the 13 pt circle is the graphic.
struct LabelSwatch: View {
    let color: Color
    let isNone: Bool
    let isSelected: Bool
    var body: some View {
        ZStack {
            if isNone {
                Circle().strokeBorder(Color.secondary,lineWidth:1).frame(width:13,height:13)
                Image(systemName:"line.diagonal").font(.system(size:8,weight:.semibold)).foregroundStyle(.secondary)
            } else {
                Circle().fill(color).frame(width:13,height:13)
            }
            Circle().stroke(isSelected ? Color.primary : .clear,lineWidth:2).frame(width:19,height:19)
        }.frame(width:24,height:24).contentShape(Rectangle())
    }
}

struct FolderTreeRow: View {
    let folder: BrowserFolder
    var model: LibraryModel
    @State private var expanded = false
    var body: some View {
        DisclosureGroup(isExpanded:$expanded) {
            if let children = model.folderChildren[folder.id] {
                ForEach(children) { child in AnyView(FolderTreeRow(folder:child,model:model)) }
            } else if model.folderErrors[folder.id] != nil {
                Text("目录不可访问").font(.caption).foregroundStyle(.secondary)
            } else { ProgressView().controlSize(.small) }
        } label: {
            Label { Text(folder.name).lineLimit(1) } icon: { SystemFolderIcon(path:folder.path) }
                .help(folder.path)
        }
        .tag(folder.id)
        .onChange(of:expanded) { if expanded { Task { await model.loadChildren(folder) } } }
        .onChange(of:model.currentFolder?.id) {
            if let selected = model.currentFolder, selected.rootID == folder.rootID, selected.path.hasPrefix(folder.path + "/") {
                expanded = true; Task { await model.loadChildren(folder) }
            }
        }
    }
}
let labelNames = ["无色标","红色","黄色","绿色","蓝色","紫色"]
let labelColors: [Color] = [.gray,.red,.yellow,.green,.blue,.purple]
