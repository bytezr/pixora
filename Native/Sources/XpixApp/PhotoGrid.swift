import SwiftUI
import AppKit
import PhotoLibrary

struct PhotoGrid: NSViewRepresentable {
    var assets: [Asset]
    var folders: [BrowserFolder]
    @Binding var selection: Set<String>
    var thumbnailSize: Double
    let service: ThumbnailService
    var open: (Asset) -> Void
    var openFolder: (BrowserFolder) -> Void
    var mark: (Asset,Int?,Int?) -> Void
    var key: (NSEvent) -> Bool
    var rename: (Asset) -> Void
    var trash: () -> Void
    var count: Int { folders.count + assets.count }
    func id(at index: Int) -> String { index < folders.count ? folders[index].id : assets[index-folders.count].id }
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView(); scroll.hasVerticalScroller = true
        let grid = KeyboardCollectionView(); grid.isSelectable = true; grid.allowsMultipleSelection = true; grid.allowsEmptySelection = true
        grid.backgroundColors = [.windowBackgroundColor]
        let layout = NSCollectionViewFlowLayout(); layout.minimumInteritemSpacing = 5; layout.minimumLineSpacing = 6
        layout.sectionInset = NSEdgeInsets(top:8,left:8,bottom:8,right:8); grid.collectionViewLayout = layout
        grid.register(PhotoCell.self,forItemWithIdentifier:NSUserInterfaceItemIdentifier("photo"))
        grid.dataSource = context.coordinator; grid.delegate = context.coordinator
        context.coordinator.grid = grid
        grid.keyHandler = { context.coordinator.parent.key($0) }
        grid.doubleAction = { context.coordinator.open($0) }
        grid.contextAction = { context.coordinator.menu($0) }
        scroll.documentView = grid; return scroll
    }
    func updateNSView(_ scroll: NSScrollView,context: Context) {
        let old = context.coordinator.parent; context.coordinator.parent = self
        guard let grid = scroll.documentView as? KeyboardCollectionView, let layout = grid.collectionViewLayout as? NSCollectionViewFlowLayout else { return }
        context.coordinator.updating = true
        layout.itemSize = NSSize(width:thumbnailSize,height:thumbnailSize + 24)
        func stamps(_ value: PhotoGrid) -> [String] { value.folders.map(\.id) + value.assets.map { "\($0.id):\($0.path):\($0.modified):\($0.rating):\($0.flag):\($0.label):\($0.missing)" } }
        if stamps(old) != stamps(self) || grid.numberOfItems(inSection:0) != count { grid.reloadData() }
        grid.selectionIndexPaths = Set((0..<count).filter { selection.contains(id(at:$0)) }.map { IndexPath(item:$0,section:0) })
        context.coordinator.updating = false
    }
    final class Coordinator: NSObject, NSCollectionViewDataSource, NSCollectionViewDelegate {
        var parent: PhotoGrid; var updating = false
        weak var grid: NSCollectionView?
        init(_ parent: PhotoGrid) {
            self.parent = parent
            super.init()
            NotificationCenter.default.addObserver(self,selector:#selector(refreshFolderIcons),name:NSApplication.didBecomeActiveNotification,object:nil)
        }
        deinit { NotificationCenter.default.removeObserver(self) }
        @objc private func refreshFolderIcons() {
            guard let grid else { return }
            for index in grid.indexPathsForVisibleItems() where index.item < parent.folders.count {
                if let cell = grid.item(at:index) as? PhotoCell { cell.configure(folder:parent.folders[index.item]) }
            }
        }
        func collectionView(_ collectionView: NSCollectionView,numberOfItemsInSection section: Int) -> Int { parent.count }
        func collectionView(_ collectionView: NSCollectionView,itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
            let cell = collectionView.makeItem(withIdentifier:NSUserInterfaceItemIdentifier("photo"),for:indexPath) as! PhotoCell
            if indexPath.item < parent.folders.count { cell.configure(folder:parent.folders[indexPath.item]) }
            else {
                let asset = parent.assets[indexPath.item-parent.folders.count]
                cell.configure(asset,service:parent.service) { [weak self] rating,label in self?.parent.mark(asset,rating,label) }
            }
            return cell
        }
        func collectionView(_ collectionView: NSCollectionView,didSelectItemsAt indexPaths: Set<IndexPath>) { update(collectionView) }
        func collectionView(_ collectionView: NSCollectionView,didDeselectItemsAt indexPaths: Set<IndexPath>) { update(collectionView) }
        private func update(_ grid: NSCollectionView) {
            if !updating { parent.selection = Set(grid.selectionIndexPaths.compactMap { $0.item < parent.count ? parent.id(at:$0.item) : nil }) }
        }
        func open(_ index: Int) {
            guard index < parent.count else { return }
            if index < parent.folders.count { parent.openFolder(parent.folders[index]) }
            else { parent.open(parent.assets[index-parent.folders.count]) }
        }
        func menu(_ index: Int) -> NSMenu? {
            guard index < parent.count else { return nil }
            let menu = NSMenu()
            if index < parent.folders.count {
                let folder = parent.folders[index]
                menu.addItem(ActionMenuItem(title:"打开文件夹") { self.parent.openFolder(folder) })
                menu.addItem(ActionMenuItem(title:"在 Finder 中显示") { NSWorkspace.shared.activateFileViewerSelecting([folder.url]) })
                return menu
            }
            let asset = parent.assets[index-parent.folders.count]
            if !parent.selection.contains(asset.id) { parent.selection = [asset.id] }
            for (title,action) in [("预览", { self.parent.open(asset) }), ("在 Finder 中显示", { NSWorkspace.shared.activateFileViewerSelecting([asset.url]) }), ("用默认应用打开", { NSWorkspace.shared.open(asset.url); return () }), ("重命名…", { self.parent.rename(asset) }), ("移到废纸篓…", { self.parent.trash() })] {
                menu.addItem(ActionMenuItem(title:title,action:action))
            }
            return menu
        }
    }
}
final class ActionMenuItem: NSMenuItem {
    private let callback: () -> Void
    init(title: String,action: @escaping () -> Void) { callback = action; super.init(title:title,action:#selector(run),keyEquivalent:""); target = self }
    required init(coder: NSCoder) { fatalError("init(coder:) unsupported") }
    @objc private func run() { callback() }
}
final class KeyboardCollectionView: NSCollectionView {
    var keyHandler: ((NSEvent)->Bool)?
    var doubleAction: ((Int)->Void)?
    var contextAction: ((Int)->NSMenu?)?
    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.intersection([.command,.option,.control,.shift]) == .command, event.charactersIgnoringModifiers == "a" { selectAll(nil); return }
        if event.keyCode == 36 || event.charactersIgnoringModifiers == " " {
            if let index = selectionIndexPaths.sorted(by: { $0.item < $1.item }).first { doubleAction?(index.item); return }
        }
        if keyHandler?(event) != true { super.keyDown(with:event) }
    }
    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with:event)
        if event.clickCount == 2, let index = indexPathForItem(at:convert(event.locationInWindow,from:nil)) { doubleAction?(index.item) }
    }
    override func menu(for event: NSEvent) -> NSMenu? {
        guard let index = indexPathForItem(at:convert(event.locationInWindow,from:nil)) else { return nil }
        return contextAction?(index.item)
    }
}
final class HoverButton: NSButton {
    var callback: (() -> Void)?
    init(symbol: String,help: String) {
        super.init(frame:.zero); image = NSImage(systemSymbolName:symbol,accessibilityDescription:help)
        title = ""; isBordered = false; bezelStyle = .regularSquare; imagePosition = .imageOnly
        toolTip = help; setAccessibilityLabel(help); target = self; action = #selector(run)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) unsupported") }
    @objc private func run() { callback?() }
}
final class PhotoTileView: NSView {
    let picture = NSImageView()
    let caption = NSTextField(labelWithString:"")
    let badge = NSTextField(labelWithString:"")
    let actions = NSStackView()
    var isFolder = false
    var tracking: NSTrackingArea?
    var hovered = false
    override init(frame: NSRect) {
        super.init(frame:frame); wantsLayer = true; layer?.cornerRadius = 5
        picture.imageScaling = .scaleProportionallyUpOrDown
        caption.maximumNumberOfLines = 1; caption.lineBreakMode = .byTruncatingMiddle; caption.font = .systemFont(ofSize:10); caption.alignment = .center
        badge.font = .systemFont(ofSize:10,weight:.medium); badge.alignment = .right
        badge.wantsLayer = true; badge.layer?.cornerRadius = 3; badge.backgroundColor = .windowBackgroundColor.withAlphaComponent(0.85); badge.drawsBackground = true
        actions.orientation = .horizontal; actions.spacing = 1; actions.alignment = .centerY; actions.distribution = .fillEqually
        for child in [picture,caption,badge,actions] { addSubview(child) }
        actions.isHidden = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) unsupported") }
    override func layout() {
        super.layout()
        let inset: CGFloat = isFolder ? 26 : 2
        picture.frame = NSRect(x:inset,y:25 + (isFolder ? 15 : 0),width:max(1,bounds.width-inset*2),height:max(1,bounds.height-27-(isFolder ? 30 : 0)))
        caption.frame = NSRect(x:3,y:3,width:max(1,bounds.width-6),height:18)
        actions.frame = NSRect(x:4,y:2,width:max(1,bounds.width-8),height:21)
        badge.frame = NSRect(x:max(2,bounds.width-83),y:bounds.height-19,width:80,height:15)
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect:.zero,options:[.mouseEnteredAndExited,.mouseMoved,.activeAlways,.inVisibleRect],owner:self,userInfo:nil)
        tracking = area; addTrackingArea(area)
        if let window { hovered = bounds.contains(convert(window.mouseLocationOutsideOfEventStream,from:nil)) }
        updateHover()
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.acceptsMouseMovedEvents = true
        updateTrackingAreas()
    }
    override func mouseMoved(with event: NSEvent) { hovered = true; updateHover() }
    override func mouseEntered(with event: NSEvent) { hovered = true; updateHover() }
    override func mouseExited(with event: NSEvent) { hovered = false; updateHover() }
    func updateHover() { actions.isHidden = isFolder || !hovered; caption.isHidden = !isFolder && hovered }
}
final class PhotoCell: NSCollectionViewItem {
    private var tile: PhotoTileView { view as! PhotoTileView }
    private var task: Task<Void,Never>?
    override func loadView() { view = PhotoTileView(frame:.zero) }
    override var isSelected: Bool { didSet {
        view.layer?.backgroundColor = (isSelected ? NSColor.controlAccentColor.withAlphaComponent(0.08) : NSColor.clear).cgColor
        view.layer?.borderWidth = isSelected ? 2 : 0; view.layer?.borderColor = NSColor.controlAccentColor.cgColor
    } }
    override func prepareForReuse() { task?.cancel(); tile.picture.image = nil; super.prepareForReuse() }
    private func reset() {
        task?.cancel(); tile.picture.toolTip = nil; tile.picture.contentTintColor = nil
        for button in tile.actions.arrangedSubviews { tile.actions.removeArrangedSubview(button); button.removeFromSuperview() }
    }
    func configure(folder: BrowserFolder) {
        reset(); tile.isFolder = true; tile.caption.stringValue = folder.name; tile.badge.isHidden = true
        tile.picture.image = NSWorkspace.shared.icon(forFile:folder.path)
        task = Task { [weak self] in
            let image = await FolderIconLoader.image(path:folder.path,size:256)
            guard !Task.isCancelled else { return }
            self?.tile.picture.image = image
        }
        tile.picture.setAccessibilityLabel("文件夹 \(folder.name)")
        tile.picture.contentTintColor = nil; tile.toolTip = "双击打开 \(folder.name)"
        tile.updateTrackingAreas(); tile.needsLayout = true
    }
    func configure(_ asset: Asset,service: ThumbnailService,mark: @escaping (Int?,Int?)->Void) {
        reset(); tile.isFolder = false; tile.caption.stringValue = asset.name; tile.toolTip = asset.name
        tile.badge.stringValue = "\(asset.flag == 1 ? "⚑ " : asset.flag == -1 ? "✕ " : "")\(String(repeating:"★",count:asset.rating))\(asset.label > 0 ? " ●" : "")\(asset.missing ? " ⚠" : "")"
        tile.badge.textColor = asset.label > 0 ? [.secondaryLabelColor,.systemRed,.systemYellow,.systemGreen,.systemBlue,.systemPurple][asset.label] : .secondaryLabelColor
        tile.badge.isHidden = asset.rating == 0 && asset.flag == 0 && asset.label == 0 && !asset.missing
        for value in 0...5 {
            let button = HoverButton(symbol:value == 0 ? "star.slash" : asset.rating >= value ? "star.fill" : "star",help:value == 0 ? "清除评分" : "\(value) 星")
            button.callback = { mark(value,nil) }; tile.actions.addArrangedSubview(button)
        }
        let labels = HoverButton(symbol:"circle.fill",help:"设置色标")
        labels.contentTintColor = [.systemGray,.systemRed,.systemYellow,.systemGreen,.systemBlue,.systemPurple][asset.label]
        labels.callback = { [weak labels] in
            guard let labels else { return }
            let menu = NSMenu()
            for value in 0...5 { let item = ActionMenuItem(title:labelNames[value]) { mark(nil,value) }; item.state = asset.label == value ? .on : .off; menu.addItem(item) }
            menu.popUp(positioning:nil,at:NSPoint(x:0,y:labels.bounds.height),in:labels)
        }
        tile.actions.addArrangedSubview(labels)
        tile.picture.image = NSImage(systemSymbolName:asset.missing ? "exclamationmark.triangle" : "photo",accessibilityDescription:asset.name)
        tile.updateTrackingAreas(); tile.needsLayout = true
        task = Task { [weak self] in
            do {
                let image = try await service.image(for:asset,pixels:512)
                guard !Task.isCancelled else { return }
                self?.tile.picture.image = NSImage(cgImage:image,size:.zero)
            } catch { if !Task.isCancelled { self?.tile.picture.toolTip = error.localizedDescription } }
        }
    }
}
