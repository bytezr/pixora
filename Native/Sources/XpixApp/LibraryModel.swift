import SwiftUI
import AppKit
import Observation
import PhotoLibrary
import PhotoWorkflow
import XpixConfig
import XpixCore

/// The sidebar shows one of four mutually exclusive modes; a single enum keeps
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

/// Luminance uses the photo's Rec. 709 luma; RGB overlays the three colour channels.
enum HistogramMode: String, CaseIterable, Identifiable {
    case luminance, rgb
    var id: String { rawValue }
    var title: String { switch self { case .luminance: "亮度"; case .rgb: "RGB" } }
    var channels: [HistogramChannel] { switch self { case .luminance: [.luma]; case .rgb: [.red,.green,.blue] } }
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
    var usesFilmstripSizing: Bool { editing || viewMode == .gallery }
    var activeThumbnailSize: Double { usesFilmstripSizing ? filmstripThumbnailSize : thumbnailSize }
    func zoomThumbnails(_ delta: Double) {
        if usesFilmstripSizing { filmstripThumbnailSize = min(240,max(130,filmstripThumbnailSize + delta)) }
        else { thumbnailSize = min(240,max(130,thumbnailSize + delta)) }
    }
    func clearSearchAndFilters() {
        query.search = ""; clearFilters()
    }
    func clearFilters() {
        query.minimumRating = 0; query.flag = nil; query.label = nil; query.tag = nil; query.availability = .all; query.exposure = .all
        query.camera = ""; query.lens = ""; query.format = nil; query.captureDateFrom = nil; query.captureDateThrough = nil
    }
    var filtersActive: Bool {
        query.minimumRating != 0 || query.flag != nil || query.label != nil || query.tag != nil || query.availability != .all || query.exposure != .all
            || !query.camera.isEmpty || !query.lens.isEmpty || query.format != nil || query.captureDateFrom != nil || query.captureDateThrough != nil
    }
    var gridCurrentID: String?
    var gridFocusRequest = 0
    var currentPhoto: Asset? {
        if let gridCurrentID, selection.contains(gridCurrentID),
           let current = assets.first(where:{ $0.id == gridCurrentID }) { return current }
        return assets.first { selection.contains($0.id) }
    }
    var selection: Set<String> = [] {
        didSet {
            if let gridCurrentID, !selection.contains(gridCurrentID) { self.gridCurrentID = nil }
            selectedSnapshots = selectedSnapshots.filter { selection.contains($0.key) }
            for asset in assets where selection.contains(asset.id) { selectedSnapshots[asset.id] = asset }
        }
    }
    private var selectedSnapshots: [String:Asset] = [:]
    var query = PhotoQuery()
    var total = 0
    var page = 0
    private var loadedPage = 0
    private var navigatingPage = false
    var error: String?
    var scanning = false
    var operating = false
    private var ready = false
    private var pendingWrites = 0
    var canMaintainLibrary: Bool { ready && !scanning && !operating && !editing && !exporting && pendingWrites == 0 }
    var canCancelFileOperation = false
    @ObservationIgnored private var fileOperationTask: Task<Void,Never>?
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
    var filmstripThumbnailSize: Double = 130
    /// Two filename lines, section padding and space for the horizontal scroller.
    var filmstripHeight: CGFloat { filmstripThumbnailSize + 44 + 16 + 16 }
    var searchFocusRequest = 0
    var keywordFocusRequest = 0
    let scanStatus = ScanStatus()
    var scanIssues: [ScanIssue] = []
    var scanFailureCount = 0
    var scanDiagnostics: ScanReport?
    let repository: PhotoRepository
    @ObservationIgnored let commands: PhotoCommandService
    let thumbnails: AssetPreviewService
    let originalThumbnails: ThumbnailService
    var versionChoice: AssetVersionChoice = .current
    let markExport = PhotoMarkExport()
    let classifier = PhotoClassifier()
    @ObservationIgnored let exportService: PhotoExportService
    @ObservationIgnored let renderPerformance = RenderPerformance()
    enum Workspace: Equatable { case browsing, editing, exporting(returnToEditor: Bool) }
    private var workspace: Workspace = .browsing
    var exporting: Bool { if case .exporting = workspace { return true }; return false }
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
    /// The edit drawer, shaped like the export one and for the same reason kept
    /// here: its 返回 and 存储副本 are the window toolbar's buttons.
    var editing: Bool { workspace == .editing }
    var editingAsset: Asset?
    /// The edit on screen. Only numbers are kept while editing — the preview is
    /// rendered from a cached image — and a copy is written only on 存储副本.
    var grade = ColorGrade()
    var editBusy = false
    var editStatus = ""
    /// How the edit is shown against the original. Here, not in the drawer,
    /// because the menu that picks it is in the window toolbar; kept across
    /// sessions, since whoever likes a split view likes it every time.
    var editComparison: EditComparison = .off
    /// The toolbar's view toggles while editing: thirds over the photo, and the
    /// clipped highlights and shadows painted red and blue.
    var editGuides = false
    var editClipWarning = false
    /// Mask tools operate on the finished photo, separately from transform mode.
    var editMasking = false
    @ObservationIgnored let editSession = EditSession(directory:FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0]
        .appendingPathComponent("XpixNative/Edits",isDirectory:true))
    @ObservationIgnored private var editRestoredID: String?
    @ObservationIgnored private var editLoadGeneration = 0
    @ObservationIgnored private var editRevision = 0
    /// The whole photo is shown while crop, angle, turns and mirror are edited.
    var editTransforming = false
    var cropAspect: CropAspect = .free
    /// Fixed ratios the other way up — 2:3 instead of 3:2.
    var cropPortrait = false
    func rotateEdit(clockwise: Bool) { grade.rotate(clockwise:clockwise) }
    func mirrorEdit() { grade.mirror() }
    /// The photo's frame as it came: no turn, flip, angle or crop.
    func resetTransform() {
        grade.quarterTurns = 0; grade.mirrored = false; grade.angle = 0; grade.crop = .full
        cropAspect = .free
    }
    /// The histogram of the edit as it stands, for the sidebar to show instead of
    /// the original's while editing. Nil until the first render.
    var editHistogram: Histogram?
    /// The edit drawer's last rendered frame, which 导出 carries into the export drawer.
    @ObservationIgnored private var editFrame: EditPreview?
    var editPreview: CGImage? {
        guard let asset = editingAsset else { return nil }
        return editFrame?.image(for:asset,grade:grade)
    }
    func acceptEditPreview(_ result: EditRenderer.Result) {
        guard result.cropped, let asset = editingAsset, result.source == SourceRevision(asset) else { return }
        editFrame = EditPreview(asset:asset,grade:result.grade,image:result.preview)
    }
    /// The export drawer was opened from the edit drawer. Leaving it then goes back
    /// to editing, and the two drawers move like pages pushed and popped: editing
    /// leaves to the left as exporting comes in from the right, and back.
    var exportFromEdit = false
    @ObservationIgnored let editService = PhotoEditService()
    var canSaveEdit: Bool { !editBusy && editingAsset != nil && editRestoredID == editingAsset?.id && !grade.isNeutral }
    /// Watermarks worth keeping, by name. Loaded when the drawer opens rather than
    /// at launch: nothing outside exporting asks about them.
    var watermarkTemplates: [WatermarkTemplate] = []
    /// How many photos in the current scope carry each category.
    var tagCounts: [TagCount] = []
    let histograms: HistogramService
    let indexer: PhotoIndexer
    let fileOperations: PhotoFileOperations
    @ObservationIgnored let libraryBackup: LibraryBackup
    @ObservationIgnored let libraryRelink: LibraryRelinkService
    @ObservationIgnored private var access: [String:FolderAccess] = [:]
    @ObservationIgnored private var scanTask: Task<Void,Never>?
    @ObservationIgnored private var refreshGeneration = 0
    @ObservationIgnored private var lastProgressRefresh = Date.distantPast
    var selected: [Asset] { selectedSnapshots.values.sorted { ($0.name,$0.id) < ($1.name,$1.id) } }
    var hasSelectedPhotos: Bool { !selectedSnapshots.isEmpty }
    var selectedPhotoIDs: Set<String> { Set(selectedSnapshots.keys) }
    var visibleSelected: [Asset] { assets.filter { selection.contains($0.id) } }
    var selectedOnOtherPages: Int { selected.count - visibleSelected.count }
    func selectAllInScope() {
        guard canMaintainLibrary else { return }
        let captured = request
        operating = true
        Task {
            defer { operating = false }
            do {
                let ids = try await repository.matchingAssetIDs(captured)
                let values = try await repository.selectionAssets(ids:ids,matching:captured)
                guard captured == request else { return }
                selectedSnapshots = Dictionary(values.map { ($0.id,$0) },uniquingKeysWith:{ _,new in new })
                selection = Set(values.map(\.id))
            } catch { self.error = error.localizedDescription }
        }
    }
    init() throws {
        let base = try FileManager.default.url(for:.applicationSupportDirectory,in:.userDomainMask,appropriateFor:nil,create:true).appendingPathComponent("XpixNative",isDirectory:true)
        repository = try PhotoRepository(url:base.appendingPathComponent("library.sqlite"))
        libraryBackup = LibraryBackup(directory:base,repository:repository)
        libraryRelink = LibraryRelinkService(repository:repository,edits:editSession)
        originalThumbnails = try ThumbnailService(directory:base.appendingPathComponent("Cache",isDirectory:true))
        thumbnails = AssetPreviewService(originals:originalThumbnails,session:editSession)
        exportService = PhotoExportService(versions:thumbnails,performance:renderPerformance)
        commands = PhotoCommandService(repository:repository,edits:editSession,copies:editService,
                                       exports:exportService,marks:markExport,performance:renderPerformance)
        // Counted from the grid's own cached previews, so no photo is decoded twice.
        histograms = HistogramService(provider:thumbnails)
        indexer = PhotoIndexer(repository:repository)
        fileOperations = PhotoFileOperations(repository:repository)
    }
    func start() async {
        guard !ready, !operating else { return }
        operating = true
        defer { operating = false }
        do {
            try await libraryBackup.recoverInterruptedRestore()
            try await reloadRoots()
            ready = true
            await refresh()
        } catch { self.error = error.localizedDescription }
    }
    private func reloadRoots() async throws {
        access = [:]
        roots = try await repository.roots()
        for root in roots {
            do {
                let scope = try FolderAccess(root:root); access[root.id] = scope
                var updated = root; updated.path = scope.url.path
                if let bookmark = scope.refreshedBookmark { updated.bookmark = bookmark }
                try await repository.updateRoot(updated)
            } catch { scanStatus.text = "部分目录不可访问，请连接磁盘或重新授权" }
        }
        roots = try await repository.roots()
    }
    func backupLibrary() {
        guard canMaintainLibrary else { return }
        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false
        panel.message = "选择备份保存位置。备份包含索引、标记、编辑记录和设置，不包含原始照片。"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        let name = "Pixora-\(Date().formatted(.iso8601.year().month().day().dateSeparator(.dash)))-\(UUID().uuidString.prefix(8)).pixorabackup"
        let destination = folder.appendingPathComponent(name,isDirectory:true)
        operating = true; scanStatus.text = "正在备份资料库…"
        Task {
            defer { operating = false }
            let scoped = folder.startAccessingSecurityScopedResource()
            defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
            do {
                try await libraryBackup.create(at:destination)
                scanStatus.text = "资料库备份完成（不含原始照片）"
                NSWorkspace.shared.activateFileViewerSelecting([destination])
            } catch { scanStatus.text = "备份未完成"; self.error = error.localizedDescription }
        }
    }
    func restoreLibrary() {
        guard canMaintainLibrary else { return }
        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false
        panel.treatsFilePackagesAsDirectories = true; panel.message = "选择完整的 Pixora 备份目录"
        guard panel.runModal() == .OK, let source = panel.url else { return }
        operating = true; scanStatus.text = "正在检查备份…"
        Task {
            defer { operating = false }
            let scoped = source.startAccessingSecurityScopedResource()
            defer { if scoped { source.stopAccessingSecurityScopedResource() } }
            do {
                let summary = try await libraryBackup.inspect(source)
                let alert = NSAlert(); alert.messageText = "恢复资料库备份？"
                alert.informativeText = "备份时间：\(summary.created.formatted(date:.abbreviated,time:.shortened))。恢复将替换当前索引、标记、编辑记录和导出设置，原始照片不受影响。当前资料库会先自动备份；恢复后可能需要重新授权照片目录。"
                alert.addButton(withTitle:"恢复"); alert.addButton(withTitle:"取消")
                guard alert.runModal() == .alertFirstButtonReturn else { scanStatus.text = "恢复已取消"; return }
                closeInspector(); prefetch?.cancel(); refreshGeneration += 1
                scanStatus.text = "正在恢复资料库…"
                let rollback = try await libraryBackup.restore(from:source)
                await editSession.reset(); await thumbnails.clear()
                folderChildren = [:]; folderErrors = [:]; selection = []; assets = []; inspecting = []
                currentFolder = nil; query = PhotoQuery(); query.scope = .library
                editingAsset = nil; editRestoredID = nil; editLoadGeneration += 1; editFrame = nil
                grade = ColorGrade(); editStatus = ""; exportStatus = ""
                (exportSettings,exportOutput) = exportConfiguration(); loadWatermarkTemplates()
                try await reloadRoots()
                await refresh(resetPage:true)
                scanStatus.text = "资料库已恢复；恢复前副本：\(rollback.lastPathComponent)"
            } catch {
                let message = error.localizedDescription
                ready = false
                do {
                    try await libraryBackup.recoverInterruptedRestore()
                    await editSession.reset(); await thumbnails.clear()
                    folderChildren = [:]; selection = []; currentFolder = nil
                    query = PhotoQuery(); query.scope = .library
                    (exportSettings,exportOutput) = exportConfiguration(); loadWatermarkTemplates()
                    try await reloadRoots(); ready = true; await refresh(resetPage:true)
                    scanStatus.text = "恢复未完成，当前资料库已保留"
                } catch { scanStatus.text = "恢复与回滚未完成，请重新启动后重试" }
                self.error = message
            }
        }
    }
    /// A library-wide query belongs to no folder, so it drops both constraints and
    /// is the one scope that has something to show before a folder is chosen.
    private var request: PhotoQuery {
        var request = query
        if request.scope == .library { request.rootID = nil; request.directory = nil }
        return request
    }
    func refresh(resetPage: Bool = false) async {
        guard ready else { return }
        if resetPage { page = 0 }
        refreshGeneration += 1; let generation = refreshGeneration
        let request = request
        let requestedPage = page
        guard currentFolder != nil || request.scope == .library else {
            folders = rootFolders; assets = []; total = 0; selection = []; tagCounts = []; return
        }
        do {
            if let folder = currentFolder { await loadChildren(folder) }
            guard case .page(let result) = try await commands.execute(.query(request,offset:page * 300,limit:300)) else {
                throw XpixError("照片查询没有返回分页结果")
            }
            guard generation == refreshGeneration, request == self.request, requestedPage == page else { return }
            folders = currentFolder.flatMap { folderChildren[$0.id] } ?? rootFolders
            let versioned = await thumbnails.versions(of:result.assets,choice:versionChoice)
            guard generation == refreshGeneration, request == self.request, requestedPage == page else { return }
            total = result.total; assets = versioned; loadedPage = requestedPage
            let counts = try await repository.tagCounts(request)
            guard generation == refreshGeneration, request == self.request, requestedPage == page else { return }
            tagCounts = counts
            if !inspecting.isEmpty { inspecting = inspecting.map { shown in assets.first { $0.id == shown.id } ?? shown } }
            let selectedRecords = try await repository.selectionAssets(ids:selection,matching:request)
            guard generation == refreshGeneration, request == self.request, requestedPage == page else { return }
            selectedSnapshots = Dictionary(selectedRecords.map { ($0.id,$0) },uniquingKeysWith:{ _,new in new })
            selection.formIntersection(Set(selectedRecords.map(\.id) + folders.map(\.id)))
        } catch { self.error = error.localizedDescription }
    }
    func addFolder() {
        guard canMaintainLibrary else { return }
        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        addFolders([url])
    }
    /// Folders chosen in the panel or dropped on the window. A drop grants the
    /// sandbox the same access the panel does, so both take one path. Adding a
    /// folder already in the library just opens it; the first one added is
    /// opened and all of them are scanned.
    func addFolders(_ urls: [URL]) {
        guard canMaintainLibrary, !urls.isEmpty else { return }
        operating = true
        Task {
            defer { operating = false }
            var added: [FolderRoot] = []
            var failures: [String] = []
            for url in urls {
                do {
                    let scoped = url.startAccessingSecurityScopedResource(); defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    let root = try await repository.addRoot(url)
                    access[root.id] = try FolderAccess(root:root)
                    added.append(root)
                } catch { failures.append("\(url.lastPathComponent)：\(error.localizedDescription)") }
            }
            if !failures.isEmpty { self.error = failures.joined(separator:"\n") }
            guard let first = added.first, let scope = access[first.id] else { return }
            do { roots = try await repository.roots() } catch { self.error = error.localizedDescription; return }
            openFolder(BrowserFolder(rootID:first.id,path:scope.url.path)); operating = false; scan(added)
        }
    }
    func restore(_ root: FolderRoot) {
        guard canMaintainLibrary else { return }
        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.message = "重新选择 \(root.name) 所在目录"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        operating = true
        Task {
            defer { operating = false }
            do {
                let scoped = url.startAccessingSecurityScopedResource(); defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                var updated = root; updated.path = url.path
                updated.bookmark = try url.bookmarkData(options:[.withSecurityScope],includingResourceValuesForKeys:nil,relativeTo:nil)
                try await repository.updateRoot(updated); access[root.id] = try FolderAccess(root:updated)
                roots = try await repository.roots(); folderChildren = [:]; openFolder(BrowserFolder(rootID:updated.id,path:access[updated.id]!.url.path)); operating = false; scan([updated])
            } catch { self.error = error.localizedDescription }
        }
    }
    func remove(_ root: FolderRoot) {
        guard canMaintainLibrary else { return }
        operating = true
        Task {
            defer { operating = false }
            do { try await repository.removeRoot(root.id); access[root.id] = nil; roots = try await repository.roots(); folderChildren = [:]; openFolder(nil) }
            catch { self.error = error.localizedDescription }
        }
    }
    func scan(_ folders: [FolderRoot]? = nil, rereadMetadata: Bool = false) {
        guard ready, !scanning && !operating else { return }
        scanIssues = []; scanFailureCount = 0
        scanning = true; lastProgressRefresh = .distantPast
        let targets = folders ?? roots.filter { query.rootID == nil || $0.id == query.rootID }
        scanTask = Task {
            defer { scanning = false; scanTask = nil }
            do {
                for root in targets {
                    scanStatus.text = "正在扫描 \(root.name)…"
                    do {
                        try await indexer.scan(root,rereadMetadata:rereadMetadata) { [weak self] progress in
                            await self?.updateProgress(progress)
                        }
                    } catch {
                        appendScanReport(await indexer.lastReport)
                        throw error
                    }
                    appendScanReport(await indexer.lastReport)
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
                if scanFailureCount > 0 { scanStatus.text = "扫描完成，\(scanFailureCount) 项未能读取；可查看详情并重试" }
            } catch is CancellationError { scanStatus.text = "扫描已取消，已有标记保留"; await refresh() }
            catch { scanStatus.text = "扫描未完成"; self.error = error.localizedDescription; await refresh() }
        }
    }
    /// The indexer reports every 64 files. Re-querying the database and rebuilding the
    /// grid that often makes scrolling and thumbnail loading unusable during a scan, so
    /// the text updates at full rate while the grid refreshes at most once a second.
    private func updateProgress(_ p: ScanProgress) async {
        scanStatus.text = "\(p.complete ? "扫描完成" : "正在扫描")：发现 \(p.discovered)，已索引 \(p.indexed)\(p.reused > 0 ? "，复用信息 \(p.reused)" : "")\(p.failed > 0 ? "，失败 \(p.failed)" : "")"
        guard !p.complete else { return }
        let now = Date()
        guard now.timeIntervalSince(lastProgressRefresh) >= 1 else { return }
        lastProgressRefresh = now
        await refresh()
    }
    func cancelScan() { scanTask?.cancel() }
    var canAnalyzeExposure: Bool {
        canMaintainLibrary && !roots.isEmpty && (currentFolder != nil || query.scope == .library) && query.availability != .missing
    }
    func analyzeExposure() {
        guard canAnalyzeExposure else { return }
        let scope = request
        scanning = true; scanStatus.text = "正在分析曝光…"
        scanTask = Task {
            defer { scanning = false; scanTask = nil }
            do {
                let report = try await ExposureAnalysis.run(matching:scope,repository:repository,originals:originalThumbnails) { report in
                    await MainActor.run { self.scanStatus.text = "正在分析曝光 \(report.processed)/\(report.total)" }
                }
                let title = Task.isCancelled ? "曝光分析已取消" : "曝光分析完成"
                scanStatus.text = "\(title)，新增 \(report.saved) 张" + (report.failed == 0 ? "" : "，\(report.failed) 张未能读取")
            } catch {
                scanStatus.text = "曝光分析未完成"
                self.error = error.localizedDescription
            }
            // A cancelled pass still committed its last batch. Give the query a
            // fresh task so the command service can show those results.
            await Task { await refresh(resetPage:query.exposure != .all) }.value
        }
    }
    private func appendScanReport(_ report: ScanReport) {
        scanFailureCount += report.failed
        scanIssues += report.issues.prefix(max(0,1000 - scanIssues.count))
    }
    func showScanDiagnostics() {
        var report = ScanReport(); report.issues = scanIssues; report.failed = scanFailureCount
        scanDiagnostics = report
    }
    func retryFailedFiles() {
        guard canMaintainLibrary else { return }
        let issues = scanIssues.filter { $0.kind == .file }
        guard !issues.isEmpty else { return }
        scanning = true; scanStatus.text = "正在重试失败文件…"
        let targets = roots
        scanTask = Task {
            defer { scanning = false; scanTask = nil }
            var cancelled = false
            do { try await indexer.retry(issues,roots:targets) { [weak self] progress in await self?.updateProgress(progress) } }
            catch is CancellationError { cancelled = true }
            catch { self.error = error.localizedDescription }
            let report = await indexer.lastReport
            let latest = Dictionary(report.issues.map { ($0.id,$0) },uniquingKeysWith:{ _,new in new })
            scanIssues = scanIssues.filter { !report.resolvedIssueIDs.contains($0.id) }.map { latest[$0.id] ?? $0 }
            scanFailureCount = max(0,scanFailureCount - report.resolvedIssueIDs.count)
            await refresh()
            scanStatus.text = "\(cancelled ? "重试已取消" : "重试完成")，恢复 \(report.resolvedIssueIDs.count) 项，仍有 \(scanFailureCount) 项未能读取"
        }
    }
    func mark(ids explicitIDs: Set<String>? = nil, rating: Int? = nil, flag: Int? = nil, label: Int? = nil) {
        guard ready, !operating else { return }
        let ids = explicitIDs ?? Set(selected.map(\.id))
        guard !ids.isEmpty else { return }
        pendingWrites += 1
        Task {
            defer { pendingWrites -= 1 }
            do { try await commands.execute(.mark(ids:ids,rating:rating,flag:flag,label:label)); await refresh() }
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
        guard !assets.isEmpty, !navigatingPage else { return }
        let anchor = inspecting.first?.id ?? currentPhoto?.id
        let current = assets.firstIndex { $0.id == anchor } ?? 0
        let next = current + delta
        if next < 0 || next >= assets.count {
            let nextPage = page + (delta > 0 ? 1 : -1)
            guard (0..<pageCount).contains(nextPage) else { return }
            let captured = request
            page = nextPage; navigatingPage = true
            Task {
                defer { navigatingPage = false }
                await refresh()
                guard captured == request, loadedPage == nextPage, page == nextPage,
                      let asset = delta > 0 ? assets.first : assets.last else { return }
                selection = [asset.id]
                if !inspecting.isEmpty { inspecting = [asset]; inspectorFocus = asset.id }
            }
            return
        }
        let asset = assets[next]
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
        // Keep the current photo on screen even in a selection larger than four.
        if let target = asset ?? currentPhoto, let index = inspecting.firstIndex(where:{ $0.id == target.id }) {
            if index >= 4 { inspecting.swapAt(3,index) }
            inspectorFocus = target.id
        } else {
            inspectorFocus = inspecting.first?.id
        }
        inspectorWindow.show(self)
        let shown = Array(inspecting.prefix(4)), choice = versionChoice
        Task {
            let versioned = await thumbnails.versions(of:shown,choice:choice)
            guard inspecting.prefix(4).map(\.id) == shown.map(\.id) else { return }
            inspecting.replaceSubrange(0..<shown.count,with:versioned)
        }
    }
    func closeInspector() {
        guard !inspecting.isEmpty else { return }
        if let id = inspectorFocus, assets.contains(where:{ $0.id == id }) {
            if selection.isEmpty { selection = [id] }
            if selection.contains(id) { gridCurrentID = id }
        }
        inspecting = []; inspectorFocus = nil
        inspectorWindow.close()
        gridFocusRequest += 1
    }
    /// A double-click on a photo shown large — the inspector's or the gallery's:
    /// the inspector closes if it is up, and that photo, alone, goes into the
    /// edit drawer.
    func edit(_ asset: Asset) {
        closeInspector()
        selection = [asset.id]
        beginEdit()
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
        guard canMaintainLibrary else { return }
        let alert = NSAlert(); alert.messageText = "重命名文件"; alert.addButton(withTitle:"重命名"); alert.addButton(withTitle:"取消")
        let field = NSTextField(string:asset.name); field.frame = NSRect(x:0,y:0,width:320,height:24); alert.accessoryView = field
        guard alert.runModal() == .alertFirstButtonReturn, !field.stringValue.isEmpty, !field.stringValue.contains("/"), field.stringValue != ".", field.stringValue != ".." else { return }
        guard let root = roots.first(where: { $0.id == asset.rootID }) else { return }
        let destination = asset.url.deletingLastPathComponent().appendingPathComponent(field.stringValue)
        performFileOperation { try await self.fileOperations.move(asset,to:destination,root:root) }
    }
    func locate(_ asset: Asset) {
        guard canMaintainLibrary, asset.missing else { return }
        let panel = NSOpenPanel(); panel.canChooseDirectories = false; panel.canChooseFiles = true
        panel.message = "重新定位 \(asset.name)：请选择已管理目录中的原始照片"
        guard panel.runModal() == .OK, let target = panel.url else { return }
        let resolved = target.resolvingSymlinksInPath().standardizedFileURL
        guard let root = roots.first(where:{ resolved.path.hasPrefix(URL(fileURLWithPath:$0.path).resolvingSymlinksInPath().standardizedFileURL.path + "/") }) else {
            error = "请先将目标照片所在目录添加到资料库，再定位丢失文件"; return
        }
        let alert = NSAlert(); alert.messageText = "将丢失照片关联到所选文件？"
        alert.informativeText = "原位置：\(asset.path)\n新位置：\(resolved.path)\n评分、分类和原资产 ID 会保留。请确认这是同一张照片；若源内容发生变化，旧编辑会保留并受保护。目标已有独立标记、分类或编辑时不会合并。"
        alert.addButton(withTitle:"重新关联"); alert.addButton(withTitle:"取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        operating = true; scanStatus.text = "正在重新关联照片…"
        Task {
            defer { operating = false }
            let scoped = target.startAccessingSecurityScopedResource()
            defer { if scoped { target.stopAccessingSecurityScopedResource() } }
            do {
                let reconnected = try await libraryRelink.reconnect(id:asset.id,to:resolved,root:root)
                await thumbnails.evict(asset); await thumbnails.evict(reconnected)
                await refresh(); scanStatus.text = "照片关联已恢复"
            } catch { self.error = error.localizedDescription; scanStatus.text = "重新关联未完成" }
        }
    }
    func moveSelected() {
        guard canMaintainLibrary else { return }
        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        let resolved = destination.standardizedFileURL.resolvingSymlinksInPath()
        guard let root = roots.first(where: {
            let path = URL(fileURLWithPath:$0.path).standardizedFileURL.resolvingSymlinksInPath().path
            return resolved.path == path || resolved.path.hasPrefix(path + "/")
        }) else {
            error = "请先将目标目录添加到资料库，以便移动后继续保留照片标记"; return
        }
        let rootPath = URL(fileURLWithPath:root.path).standardizedFileURL.resolvingSymlinksInPath().path
        let relative = String(resolved.path.dropFirst(rootPath.count)).trimmingCharacters(in:CharacterSet(charactersIn:"/"))
        let indexedDestination = relative.isEmpty ? URL(fileURLWithPath:root.path) : URL(fileURLWithPath:root.path).appendingPathComponent(relative)
        performFileBatch(title:"移动") { items in
            let scope = destination.startAccessingSecurityScopedResource(); defer { if scope { destination.stopAccessingSecurityScopedResource() } }
            return await self.fileOperations.moveBatch(items,to:indexedDestination,root:root) { done,total in
                await MainActor.run { self.scanStatus.text = "正在移动：\(done)/\(total)" }
            }
        }
    }

    /// The selection if there is one, otherwise everything the current query
    /// matches — what is on screen is only the first page of it.
    private func exportTargets() async throws -> [Asset] {
        if !selected.isEmpty { return selected }
        let request = request
        var all: [Asset] = []
        while true {
            guard case .page(let page) = try await commands.execute(.query(request,offset:all.count,limit:1000)) else {
                throw XpixError("照片查询没有返回分页结果")
            }
            all += page.assets
            if page.assets.isEmpty || all.count >= page.total { break }
        }
        return all
    }
    /// One-way: the marks are written out as sidecars so other tools can read them.
    /// Nothing is read back and no original is touched.
    func exportMarks() {
        guard canMaintainLibrary else { return }
        operating = true
        Task {
            defer { operating = false }
            do {
                let marked = try await exportTargets().filter(PhotoMarkExport.carriesMarks)
                guard !marked.isEmpty else { error = "所选范围内没有带标记的照片"; return }
                let alert = NSAlert()
                alert.messageText = "为 \(marked.count) 张照片写入 XMP 边车文件？"
                alert.informativeText = "边车与原文件同名、扩展名为 .xmp，写在原文件旁边。已有边车只更新评分、色标和 Pixora 旗标，保留其他软件的调色、关键词和历史；损坏的边车不会被覆盖。"
                alert.addButton(withTitle:"写入"); alert.addButton(withTitle:"取消")
                guard alert.runModal() == .alertFirstButtonReturn else { return }
                scanStatus.text = "正在写入 XMP…"
                guard case let .marksExported(report) = try await commands.execute(.exportMarks(assets:marked,includeUnmarked:false),progress: { done,total in
                    await MainActor.run { self.scanStatus.text = "正在写入 XMP：\(done)/\(total)" }
                }) else { throw XpixError("XMP 写入未返回结果") }
                scanStatus.text = report.cancelled ? "XMP 写入已取消，已写入 \(report.written) 个文件"
                    : "已写入 \(report.written) 个 XMP 边车文件"
                if !report.failures.isEmpty {
                    error = "部分文件未写入：\n" + report.failures.prefix(5).joined(separator:"\n")
                }
            } catch { self.error = error.localizedDescription }
        }
    }
    func changeKeyword(_ name: String, ids: Set<String>, present: Bool) async -> Bool {
        guard canMaintainLibrary, !ids.isEmpty, ids == selectedPhotoIDs else { return false }
        operating = true
        defer { operating = false }
        do {
            try await repository.setManualKeyword(name,ids:ids,present:present)
            await refresh(resetPage:query.tag != nil)
            return true
        } catch { self.error = error.localizedDescription; return false }
    }
    /// Classifies everything the current scope matches, not just the page on
    /// screen, and reuses the scan's progress and cancel button — it is the same
    /// kind of long pass over the library.
    func classify() {
        guard canMaintainLibrary else { return }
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
                    guard let image = try? await originalThumbnails.image(for:asset,pixels:512) else { continue }
                    guard let names = try? await classifier.categories(for:image) else { continue }
                    pending[asset.id] = names
                    if pending.count >= 200 { try await repository.setTags(pending); pending = [:] }
                    if done % 20 == 0 { scanStatus.text = "正在分类：\(done)/\(targets.count)" }
                }
                if !pending.isEmpty { try await repository.setTags(pending) }
                scanStatus.text = Task.isCancelled ? "分类已取消，已完成的部分保留" : "分类完成：\(done) 张"
                await Task { await refresh() }.value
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
    func beginEdit() {
        guard !exporting, !scanning, !operating, let asset = selected.first else { return }
        editLoadGeneration += 1
        editingAsset = asset
        editRestoredID = nil
        editHistogram = nil
        editFrame = nil
        editTransforming = false
        editMasking = false
        exportFromEdit = false
        grade = ColorGrade()
        editStatus = ""
        withAnimation(.smooth(duration:0.25)) { workspace = .editing }
    }
    /// Moves the drawer to another photo, from the filmstrip. The one left keeps
    /// its numbers, and the one arrived at picks up its own if it has any.
    func switchEdit(to asset: Asset) {
        guard editing,!editBusy,asset.id != editingAsset?.id else { return }
        editLoadGeneration += 1
        if let current = editingAsset { persistEdit(grade, asset:current) }
        editingAsset = asset
        editRestoredID = nil
        grade = ColorGrade()
        editHistogram = nil
        editFrame = nil
        editTransforming = false
        editMasking = false
        editStatus = ""
    }
    /// Leaving keeps the numbers, so the photo reopens as it was left.
    func closeEdit() {
        guard !editBusy else { return }
        editLoadGeneration += 1
        if let asset = editingAsset { persistEdit(grade, asset:asset) }
        withAnimation(.smooth(duration:0.25)) { workspace = .browsing }
    }
    func restoreEdit(_ asset: Asset) async {
        let initial = grade
        let generation = editLoadGeneration
        do {
            let stored = try await editSession.restore(asset)
            guard !Task.isCancelled, generation == editLoadGeneration, editingAsset?.id == asset.id else { return }
            if grade == initial, let stored { grade = stored }
            editRestoredID = asset.id
        } catch {
            guard !Task.isCancelled, generation == editLoadGeneration, editingAsset?.id == asset.id else { return }
            editRestoredID = asset.id
            editStatus = error.localizedDescription + "；本次修改仅保留在会话内，可导出副本。"
        }
    }
    func persistEdit(_ grade: ColorGrade, asset: Asset) {
        guard ready, !operating, editRestoredID == asset.id else { return }
        editRevision += 1
        let revision = editRevision
        pendingWrites += 1
        Task {
            defer { pendingWrites -= 1 }
            do { try await commands.execute(.saveEdit(asset:asset,grade:grade,revision:revision)); if !editing { await refresh() } }
            catch { if editingAsset?.id == asset.id { editStatus = "无法保存编辑：\(error.localizedDescription)" } }
        }
    }
    /// Renders the original at full size into a JPEG beside it, with its EXIF, GPS
    /// and IPTC, then rescans so the copy shows up in the library.
    func saveEditedCopy() {
        guard canSaveEdit,let asset = editingAsset else { return }
        let grade = grade
        editBusy = true; editStatus = "正在存储…"
        Task {
            do {
                guard case let .copy(url) = try await commands.execute(.saveCopy(asset:asset,grade:grade)) else {
                    throw XpixError("存储副本未返回输出文件")
                }
                editStatus = "已存储 \(url.lastPathComponent)"
                editBusy = false
                if let root = roots.first(where: { $0.id == asset.rootID }) { scan([root]) }
            } catch {
                editBusy = false; editStatus = ""
                self.error = "存储失败：\(error.localizedDescription)"
            }
        }
    }
    /// 导出 from the edit drawer: the export drawer opens on this photo with the
    /// edit applied — previewed from the frame on screen, exported through the
    /// edit at full size — so nothing has to be saved first.
    func exportEdit() {
        guard editing,!editBusy,let asset = editingAsset,editRestoredID == asset.id else { return }
        let carried = [asset.id:EditSnapshot(asset:asset,grade:grade)]
        persistEdit(grade,asset:asset)
        selection = [asset.id]
        exportStatus = ""
        // Set before the switch, so the edit drawer already carries its leftward
        // transition when it is taken away.
        exportFromEdit = true
        Task {
            // Handed over before the drawer asks for its first preview.
            await exportService.carry(carried)
            withAnimation(.smooth(duration:0.25)) {
                workspace = .exporting(returnToEditor:true)
            }
        }
    }
    func beginExport() {
        guard canMaintainLibrary, !selected.isEmpty else { return }
        operating = true
        // A plain export is of the originals; only 导出 from editing carries an edit.
        Task {
            defer { operating = false }
            await exportService.carry([:])
            exportStatus = ""
            withAnimation(.smooth(duration:0.25)) { workspace = .exporting(returnToEditor:false) }
        }
    }
    /// Leaving is refused mid-export: the drawer is where the progress is shown.
    func closeExport() {
        guard !exportBusy else { return }
        leaveExport()
    }
    /// Back to where the export drawer was opened from: the edit drawer, or browsing.
    private func leaveExport() {
        guard workspace == .exporting(returnToEditor:true) else {
            withAnimation(.smooth(duration:0.25)) { workspace = .browsing }
            return
        }
        withAnimation(.smooth(duration:0.25)) {
            workspace = .editing
        }
        // Once the edit drawer is back, it leaves to the right again, as usual.
        Task {
            try? await Task.sleep(for:.milliseconds(350))
            if workspace == .editing { exportFromEdit = false }
        }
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
        let settings = exportSettings, configuration = exportOutput
        let choice = versionChoice
        exportBusy = true; exportStatus = "正在导出…"
        Task {
            // The panel's grant is what lets a sandboxed app write here at all.
            let scoped = destination.startAccessingSecurityScopedResource()
            defer { if scoped { destination.stopAccessingSecurityScopedResource() } }
            // The outer Task already holds the model for its own duration, so the
            // progress callback holds it too rather than pretending otherwise.
            do {
                let live = try await repository.selectionAssets(ids:Set(targets.map(\.id)))
                guard live.count == targets.count else { throw XpixError("部分所选照片已不在资料库中，请刷新后重试") }
                let versioned = await thumbnails.versions(of:live,choice:choice)
                let request = try await exportService.prepare(versioned,settings:settings,configuration:configuration,to:destination)
                guard case let .exported(report) = try await commands.execute(.export(request),progress: { done,total in
                    await MainActor.run { self.exportStatus = "正在导出：\(done)/\(total)" }
                }) else { throw XpixError("导出未返回结果") }
                exportBusy = false
                exportStatus = report.cancelled ? "导出已取消，已导出 \(report.written) 张" : "已导出 \(report.written) 张"
                if report.failures.isEmpty && !report.cancelled { leaveExport() }
                else if !report.failures.isEmpty { error = "部分照片未导出：\n" + report.failures.prefix(5).joined(separator:"\n") }
            } catch {
                exportBusy = false; exportStatus = "导出未完成"
                self.error = error.localizedDescription
            }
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
        guard canMaintainLibrary else { return }
        let items = selected; guard !items.isEmpty else { return }
        let alert = NSAlert(); alert.messageText = "将 \(items.count) 个原文件移到废纸篓？"; alert.informativeText = "同名 XMP 会一起移到废纸篓。照片将从浏览中隐藏，评分、分类和编辑记录会保留；将同一个原文件放回已管理目录后重新扫描，可恢复关联。"; alert.addButton(withTitle:"移到废纸篓"); alert.addButton(withTitle:"取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        performFileBatch(title:"移到废纸篓") { items in
            return await self.fileOperations.trashBatch(items) { done,total in
                await MainActor.run { self.scanStatus.text = "正在移到废纸篓：\(done)/\(total)" }
            }
        }
    }
    func cancelFileOperation() { fileOperationTask?.cancel() }
    private func performFileBatch(title: String, operation: @escaping ([Asset]) async -> PhotoFileOperations.BatchReport) {
        guard canMaintainLibrary, !selected.isEmpty else { return }
        let ids = Set(selected.map(\.id))
        operating = true; canCancelFileOperation = true; scanStatus.text = "正在\(title)…"
        fileOperationTask = Task {
            defer { operating = false; canCancelFileOperation = false; fileOperationTask = nil }
            do {
                let live = try await repository.selectionAssets(ids:ids)
                guard live.count == ids.count else { throw XpixError("部分所选照片已不在资料库中，请刷新后重试") }
                let report = await operation(live)
                let succeeded = Set(report.succeededIDs)
                for asset in live where succeeded.contains(asset.id) { await thumbnails.evict(asset) }
                let visible = Set(try await repository.selectionAssets(ids:Set(inspecting.map(\.id))).map(\.id))
                if !inspecting.isEmpty && visible.isEmpty { closeInspector() }
                else { inspecting.removeAll { !visible.contains($0.id) } }
                folderChildren = [:]
                await refresh()
                scanStatus.text = "\(title)\(report.cancelled ? "已取消" : "完成")：成功 \(report.succeededIDs.count)，失败 \(report.failures.count)"
                if !report.failures.isEmpty {
                    error = "\(title)部分未完成：\n" + report.failures.prefix(8).map { "\($0.path)：\($0.reason)" }.joined(separator:"\n")
                }
            } catch { self.error = error.localizedDescription; scanStatus.text = "\(title)未完成"; await refresh() }
        }
    }
    private func performFileOperation(_ operation: @escaping () async throws -> Void) {
        guard canMaintainLibrary else { return }
        operating = true; scanStatus.text = "正在处理文件…"
        Task {
            do { try await operation(); scanStatus.text = "文件操作完成" }
            catch { self.error = error.localizedDescription; scanStatus.text = "文件操作未完成" }
            folderChildren = [:]; await refresh()
            operating = false
        }
    }
}

enum EditComparison: String, CaseIterable, Identifiable {
    case off,sideBySide,split
    var id: Self { self }
    var title: String {
        switch self { case .off: "不对比"; case .sideBySide: "左右并排"; case .split: "分割对比" }
    }
    var symbol: String {
        switch self { case .off: "rectangle"; case .sideBySide: "rectangle.split.2x1"; case .split: "rectangle.lefthalf.filled" }
    }
}

/// The crop tool's ratios. Fixed ones are width to height in the photo's own
/// orientation unless turned the other way up.
enum CropAspect: String, CaseIterable, Identifiable {
    case free,original,square,fourThree,threeTwo,sixteenNine,fiveFour
    var id: Self { self }
    var title: String {
        switch self {
        case .free: "自由"
        case .original: "原始比例"
        case .square: "1:1"
        case .fourThree: "4:3"
        case .threeTwo: "3:2"
        case .sixteenNine: "16:9"
        case .fiveFour: "5:4"
        }
    }
    /// Width over height in pixels, or nil for free. `photo` is the turned photo's own.
    func ratio(photo: CGFloat,portrait: Bool) -> CGFloat? {
        let landscape: CGFloat
        switch self {
        case .free: return nil
        case .original: return photo
        case .square: return 1
        case .fourThree: landscape = 4 / 3
        case .threeTwo: landscape = 3 / 2
        case .sixteenNine: landscape = 16 / 9
        case .fiveFour: landscape = 5 / 4
        }
        return portrait ? 1 / landscape : landscape
    }
}
