import SwiftUI
import AppKit
import PhotoLibrary

@MainActor final class LibraryModel: ObservableObject {
    @Published var roots: [FolderRoot] = []
    @Published var assets: [Asset] = []
    @Published var currentFolder: BrowserFolder?
    @Published var folderChildren: [String:[BrowserFolder]] = [:]
    @Published var folders: [BrowserFolder] = []
    @Published var folderErrors: [String:String] = [:]
    private let directoryBrowser = DirectoryBrowser()
    var rootFolders: [BrowserFolder] { roots.map { BrowserFolder(rootID:$0.id,path:$0.path) } }
    var visibleFolders: [BrowserFolder] { folders.filter { query.search.isEmpty || $0.name.localizedCaseInsensitiveContains(query.search) } }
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
    @Published var selection: Set<String> = []
    @Published var query = PhotoQuery()
    @Published var total = 0
    @Published var page = 0
    @Published var status = "添加文件夹，开始浏览照片"
    @Published var error: String?
    @Published var scanning = false
    @Published var operating = false
    @Published var preview: Asset?
    let repository: PhotoRepository
    let thumbnails: ThumbnailService
    let indexer: PhotoIndexer
    let fileOperations: PhotoFileOperations
    private var access: [String:FolderAccess] = [:]
    private var scanTask: Task<Void,Never>?
    private var refreshGeneration = 0
    var selected: [Asset] { assets.filter { selection.contains($0.id) } }
    init() throws {
        let base = try FileManager.default.url(for:.applicationSupportDirectory,in:.userDomainMask,appropriateFor:nil,create:true).appendingPathComponent("XpixNative",isDirectory:true)
        repository = try PhotoRepository(url:base.appendingPathComponent("library.sqlite"))
        thumbnails = try ThumbnailService(directory:base.appendingPathComponent("Cache",isDirectory:true))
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
                catch { status = "部分目录不可访问，请连接磁盘或重新授权" }
            }
            roots = try await repository.roots()
            await refresh()
        } catch { self.error = error.localizedDescription }
    }
    func refresh(resetPage: Bool = false) async {
        if resetPage { page = 0 }
        refreshGeneration += 1; let generation = refreshGeneration
        guard let folder = currentFolder else {
            folders = rootFolders; assets = []; total = 0; selection = []; return
        }
        let request = query
        do {
            await loadChildren(folder)
            let result = try await repository.query(request,offset:page * 300,limit:300)
            guard generation == refreshGeneration else { return }
            folders = folderChildren[folder.id] ?? []; total = result.total; assets = result.assets
            if let shown = preview, let updated = assets.first(where: { $0.id == shown.id }) { preview = updated }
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
        scanning = true
        let targets = folders ?? roots.filter { query.rootID == nil || $0.id == query.rootID }
        scanTask = Task {
            defer { scanning = false; scanTask = nil }
            do {
                for root in targets {
                    status = "正在扫描 \(root.name)…"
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
            } catch is CancellationError { status = "扫描已取消，已有标记保留"; await refresh() }
            catch { status = "扫描未完成"; self.error = error.localizedDescription; await refresh() }
        }
    }
    private func updateProgress(_ p: ScanProgress) async {
        status = "\(p.complete ? "扫描完成" : "正在扫描")：发现 \(p.discovered)，已索引 \(p.indexed)\(p.failed > 0 ? "，失败 \(p.failed)" : "")"
        if !p.complete { await refresh() }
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
    func markHovered(_ asset: Asset,rating: Int?,label: Int?) {
        let ids = selection.contains(asset.id) ? Set(selected.map(\.id)) : [asset.id]
        mark(ids:ids,rating:rating,label:label)
    }
    func navigate(_ delta: Int) {
        guard !assets.isEmpty else { return }
        let current = assets.firstIndex { $0.id == preview?.id || (preview == nil && selection.contains($0.id)) } ?? 0
        let asset = assets[min(max(0,current + delta),assets.count - 1)]
        selection = [asset.id]; if preview != nil { preview = asset }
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

    func trashSelected() {
        guard !scanning && !operating else { return }
        let items = selected; guard !items.isEmpty else { return }
        let alert = NSAlert(); alert.messageText = "将 \(items.count) 个原文件移到废纸篓？"; alert.informativeText = "这是文件操作；评分和标记仍保留在索引中。"; alert.addButton(withTitle:"移到废纸篓"); alert.addButton(withTitle:"取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        performFileOperation { for asset in items { try await self.fileOperations.trash(asset) } }
    }
    private func performFileOperation(_ operation: @escaping () async throws -> Void) {
        guard !scanning && !operating else { return }
        operating = true; status = "正在处理文件…"
        Task {
            do { try await operation() } catch { self.error = error.localizedDescription }
            operating = false; scan(roots)
        }
    }
}
