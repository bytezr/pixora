import SwiftUI
import AppKit
import Observation
import PhotoLibrary
import XpixConfig

/// The sidebar shows one of three mutually exclusive modes; a single enum keeps
/// them from drifting into contradictory boolean state.
enum NavigatorMode: String, CaseIterable, Identifiable {
    case folders, search, filter, tags
    var id: String { rawValue }
    var title: String { switch self { case .folders: "文件夹"; case .search: "搜索"; case .filter: "筛选"; case .tags: "分类" } }
    var symbol: String {
        switch self {
        case .folders: "folder"; case .search: "magnifyingglass"
        case .filter: "line.3.horizontal.decrease"; case .tags: "tag"
        }
    }
}

/// Finder's two useful views for judging photos: a grid of thumbnails, or one
/// photo large with a filmstrip. Both read the same assets, selection and marks.
enum ViewMode: String, CaseIterable, Identifiable {
    case grid, gallery
    var id: String { rawValue }
    var title: String { switch self { case .grid: "缩略图"; case .gallery: "画廊" } }
    /// Finder's own two: `square.grid.2x2` for icons, `squares.below.rectangle` for
    /// gallery — the large photo with the filmstrip beneath it.
    var symbol: String { switch self { case .grid: "square.grid.2x2"; case .gallery: "squares.below.rectangle" } }
}

/// 灰度 is the photo's Rec. 709 luma; RGB overlays the three colour channels.
enum HistogramMode: String, CaseIterable, Identifiable {
    case luma, rgb
    var id: String { rawValue }
    var title: String { switch self { case .luma: "灰度"; case .rgb: "RGB" } }
    var channels: [HistogramChannel] { switch self { case .luma: [.luma]; case .rgb: [.red,.green,.blue] } }
}

/// Scan progress changes hundreds of times per scan. Observation tracks reads per
/// property, but the granularity is still the body that read it — so the text
/// stays on its own object, read by a view of its own, instead of invalidating
/// every body that happens to touch the model.
@MainActor @Observable final class ScanStatus {
    var text = "添加文件夹，开始浏览照片"
}

