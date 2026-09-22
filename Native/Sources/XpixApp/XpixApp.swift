import SwiftUI
import AppKit
import PhotoLibrary

@main struct XpixApplication: App {
    @NSApplicationDelegateAdaptor(XpixAppDelegate.self) private var appDelegate
    private let result: Result<LibraryModel,Error>
    init() { result = Result { try LibraryModel() } }
    var body: some Scene {
        WindowGroup("Xpix") {
            switch result {
            case .success(let model): LibraryView(model:model).frame(minWidth:1050,minHeight:650)
            case .failure(let error): ContentUnavailableView("无法打开照片库",systemImage:"exclamationmark.triangle",description:Text(error.localizedDescription))
            }
        }.defaultSize(width:1400,height:900)
        .windowToolbarStyle(.unified)
        .commands {
            if case .success(let model) = result { PhotoCommands(model:model) }
        }
    }
}

struct LibraryView: View {
    @ObservedObject var model: LibraryModel
    @State private var thumbnailSize: Double = 150
    @State private var pendingRemoval: FolderRoot?
    @State private var navigator = 0
    @State private var showInformation = true
    var body: some View {
        NavigationSplitView {
            VStack(spacing:0) {
                NavigatorTabs(selection:$navigator)
                    .padding(.horizontal,8).frame(height:38)
                if navigator == 0 {
                List {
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
                }.listStyle(.sidebar).scrollContentBackground(.hidden)
                } else if navigator == 1 {
                    VStack(alignment:.leading,spacing:14) {
                        Text("搜索").font(.headline)
                        TextField("搜索当前文件夹",text:$model.query.search)
                            .textFieldStyle(.roundedBorder)
                            .accessibilityLabel("搜索当前文件夹")
                        Text(model.currentFolder?.name ?? "请先选择文件夹")
                            .font(.caption).foregroundStyle(.secondary)
                        Text("按文件名查找当前目录中的照片，不包含子目录。")
                            .font(.caption).foregroundStyle(.secondary)
                        if !model.query.search.isEmpty {
                            Button("清除搜索") { model.query.search = "" }
                        }
                    }.padding(14)
                    Spacer()
                } else {
                    VStack(alignment:.leading,spacing:14) {
                        Text("筛选").font(.headline)
                        filterPanel
                    }.padding(14)
                    Spacer()
                }
                HStack {
                    Button { model.openFolder(nil); navigator = 0 } label: { Image(systemName:"square.grid.2x2") }
                        .help("显示所有位置")
                    Text(navigator == 0 ? "文件夹" : navigator == 1 ? "搜索" : "筛选")
                    Spacer()
                    if filtersActive || !model.query.search.isEmpty {
                        Button("清除") {
                            model.query.search = ""; model.query.minimumRating = 0
                            model.query.flag = nil; model.query.label = nil
                        }
                    }
                }.buttonStyle(.borderless).font(.caption).foregroundStyle(.secondary)
                    .padding(.horizontal,12).frame(height:30)
            }.background(NavigatorMaterial().ignoresSafeArea())
                .navigationSplitViewColumnWidth(min:220,ideal:280,max:380)
        } detail: {
            VStack(spacing:0) {
                markingBar
                Divider()
                if model.assets.isEmpty && model.visibleFolders.isEmpty {
                    ContentUnavailableView(model.roots.isEmpty ? "从文件夹开始" : "当前目录没有匹配的图片",systemImage:"folder",description:Text(model.currentFolder.flatMap { model.folderErrors[$0.id] } ?? "选择文件夹查看本层图片；子文件夹可双击进入。"))
                } else {
                    PhotoGrid(assets:model.assets,folders:model.visibleFolders,selection:$model.selection,thumbnailSize:thumbnailSize,service:model.thumbnails,
                              open:{ if !model.selection.contains($0.id) { model.selection = [$0.id] }; model.preview = $0 },
                              openFolder:{ model.openFolder($0) },mark:model.markHovered,key:handleKey,rename:model.rename,trash:model.trashSelected)
                }
                Divider()
                HStack {
                    Label("照片信息",systemImage:"info.circle").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button { showInformation.toggle() } label: {
                        Image(systemName:"rectangle.bottomthird.inset.filled")
                    }.buttonStyle(.borderless).help(showInformation ? "隐藏照片信息" : "显示照片信息")
                        .accessibilityLabel("切换照片信息")
                }.padding(.horizontal,12).frame(height:26)
                if showInformation { Divider(); bottomInformation }
                Divider()
                statusBar
            }
            .navigationTitle(model.currentFolder?.name ?? "Xpix")
            .toolbar {
                ToolbarItemGroup(placement:.navigation) {
                    Button(action:model.addFolder) { Label("添加文件夹",systemImage:"folder.badge.plus") }
                        .disabled(model.scanning || model.operating).help("添加文件夹")
                    Button { model.scan() } label: { Label("重新扫描",systemImage:"arrow.clockwise") }
                        .disabled(model.scanning || model.operating || model.roots.isEmpty).help("重新扫描")
                }
                ToolbarItem(placement:.principal) {
                    HStack(spacing:7) {
                        if model.scanning { ProgressView().controlSize(.small) }
                        Image(systemName:model.scanning ? "arrow.triangle.2.circlepath" : "photo.on.rectangle")
                        Text(model.scanning ? model.status : "\(model.total) 张照片").lineLimit(1)
                    }.font(.callout).foregroundStyle(.secondary).help(model.currentFolder?.path ?? "已添加的文件夹")
                }
            }
        }
        .task { await model.start() }
        .onChange(of:model.query.search) { reload() }
        .onChange(of:model.query.minimumRating) { reload() }
        .onChange(of:model.query.flag) { reload() }
        .onChange(of:model.query.label) { reload() }
        .onChange(of:model.query.sort) { reload() }
        .sheet(item:$model.preview) { asset in PreviewView(asset:asset,selectionCount:model.selected.count,service:model.thumbnails,previous:{ model.navigate(-1) },next:{ model.navigate(1) },mark:{ rating,flag in model.mark(rating:rating,flag:flag) }) }
        .alert("操作未完成",isPresented:Binding(get:{ model.error != nil },set:{ if !$0 { model.error = nil } })) { Button("好") { model.error = nil } } message: { Text(model.error ?? "") }
        .confirmationDialog("移除目录的索引与标记？原文件不受影响。",isPresented:Binding(get:{ pendingRemoval != nil },set:{ if !$0 { pendingRemoval = nil } })) {
            Button("移除资料库目录",role:.destructive) { if let root = pendingRemoval { model.remove(root) }; pendingRemoval = nil }
        }
    }
    private var markingBar: some View {
        HStack(spacing:10) {
            Text(model.selected.isEmpty ? "标记" : "已选 \(model.selected.count) 张").font(.caption).foregroundStyle(.secondary)
            HStack(spacing:4) {
                Button { model.mark(rating:0) } label: { Image(systemName:"star.slash") }.help("清除评分 ⌘0")
                ForEach(1...5,id:\.self) { value in
                    Button { model.mark(rating:value) } label: { Image(systemName:!model.selected.isEmpty && model.selected.allSatisfy { $0.rating >= value } ? "star.fill" : "star") }
                        .help("设为 \(value) 星 ⌘\(value)").accessibilityLabel("\(value) 星")
                }
            }.disabled(model.selected.isEmpty)
            Divider().frame(height:18)
            HStack(spacing:4) {
                Button { model.mark(flag:1) } label: { Image(systemName:"flag.fill") }.help("保留 P")
                Button { model.mark(flag:-1) } label: { Image(systemName:"xmark") }.help("拒绝 X")
                Button { model.mark(flag:0) } label: { Image(systemName:"flag.slash") }.help("清除旗标 U")
            }.disabled(model.selected.isEmpty)
            Divider().frame(height:16)
            HStack(spacing:7) {
                ForEach(0...5,id:\.self) { value in
                    Button { model.mark(label:value) } label: {
                        Circle().fill(labelColors[value]).frame(width:13,height:13)
                            .overlay(Circle().stroke(!model.selected.isEmpty && model.selected.allSatisfy { $0.label == value } ? Color.primary : .clear,lineWidth:2).padding(-2))
                    }.buttonStyle(.plain).help(labelNames[value]).accessibilityLabel(labelNames[value])
                }
            }.disabled(model.selected.isEmpty)
            Spacer(minLength:8)
            Button { navigator = 2 } label: {
                Image(systemName:filtersActive ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
            }.help("显示筛选导航")
            Picker("排序",selection:$model.query.sort) {
                Text("文件名").tag(PhotoSort.filename); Text("拍摄时间").tag(PhotoSort.captureTime)
                Text("修改时间").tag(PhotoSort.modified); Text("评分").tag(PhotoSort.rating)
            }.labelsHidden().frame(width:100)
        }.buttonStyle(.borderless).controlSize(.small).padding(.horizontal,12).frame(height:34).background(Color(nsColor:.controlBackgroundColor))
    }
    private var filtersActive: Bool { model.query.minimumRating != 0 || model.query.flag != nil || model.query.label != nil }
    private var filterPanel: some View {
        Form {
            Picker("评分",selection:$model.query.minimumRating) { Text("全部").tag(0); ForEach(1...5,id:\.self) { Text("\($0) 星及以上").tag($0) } }
            Picker("旗标",selection:$model.query.flag) { Text("全部").tag(Optional<Int>.none); Text("保留").tag(Optional(1)); Text("未标记").tag(Optional(0)); Text("拒绝").tag(Optional(-1)) }
            Picker("色标",selection:$model.query.label) { Text("全部").tag(Optional<Int>.none); ForEach(0...5,id:\.self) { Text(labelNames[$0]).tag(Optional($0)) } }
            Button("清除筛选") { model.query.minimumRating = 0; model.query.flag = nil; model.query.label = nil }
        }.controlSize(.small)
    }
    private var bottomInformation: some View {
        HStack(alignment:.center,spacing:18) {
            if let asset = model.selected.first {
                VStack(alignment:.leading,spacing:5) {
                    Text(model.selected.count == 1 ? asset.name : "\(model.selected.count) 张照片").font(.headline).lineLimit(1)
                    Text(model.selected.count == 1 ? asset.path : "总大小 " + ByteCountFormatter.string(fromByteCount:model.selected.reduce(0) { $0 + $1.size },countStyle:.file))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    if model.selected.contains(where:\.missing) { Label("部分原文件不可访问",systemImage:"exclamationmark.triangle").font(.caption).foregroundStyle(.orange) }
                }.frame(width:230,alignment:.leading)
                Divider().frame(height:42)
                ScrollView(.horizontal) {
                    HStack(alignment:.top,spacing:24) {
                        info("分辨率",common { "\($0.metadata.width) × \($0.metadata.height)" })
                        info("拍摄时间",common { $0.metadata.captureTime })
                        info("相机",common { $0.metadata.camera })
                        info("镜头",common { $0.metadata.lens })
                        info("ISO",common { $0.metadata.iso })
                        info("光圈",common { $0.metadata.aperture })
                        info("快门",common { $0.metadata.shutter })
                        info("焦距",common { $0.metadata.focalLength })
                        info("色彩空间",common { $0.metadata.colorSpace })
                    }.padding(.vertical,4)
                }
                Menu {
                    Button("在 Finder 中显示") { NSWorkspace.shared.activateFileViewerSelecting(model.selected.map(\.url)) }
                    Button("用默认应用打开") { NSWorkspace.shared.open(asset.url) }.disabled(model.selected.count != 1)
                    Button("移动到…",action:model.moveSelected).disabled(model.scanning || model.operating)
                } label: { Image(systemName:"ellipsis.circle") }.menuStyle(.borderlessButton).frame(width:26)
            } else {
                Label("选择照片查看拍摄信息",systemImage:"info.circle").foregroundStyle(.secondary).font(.callout)
                Spacer()
            }
        }.padding(.horizontal,14).frame(height:model.selected.isEmpty ? 42 : 82)
    }
    private func common(_ value: (Asset)->String) -> String { let values = Set(model.selected.map(value)); return values.count == 1 ? values.first! : "多个值" }
    private func info(_ title: String,_ value: String) -> some View {
        VStack(alignment:.leading,spacing:6) { Text(title).font(.caption).foregroundStyle(.secondary); Text(value.isEmpty ? "—" : value).font(.callout).lineLimit(1).textSelection(.enabled) }
    }
    private var statusBar: some View {
        HStack(spacing:10) {
            Text("\(model.visibleFolders.count) 个文件夹 · \(model.total) 张照片").monospacedDigit()
            if model.scanning { ProgressView().controlSize(.mini); Text(model.status).lineLimit(1); Button("取消",action:model.cancelScan) }
            Spacer()
            if model.total > 300 {
                Button { model.page -= 1; Task { await model.refresh() } } label: { Image(systemName:"chevron.left") }.disabled(model.page == 0)
                Text("\(model.page + 1) / \(max(1,(model.total + 299)/300))")
                Button { model.page += 1; Task { await model.refresh() } } label: { Image(systemName:"chevron.right") }.disabled((model.page + 1) * 300 >= model.total)
            }
            Image(systemName:"square.grid.3x3")
            Slider(value:$thumbnailSize,in:130...240).frame(width:110).help("缩略图大小")
        }.font(.caption).foregroundStyle(.secondary).padding(.horizontal,14).frame(height:32)
    }
    private func reload() { Task { await model.refresh(resetPage:true) } }
    private func handleKey(_ event: NSEvent) -> Bool {
        if event.keyCode == 51 || event.keyCode == 117 { model.trashSelected(); return true }
        guard event.modifierFlags.intersection([.command,.control,.option]).isEmpty else { return false }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "0","1","2","3","4","5": model.mark(rating:Int(event.charactersIgnoringModifiers!)!); return true
        case "p": model.mark(flag:1); return true
        case "x": model.mark(flag:-1); return true
        case "u": model.mark(flag:0); return true
        case " ": model.preview = model.selected.first; return model.preview != nil
        default: return false
        }
    }
}

struct FolderTreeRow: View {
    let folder: BrowserFolder
    @ObservedObject var model: LibraryModel
    @State private var expanded = false
    var body: some View {
        DisclosureGroup(isExpanded:$expanded) {
            if let children = model.folderChildren[folder.id] {
                ForEach(children) { child in AnyView(FolderTreeRow(folder:child,model:model)) }
            } else if model.folderErrors[folder.id] != nil {
                Text("目录不可访问").font(.caption).foregroundStyle(.secondary)
            } else { ProgressView().controlSize(.small) }
        } label: {
            Button { model.openFolder(folder) } label: {
                HStack(spacing:6) {
                    SystemFolderIcon(path:folder.path)
                    Text(folder.name).lineLimit(1)
                }
                    .frame(maxWidth:.infinity,alignment:.leading).padding(.vertical,2).padding(.horizontal,4)
                    .background(model.currentFolder?.id == folder.id ? Color.accentColor : .clear,in:RoundedRectangle(cornerRadius:5))
                    .foregroundStyle(model.currentFolder?.id == folder.id ? Color.white : Color.primary)
            }.buttonStyle(.plain).help(folder.path)
        }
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