@MainActor @Observable final class LibraryModel {
    var roots: [FolderRoot] = []
    var assets: [Asset] = []
    var currentFolder: BrowserFolder?
    var folderChildren: [String:[BrowserFolder]] = [:]
    var folders: [BrowserFolder] = []
    var folderErrors: [String:String] = [:]
    private let directoryBrowser = DirectoryBrowser()
    var rootFolders: [BrowserFolder] { roots.map { BrowserFolder(rootID:$0.id,path:$0.path) } }
    var visibleFolders: [BrowserFolder] { folders.filter { query.search.isEmpty || $0.name.localizedCaseInsensitiveContains(query.search) } }
    /// Resolves a sidebar `List` selection identifier back to the folder it names.
    var folderIndex: [String:BrowserFolder] {
        var map: [String:BrowserFolder] = [:]
        for folder in rootFolders { map[folder.id] = folder }
        for children in folderChildren.values { for folder in children { map[folder.id] = folder } }
        return map
    }
    func loadChildren(_ folder: BrowserFolder) async {
        do { folderChildren[folder.id] = try await directoryBrowser.children(of:folder); folderErrors[folder.id] = nil }
        catch { folderErrors[folder.id] = error.localizedDescription }
    }
    func openFolder(_ folder: BrowserFolder?) {
        currentFolder = folder; query.rootID = folder?.rootID; query.directory = folder?.path
        selection = []; assets = []; folders = []; total = 0; page = 0
        Task { await refresh(resetPage:true) }
    }
    func goUp() {
        guard let folder = currentFolder, let root = roots.first(where:{ $0.id == folder.rootID }) else { return }
        if folder.path == root.path { openFolder(nil) }
        else { openFolder(BrowserFolder(rootID:folder.rootID,path:folder.url.deletingLastPathComponent().path)) }
    }
    var canGoUp: Bool { currentFolder != nil }
    var pageCount: Int { max(1,(total + 299) / 300) }
    func showPage(_ delta: Int) {
        let next = min(pageCount - 1,max(0,page + delta))
        guard next != page else { return }
        page = next
        Task { await refresh() }
    }
    func zoomThumbnails(_ delta: Double) { thumbnailSize = min(240,max(130,thumbnailSize + delta)) }
    func clearSearchAndFilters() {
        query.search = ""; query.minimumRating = 0; query.flag = nil; query.label = nil; query.tag = nil
    }
    var filtersActive: Bool { query.minimumRating != 0 || query.flag != nil || query.label != nil || query.tag != nil }
    var selection: Set<String> = []
    var query = PhotoQuery()
    var total = 0
    var page = 0
    var error: String?
    var scanning = false
    var operating = false
    /// What the inspector is showing. Empty means it is closed; the count is what
    /// makes it a full-screen viewer or a comparison.
    var inspecting: [Asset] = []
    var inspectorFocus: String?
    @ObservationIgnored private let inspectorWindow = InspectorWindow()
    /// The inspected photos as the index currently has them, so a mark made in the
    /// inspector is on screen before the shutter of the next one.
    var inspected: [Asset] { inspecting.map { shown in assets.first { $0.id == shown.id } ?? shown } }
    /// View state the menu bar also drives, so every action has a keyboard entry point.
    var navigator: NavigatorMode = .folders
    /// The sidebar's stacked panels collapse independently of each other.
    var viewMode: ViewMode = .grid
    var histogramMode: HistogramMode = .rgb
    var infoExpanded = true
    var histogramExpanded = true
    var thumbnailSize: Double = 150
    var searchFocusRequest = 0
    let scanStatus = ScanStatus()
    let repository: PhotoRepository
    let thumbnails: ThumbnailService
    let markExport = PhotoMarkExport()
    let classifier = PhotoClassifier()
    @ObservationIgnored let exportService = PhotoExportService()
    var exporting = false
    /// The drawer's own state lives here rather than in the drawer, because the
    /// window toolbar carries the drawer's two actions — 返回 and 导出 — and a
    /// toolbar item has no way to reach a view's `@State`. It also survives the
    /// drawer closing, so a chosen output folder is still chosen next time.
    var exportSettings = ExportSettings()
    var exportOutput = Configuration()
    var exportDestination: URL?
    var exportStatus = ""
    var exportBusy = false
    var canExport: Bool { !exportBusy && exportDestination != nil && !selected.isEmpty }
    /// Watermarks worth keeping, by name. Loaded when the drawer opens rather than
    /// at launch: nothing outside exporting asks about them.
    var watermarkTemplates: [WatermarkTemplate] = []
    /// How many photos in the current scope carry each category.
    var tagCounts: [TagCount] = []
    let histograms: HistogramService
    let indexer: PhotoIndexer
    let fileOperations: PhotoFileOperations
    @ObservationIgnored private var access: [String:FolderAccess] = [:]
    @ObservationIgnored private var scanTask: Task<Void,Never>?
    @ObservationIgnored private var refreshGeneration = 0
    @ObservationIgnored private var lastProgressRefresh = Date.distantPast
    var selected: [Asset] { assets.filter { selection.contains($0.id) } }
    init() throws {
        let base = try FileManager.default.url(for:.applicationSupportDirectory,in:.userDomainMask,appropriateFor:nil,create:true).appendingPathComponent("XpixNative",isDirectory:true)
        repository = try PhotoRepository(url:base.appendingPathComponent("library.sqlite"))
        thumbnails = try ThumbnailService(directory:base.appendingPathComponent("Cache",isDirectory:true))
        // Counted from the grid's own cached previews, so no photo is decoded twice.
        histograms = HistogramService(provider:thumbnails)
        indexer = PhotoIndexer(repository:repository)
        fileOperations = PhotoFileOperations(repository:repository)
    }
    func start() async {
        do {
            roots = try await repository.roots()
            for root in roots {
                do {
                    let scope = try FolderAccess(root:root); access[root.id] = scope
                    var updated = root; updated.path = scope.url.path
                    if let bookmark = scope.refreshedBookmark { updated.bookmark = bookmark }
                    try await repository.updateRoot(updated)
                }
                catch { scanStatus.text = "部分目录不可访问，请连接磁盘或重新授权" }
            }
            roots = try await repository.roots()
            await refresh()
        } catch { self.error = error.localizedDescription }
    }
    /// A library-wide query belongs to no folder, so it drops both constraints and
    /// is the one scope that has something to show before a folder is chosen.
    private var request: PhotoQuery {
        var request = query
        if request.scope == .library { request.rootID = nil; request.directory = nil }
        return request
    }
    func refresh(resetPage: Bool = false) async {
        if resetPage { page = 0 }
        refreshGeneration += 1; let generation = refreshGeneration
        let request = request
        guard currentFolder != nil || request.scope == .library else {
            folders = rootFolders; assets = []; total = 0; selection = []; return
        }
        do {
            if let folder = currentFolder { await loadChildren(folder) }
            let result = try await repository.query(request,offset:page * 300,limit:300)
            guard generation == refreshGeneration else { return }
            folders = currentFolder.flatMap { folderChildren[$0.id] } ?? rootFolders
            total = result.total; assets = result.assets
            tagCounts = (try? await repository.tagCounts(request)) ?? []
            if !inspecting.isEmpty { inspecting = inspecting.map { shown in assets.first { $0.id == shown.id } ?? shown } }
            selection.formIntersection(Set(assets.map(\.id) + folders.map(\.id)))
        } catch { self.error = error.localizedDescription }
    }
    func addFolder() {
        guard !scanning && !operating else { return }
        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            do {
                let scoped = url.startAccessingSecurityScopedResource(); defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let root = try await repository.addRoot(url)
                access[root.id] = try FolderAccess(root:root)
                roots = try await repository.roots(); openFolder(BrowserFolder(rootID:root.id,path:access[root.id]!.url.path)); scan([root])
            } catch { self.error = error.localizedDescription }
        }
    }
    func restore(_ root: FolderRoot) {
        guard !scanning && !operating else { return }
        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.message = "重新选择 \(root.name) 所在目录"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            do {
                let scoped = url.startAccessingSecurityScopedResource(); defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                var updated = root; updated.path = url.path
                updated.bookmark = try url.bookmarkData(options:[.withSecurityScope],includingResourceValuesForKeys:nil,relativeTo:nil)
                try await repository.updateRoot(updated); access[root.id] = try FolderAccess(root:updated)
                roots = try await repository.roots(); folderChildren = [:]; openFolder(BrowserFolder(rootID:updated.id,path:access[updated.id]!.url.path)); scan([updated])
            } catch { self.error = error.localizedDescription }
        }
    }
    func remove(_ root: FolderRoot) {
        guard !scanning && !operating else { return }
        Task {
            do { try await repository.removeRoot(root.id); access[root.id] = nil; roots = try await repository.roots(); folderChildren = [:]; openFolder(nil) }
            catch { self.error = error.localizedDescription }
        }
    }
    func scan(_ folders: [FolderRoot]? = nil) {
        guard !scanning && !operating else { return }
        scanning = true; lastProgressRefresh = .distantPast
        let targets = folders ?? roots.filter { query.rootID == nil || $0.id == query.rootID }
        scanTask = Task {
            defer { scanning = false; scanTask = nil }
            do {
                for root in targets {
                    scanStatus.text = "正在扫描 \(root.name)…"
                    try await indexer.scan(root) { [weak self] progress in
                        await self?.updateProgress(progress)
                    }
                }
                let previousRoots = roots
                roots = try await repository.roots()
                if let folder = currentFolder,
                   let previous = previousRoots.first(where:{ $0.id == folder.rootID }),
                   let updated = roots.first(where:{ $0.id == folder.rootID }), previous.path != updated.path {
                    let suffix = String(folder.path.dropFirst(previous.path.count))
                    currentFolder = BrowserFolder(rootID:updated.id,path:updated.path + suffix)
                    query.directory = currentFolder?.path; folderChildren = [:]
                }
                await refresh(resetPage:true)
            } catch is CancellationError { scanStatus.text = "扫描已取消，已有标记保留"; await refresh() }
            catch { scanStatus.text = "扫描未完成"; self.error = error.localizedDescription; await refresh() }
        }
    }
    /// The indexer reports every 64 files. Re-querying the database and rebuilding the
    /// grid that often makes scrolling and thumbnail loading unusable during a scan, so
    /// the text updates at full rate while the grid refreshes at most once a second.
    private func updateProgress(_ p: ScanProgress) async {
        scanStatus.text = "\(p.complete ? "扫描完成" : "正在扫描")：发现 \(p.discovered)，已索引 \(p.indexed)\(p.failed > 0 ? "，失败 \(p.failed)" : "")"
        guard !p.complete else { return }
        let now = Date()
        guard now.timeIntervalSince(lastProgressRefresh) >= 1 else { return }
        lastProgressRefresh = now
        await refresh()
    }
    func cancelScan() { scanTask?.cancel() }
    func mark(ids explicitIDs: Set<String>? = nil, rating: Int? = nil, flag: Int? = nil, label: Int? = nil) {
        let ids = explicitIDs ?? Set(selected.map(\.id))
        guard !ids.isEmpty else { return }
        Task {
            do { try await repository.mark(ids:ids,rating:rating,flag:flag,label:label); await refresh() }
            catch { self.error = error.localizedDescription }
        }
    }
    @ObservationIgnored private var prefetch: Task<Void,Never>?
    /// Decodes the large preview of the photos either side of the one on screen,
    /// once it is up, so stepping to either shows it sharp from the first frame
    /// instead of sharpening in front of you. Moving on cancels what is still queued.
    func prefetchNeighbours(of asset: Asset) {
        prefetch?.cancel()
        guard let index = assets.firstIndex(where: { $0.id == asset.id }) else { return }
        let neighbours = [index + 1,index - 1].filter { assets.indices.contains($0) }.map { assets[$0] }
        let service = thumbnails
        prefetch = Task {
            for neighbour in neighbours { _ = try? await service.image(for:neighbour,pixels:4096,urgent:true) }
        }
    }
    func navigate(_ delta: Int) {
        guard !assets.isEmpty else { return }
        let anchor = inspecting.first?.id ?? selected.first?.id
        let current = assets.firstIndex { $0.id == anchor } ?? 0
        let asset = assets[min(max(0,current + delta),assets.count - 1)]
        selection = [asset.id]
        if !inspecting.isEmpty { inspecting = [asset]; inspectorFocus = asset.id }
    }
    /// Opens on the selection, or on the one photo that was asked for. Anything
    /// beyond the first four is kept in the count but not put on screen: a fifth
    /// column leaves every photo too narrow to judge.
    func inspect(_ asset: Asset? = nil) {
        if let asset {
            if !selection.contains(asset.id) { selection = [asset.id] }
            inspecting = selection.count > 1 ? selected : [asset]
        } else {
            inspecting = selected.isEmpty ? Array(assets.prefix(1)) : selected
        }
        guard !inspecting.isEmpty else { return }
        inspectorFocus = inspecting.first?.id
        inspectorWindow.show(self)
    }
    func closeInspector() {
        guard !inspecting.isEmpty else { return }
        inspecting = []; inspectorFocus = nil
        inspectorWindow.close()
    }
    /// Marks go to the focused photo alone — comparing two frames is how you
    /// decide which one of them to rate.
    func markInspected(rating: Int? = nil,flag: Int? = nil,label: Int? = nil) {
        guard let id = inspectorFocus ?? inspecting.first?.id else { return }
        mark(ids:[id],rating:rating,flag:flag,label:label)
    }
    /// The inspector's own keys. They match the grid's, so muscle memory carries
    /// across: the difference is that arrows move the focus when several photos
    /// are being compared, and move through the folder when one is.
    func handleInspectorKey(_ event: NSEvent) -> Bool {
        let key = event.charactersIgnoringModifiers?.lowercased()
        if event.keyCode == 53 || key == " " { closeInspector(); return true }
        guard event.modifierFlags.intersection([.command,.control,.option]).isEmpty else { return false }
        switch event.keyCode {
        case 123,126: moveFocus(-1); return true
        case 124,125: moveFocus(1); return true
        default: break
        }
        switch key {
        case "0","1","2","3","4","5": markInspected(rating:Int(key!)!); return true
        case "p": markInspected(flag:1); return true
        case "x": markInspected(flag:-1); return true
        case "u": markInspected(flag:0); return true
        default: return false
        }
    }
    private func moveFocus(_ delta: Int) {
        guard inspecting.count > 1 else { navigate(delta); return }
        let shown = Array(inspecting.prefix(4))
        let current = shown.firstIndex { $0.id == inspectorFocus } ?? 0
        let next = shown[min(max(0,current + delta),shown.count - 1)]
        inspectorFocus = next.id
    }
    func rename(_ asset: Asset) {
        guard !scanning && !operating else { return }
        let alert = NSAlert(); alert.messageText = "重命名文件"; alert.addButton(withTitle:"重命名"); alert.addButton(withTitle:"取消")
        let field = NSTextField(string:asset.name); field.frame = NSRect(x:0,y:0,width:320,height:24); alert.accessoryView = field
        guard alert.runModal() == .alertFirstButtonReturn, !field.stringValue.isEmpty, !field.stringValue.contains("/"), field.stringValue != ".", field.stringValue != ".." else { return }
        guard let root = roots.first(where: { $0.id == asset.rootID }) else { return }
        let destination = asset.url.deletingLastPathComponent().appendingPathComponent(field.stringValue)
        performFileOperation { try await self.fileOperations.move(asset,to:destination,root:root) }
    }
    func moveSelected() {
        guard !scanning && !operating else { return }
        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        guard let root = roots.first(where: { destination.path == $0.path || destination.path.hasPrefix($0.path + "/") }) else {
            error = "请先将目标目录添加到资料库，以便移动后继续保留照片标记"; return
        }
        let items = selected
        performFileOperation {
            let scope = destination.startAccessingSecurityScopedResource(); defer { if scope { destination.stopAccessingSecurityScopedResource() } }
            for asset in items { try await self.fileOperations.move(asset,to:destination.appendingPathComponent(asset.name),root:root) }
        }
    }

    /// The selection if there is one, otherwise everything the current query
    /// matches — what is on screen is only the first page of it.
    private func exportTargets() async throws -> [Asset] {
        if !selected.isEmpty { return selected }
        let request = request
        var all: [Asset] = []
        while true {
            let page = try await repository.query(request,offset:all.count,limit:1000)
            all += page.assets
            if page.assets.isEmpty || all.count >= page.total { break }
        }
        return all
    }
    /// One-way: the marks are written out as sidecars so other tools can read them.
    /// Nothing is read back and no original is touched.
    func exportMarks() {
        guard !scanning && !operating else { return }
        operating = true
        Task {
            defer { operating = false }
            do {
                let marked = try await exportTargets().filter(PhotoMarkExport.carriesMarks)
                guard !marked.isEmpty else { error = "所选范围内没有带标记的照片"; return }
                let alert = NSAlert()
                alert.messageText = "为 \(marked.count) 张照片写入 XMP 边车文件？"
                alert.informativeText = "边车与原文件同名、扩展名为 .xmp，写在原文件旁边。原文件不会被修改；同名的已有边车会被覆盖。"
                alert.addButton(withTitle:"写入"); alert.addButton(withTitle:"取消")
                guard alert.runModal() == .alertFirstButtonReturn else { return }
                scanStatus.text = "正在写入 XMP…"
                let report = await markExport.export(marked) { [weak self] done,total in
                    await MainActor.run { self?.scanStatus.text = "正在写入 XMP：\(done)/\(total)" }
                }
                scanStatus.text = "已写入 \(report.written) 个 XMP 边车文件"
                if !report.failures.isEmpty {
                    error = "部分文件未写入：\n" + report.failures.prefix(5).joined(separator:"\n")
                }
            } catch { self.error = error.localizedDescription }
        }
    }
    /// Classifies everything the current scope matches, not just the page on
    /// screen, and reuses the scan's progress and cancel button — it is the same
    /// kind of long pass over the library.
    func classify() {
        guard !scanning && !operating else { return }
        scanning = true; scanStatus.text = "正在分类…"
        scanTask = Task {
            defer { scanning = false; scanTask = nil }
            do {
                let targets = try await exportTargets()
                var pending: [String:Set<String>] = [:]
                var done = 0
                for asset in targets {
                    if Task.isCancelled { break }
                    done += 1
                    guard !asset.missing else { continue }
                    // The 512 px preview is what the grid already cached.
                    guard let image = try? await thumbnails.image(for:asset,pixels:512) else { continue }
                    pending[asset.id] = (try? await classifier.categories(for:image)) ?? []
                    if pending.count >= 200 { try await repository.setTags(pending); pending = [:] }
                    if done % 20 == 0 { scanStatus.text = "正在分类：\(done)/\(targets.count)" }
                }
                if !pending.isEmpty { try await repository.setTags(pending) }
                scanStatus.text = Task.isCancelled ? "分类已取消，已完成的部分保留" : "分类完成：\(done) 张"
                await refresh()
            } catch { scanStatus.text = "分类未完成"; self.error = error.localizedDescription }
        }
    }
    /// The export settings live beside the index, in the app's own container, in
    /// the CLI's TOML format: one file describes both, and the CLI's parser simply
    /// ignores the `[export]` section the app adds. Written on first read so there
    /// is something to open rather than a path to create by hand.
    private var exportConfigurationURL: URL {
        let base = (try? FileManager.default.url(for:.applicationSupportDirectory,in:.userDomainMask,appropriateFor:nil,create:true))
            ?? URL(fileURLWithPath:NSTemporaryDirectory())
        return base.appendingPathComponent("XpixNative",isDirectory:true).appendingPathComponent("export.toml")
    }
    func exportConfiguration() -> (ExportSettings,Configuration) {
        let url = exportConfigurationURL
        if !FileManager.default.fileExists(atPath:url.path) {
            try? FileManager.default.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
            try? ExportSettings.template.write(to:url,atomically:true,encoding:.utf8)
        }
        let text = (try? String(contentsOf:url,encoding:.utf8)) ?? ExportSettings.template
        return (ExportSettings.parse(text),(try? Configuration.parse(text)) ?? Configuration())
    }
    func beginExport() {
        guard !selection.isEmpty && !scanning && !operating else { return }
        // Last run's "已导出 N 张" is not this run's news.
        exportStatus = ""
        withAnimation(.smooth(duration:0.25)) { exporting = true }
    }
    /// Leaving is refused mid-export: the drawer is where the progress is shown.
    func closeExport() {
        guard !exportBusy else { return }
        withAnimation(.smooth(duration:0.25)) { exporting = false }
    }
    func chooseExportDestination() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.message = "选择导出目录"
        guard panel.runModal() == .OK else { return }
        exportDestination = panel.url
    }
    /// Writes the selection out with the settings the drawer is showing.
    func runExport() {
        guard let destination = exportDestination, !exportBusy else { return }
        let targets = selected
        guard !targets.isEmpty else { return }
        exportBusy = true; exportStatus = "正在导出…"
        Task {
            // The panel's grant is what lets a sandboxed app write here at all.
            let scoped = destination.startAccessingSecurityScopedResource()
            defer { if scoped { destination.stopAccessingSecurityScopedResource() } }
            // The outer Task already holds the model for its own duration, so the
            // progress callback holds it too rather than pretending otherwise.
            let report = await exportService.export(targets,settings:exportSettings,configuration:exportOutput,
                                                    to:destination) { done,total in
                await MainActor.run { self.exportStatus = "正在导出：\(done)/\(total)" }
            }
            exportBusy = false
            exportStatus = "已导出 \(report.written) 张"
            if report.failures.isEmpty { withAnimation(.smooth(duration:0.25)) { exporting = false } }
            else { error = "部分照片未导出：\n" + report.failures.prefix(5).joined(separator:"\n") }
        }
    }
    /// The settings are edited in the drawer now, so the app has to write the file
    /// it reads — and write it in a form the CLI still parses. The `[export]`
    /// section is the app's, the other two are `Configuration`'s own
    /// serialisation, so neither program has to understand the other's keys.
    var exportDocument: String { exportSettings.document(configuration:exportOutput.toml) }
    func saveExportConfiguration() {
        let url = exportConfigurationURL
        try? FileManager.default.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
        try? exportDocument.write(to:url,atomically:true,encoding:.utf8)
    }
    private var watermarkTemplatesURL: URL {
        exportConfigurationURL.deletingLastPathComponent().appendingPathComponent("watermarks.json")
    }
    func loadWatermarkTemplates() {
        watermarkTemplates = WatermarkTemplateStore.load(watermarkTemplatesURL)
    }
    /// The watermark as it stands, under a name.
    func watermarkTemplate(named name: String) -> WatermarkTemplate {
        let mark = exportOutput.watermark
        return WatermarkTemplate(
            name:name,text:exportSettings.watermark,fontName:mark.fontName,fontSize:mark.fontSize,
            color:mark.color,opacity:mark.opacity,position:mark.position,margin:mark.margin,
            offsetX:mark.offsetX,offsetY:mark.offsetY,plate:mark.plate,plateColor:mark.plateColor,
            plateOpacity:mark.plateOpacity,platePadding:mark.platePadding,plateRadius:mark.plateRadius)
    }
    func storeWatermarkTemplate(named name: String) {
        let trimmed = name.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        watermarkTemplates = WatermarkTemplateStore.adding(watermarkTemplate(named:trimmed),
                                                           to:watermarkTemplates)
        persistWatermarkTemplates()
    }
    func deleteWatermarkTemplate(_ template: WatermarkTemplate) {
        watermarkTemplates.removeAll { $0.name == template.name }
        persistWatermarkTemplates()
    }
    /// Applying is one edit, not fifteen: the settings and the styling change
    /// together, so the preview and the saved file never show half a template.
    func apply(_ template: WatermarkTemplate) {
        exportSettings.watermarkEnabled = true
        exportSettings.watermark = template.text
        exportOutput.watermark.fontName = template.fontName
        exportOutput.watermark.fontSize = template.fontSize
        exportOutput.watermark.color = template.color
        exportOutput.watermark.opacity = template.opacity
        exportOutput.watermark.position = template.position
        exportOutput.watermark.margin = template.margin
        exportOutput.watermark.offsetX = template.offsetX
        exportOutput.watermark.offsetY = template.offsetY
        exportOutput.watermark.plate = template.plate
        exportOutput.watermark.plateColor = template.plateColor
        exportOutput.watermark.plateOpacity = template.plateOpacity
        exportOutput.watermark.platePadding = template.platePadding
        exportOutput.watermark.plateRadius = template.plateRadius
    }
    private func persistWatermarkTemplates() {
        do { try WatermarkTemplateStore.save(watermarkTemplates,to:watermarkTemplatesURL) }
        catch { self.error = "水印模版未能保存：\(error.localizedDescription)" }
    }
    func revealExportConfiguration() {
        saveExportConfiguration()
        NSWorkspace.shared.activateFileViewerSelecting([exportConfigurationURL])
    }
    func trashSelected() {
        guard !scanning && !operating else { return }
        let items = selected; guard !items.isEmpty else { return }
        let alert = NSAlert(); alert.messageText = "将 \(items.count) 个原文件移到废纸篓？"; alert.informativeText = "照片会从资料库中移除，评分、标记和缓存的预览一并删除。可以从废纸篓放回原处后重新扫描，但标记不会恢复。"; alert.addButton(withTitle:"移到废纸篓"); alert.addButton(withTitle:"取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        performFileOperation {
            // One at a time, so a failure part-way leaves the ones already trashed
            // off screen and out of the index, and the rest untouched.
            for asset in items {
                try await self.fileOperations.trash(asset)
                await self.thumbnails.evict(asset)
                self.assets.removeAll { $0.id == asset.id }
                self.selection.remove(asset.id)
                let wasInspecting = !self.inspecting.isEmpty
                self.inspecting.removeAll { $0.id == asset.id }
                if wasInspecting && self.inspecting.isEmpty { self.closeInspector() }
                self.total = max(0,self.total - 1)
            }
        }
    }
    private func performFileOperation(_ operation: @escaping () async throws -> Void) {
        guard !scanning && !operating else { return }
        operating = true; scanStatus.text = "正在处理文件…"
        Task {
            do { try await operation() } catch { self.error = error.localizedDescription }
            operating = false; scan(roots)
        }
    }
}
