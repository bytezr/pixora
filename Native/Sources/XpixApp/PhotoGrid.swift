import SwiftUI
import AppKit
import PhotoLibrary

struct PhotoGrid: NSViewRepresentable {
    var assets: [Asset]
    var folders: [BrowserFolder]
    @Binding var selection: Set<String>
    var thumbnailSize: Double
    let service: ThumbnailService
    /// Vertical is the thumbnail grid; horizontal is the gallery's filmstrip. Both
    /// draw the same cells from the same assets, so a mark or a selection made in
    /// one view is already correct in the other.
    var axis: Axis = .vertical
    /// The floating glass bars overlay the grid, so the scroll view insets itself by
    /// their height; photos pass under the glass instead of hiding behind it.
    var topInset: CGFloat
    var bottomInset: CGFloat
    /// Changes when the folder or page changes, which is the only time the grid
    /// should jump back to the top.
    var resetToken: String
    var open: (Asset) -> Void
    var openFolder: (BrowserFolder) -> Void
    var key: (NSEvent) -> Bool
    var rename: (Asset) -> Void
    var trash: () -> Void
    var count: Int { folders.count + assets.count }
    func id(at index: Int) -> String { index < folders.count ? folders[index].id : assets[index-folders.count].id }
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = axis == .vertical; scroll.hasHorizontalScroller = axis == .horizontal
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsets(top:topInset,left:0,bottom:bottomInset,right:0)
        scroll.scrollerInsets = NSEdgeInsets(top:topInset,left:0,bottom:bottomInset,right:0)
        let grid = KeyboardCollectionView(); grid.isSelectable = true; grid.allowsMultipleSelection = true; grid.allowsEmptySelection = true
        scroll.drawsBackground = false
        grid.backgroundColors = [.clear]
        let layout = NSCollectionViewFlowLayout(); layout.minimumInteritemSpacing = 8; layout.minimumLineSpacing = 8
        layout.scrollDirection = axis == .vertical ? .vertical : .horizontal
        layout.sectionInset = NSEdgeInsets(top:8,left:8,bottom:8,right:8); grid.collectionViewLayout = layout
        grid.register(PhotoCell.self,forItemWithIdentifier:NSUserInterfaceItemIdentifier("photo"))
        grid.dataSource = context.coordinator; grid.delegate = context.coordinator
        context.coordinator.grid = grid
        grid.keyHandler = { context.coordinator.parent.key($0) }
        grid.doubleAction = { context.coordinator.open($0) }
        grid.contextAction = { context.coordinator.menu($0) }
        scroll.documentView = grid; return scroll
    }
    /// Three stamps per item: identity, the contents the thumbnail is made from, and
    /// the marks drawn over it. Marks are kept apart because they must never cost a
    /// cell rebuild — `missing` belongs to contents, since the image itself changes
    /// when a file goes away or comes back.
    private struct ItemStamp { var id: String; var content: String; var marks: String }
    private func stamps(_ value: PhotoGrid) -> [ItemStamp] {
        value.folders.map { ItemStamp(id:$0.id,content:$0.path,marks:"") }
            + value.assets.map { ItemStamp(id:$0.id,content:"\($0.path):\($0.modified):\($0.missing)",
                                          marks:"\($0.rating):\($0.flag):\($0.label)") }
    }
    func updateNSView(_ scroll: NSScrollView,context: Context) {
        let old = context.coordinator.parent; context.coordinator.parent = self
        guard let grid = scroll.documentView as? KeyboardCollectionView, let layout = grid.collectionViewLayout as? NSCollectionViewFlowLayout else { return }
        context.coordinator.updating = true
        layout.itemSize = NSSize(width:thumbnailSize,height:thumbnailSize + 28)
        if scroll.contentInsets.top != topInset || scroll.contentInsets.bottom != bottomInset {
            scroll.contentInsets = NSEdgeInsets(top:topInset,left:0,bottom:bottomInset,right:0)
            scroll.scrollerInsets = NSEdgeInsets(top:topInset,left:0,bottom:bottomInset,right:0)
        }
        let previous = stamps(old), current = stamps(self)
        if previous.map(\.id) != current.map(\.id) || grid.numberOfItems(inSection:0) != count {
            grid.reloadData()
        } else {
            // Reloading everything for a single star drops the scroll position and
            // every in-flight thumbnail task. Reloading even one item rebuilds its
            // cell, which clears the image and re-requests the thumbnail — the photo
            // visibly flashed on every rating change. Marks are therefore written
            // into the live cell, and only a real change of contents reloads it.
            var reload: Set<IndexPath> = []
            for (index,pair) in zip(previous,current).enumerated() {
                let path = IndexPath(item:index,section:0)
                if pair.0.content != pair.1.content { reload.insert(path) }
                else if pair.0.marks != pair.1.marks, index >= folders.count,
                        let cell = grid.item(at:path) as? PhotoCell {
                    cell.updateMarks(assets[index - folders.count])
                }
            }
            if !reload.isEmpty { grid.reloadItems(at:reload) }
        }
        // Set last: reloadItems clears the selection of the items it rebuilds.
        grid.selectionIndexPaths = Set((0..<count).filter { selection.contains(id(at:$0)) }.map { IndexPath(item:$0,section:0) })
        // The filmstrip must follow a selection made anywhere else — the stage above
        // it, the grid before the view was switched, or the arrow keys.
        if axis == .horizontal, old.selection != selection, !grid.selectionIndexPaths.isEmpty {
            grid.scrollToItems(at:grid.selectionIndexPaths,scrollPosition:.centeredHorizontally)
        }
        if old.resetToken != resetToken {
            scroll.contentView.scroll(to:NSPoint(x:0,y:-topInset))
            scroll.reflectScrolledClipView(scroll.contentView)
        }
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
                cell.configure(asset,service:parent.service)
            }
            return cell
        }
        func collectionView(_ collectionView: NSCollectionView,didSelectItemsAt indexPaths: Set<IndexPath>) { update(collectionView) }
        func collectionView(_ collectionView: NSCollectionView,didDeselectItemsAt indexPaths: Set<IndexPath>) { update(collectionView) }
        /// Publishing an unchanged selection re-renders the whole window and, when the
        /// callback arrives inside an update pass, trips SwiftUI's publishing warning.
        private func update(_ grid: NSCollectionView) {
            guard !updating else { return }
            let ids = Set(grid.selectionIndexPaths.compactMap { $0.item < parent.count ? parent.id(at:$0.item) : nil })
            guard ids != parent.selection else { return }
            parent.selection = ids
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
final class PhotoTileView: NSView {
    let picture = NSImageView()
    let caption = NSTextField(labelWithString:"")
    /// The mark band: flag on the left, colour label in the middle, rating on the
    /// right. Three fields rather than one string, so each mark keeps its place
    /// whatever the others are set to.
    let flagMark = NSTextField(labelWithString:"")
    let labelMark = NSTextField(labelWithString:"")
    let starMark = NSTextField(labelWithString:"")
    static let markHeight: CGFloat = 18
    static let markFont: CGFloat = 11
    var marks: [NSTextField] { [flagMark,labelMark,starMark] }
    var isFolder = false
    var isSelected = false { didSet { updateSelectionAppearance() } }
    override init(frame: NSRect) {
        super.init(frame:frame); wantsLayer = true; layer?.cornerRadius = 5
        picture.imageScaling = .scaleProportionallyUpOrDown
        caption.maximumNumberOfLines = 1; caption.lineBreakMode = .byTruncatingMiddle; caption.font = .systemFont(ofSize:12); caption.alignment = .center
        // No chip behind the marks: the glyphs carry a shadow instead, which keeps
        // them legible on a bright photo without painting a background that clashed
        // with the selection tint.
        for (field,alignment) in zip(marks,[NSTextAlignment.left,.center,.right]) {
            field.font = .systemFont(ofSize:Self.markFont,weight:.medium); field.alignment = alignment
            field.drawsBackground = false
            // A label that may wrap reports no intrinsic width, which sized these
            // fields to a sliver and clipped the glyphs.
            field.usesSingleLineMode = true; field.maximumNumberOfLines = 1
            field.lineBreakMode = .byClipping
        }
        for child in [picture,caption] + marks { addSubview(child) }
        // The tile speaks for the whole photo; its parts must not be announced separately.
        setAccessibilityElement(true); setAccessibilityRole(.group)
        for child in [picture,caption] + marks { child.setAccessibilityElement(false) }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) unsupported") }
    deinit { NotificationCenter.default.removeObserver(self) }
    override func layout() {
        super.layout()
        let inset: CGFloat = isFolder ? 26 : 2
        let captionBand: CGFloat = 28
        picture.frame = NSRect(x:inset,y:captionBand + (isFolder ? 15 : 0),width:max(1,bounds.width-inset*2),height:max(1,bounds.height-captionBand-2-(isFolder ? 30 : 0)))
        caption.frame = NSRect(x:4,y:5,width:max(1,bounds.width-8),height:18)
        // Each mark is only as wide as its own glyphs, so the middle one stays on
        // the tile's centre line instead of drifting with the rating's width.
        let band = bounds.height - 4 - Self.markHeight
        let margin: CGFloat = 5
        // Measured from the string actually drawn, with room for the glow around it.
        // An unset mark takes no space at all.
        func width(_ field: NSTextField) -> CGFloat {
            let text = field.attributedStringValue.size().width
            return text == 0 ? 0 : min(max(1,bounds.width - margin*2),text.rounded(.up) + 4)
        }
        // Flag left, rating right, colour dot centred — until the thumbnail gets too
        // narrow for all three. Then the dot gives up its centre, then its gap, and
        // only leaves if there is genuinely nowhere left to put it. The rating is the
        // last thing to be squeezed, being the mark that carries a count.
        var flagWidth = width(flagMark), labelWidth = width(labelMark)
        let starWidth = width(starMark)
        let starX = bounds.width - margin - starWidth
        flagWidth = min(flagWidth,max(0,starX - margin))
        var labelX = (bounds.width - labelWidth)/2
        for gap in [CGFloat(4),2,0] {
            let low = margin + flagWidth + gap, high = starX - gap - labelWidth
            if high >= low { labelX = min(max(labelX,low),high); break }
            if gap == 0 { labelWidth = 0 }
        }
        flagMark.frame = NSRect(x:margin,y:band,width:flagWidth,height:Self.markHeight)
        labelMark.frame = NSRect(x:labelX,y:band,width:labelWidth,height:Self.markHeight)
        starMark.frame = NSRect(x:starX,y:band,width:starWidth,height:Self.markHeight)
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observeWindowActivation()
        updateSelectionAppearance()
    }
    /// A selected tile has to look different when the window is not the key window.
    private func observeWindowActivation() {
        let center = NotificationCenter.default
        center.removeObserver(self,name:NSWindow.didBecomeKeyNotification,object:nil)
        center.removeObserver(self,name:NSWindow.didResignKeyNotification,object:nil)
        guard let window else { return }
        center.addObserver(self,selector:#selector(windowActivationChanged),name:NSWindow.didBecomeKeyNotification,object:window)
        center.addObserver(self,selector:#selector(windowActivationChanged),name:NSWindow.didResignKeyNotification,object:window)
    }
    @objc private func windowActivationChanged() { updateSelectionAppearance() }
    /// Resolving inside the current appearance keeps a stale light-mode or old-accent
    /// CGColor out of the layer when the user switches either one.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateSelectionAppearance()
    }
    func updateSelectionAppearance() {
        guard let layer else { return }
        layer.borderWidth = isSelected ? 2 : 0
        guard isSelected else { layer.borderColor = nil; layer.backgroundColor = nil; return }
        let active = window?.isKeyWindow ?? false
        let tint = active ? NSColor.controlAccentColor : NSColor.unemphasizedSelectedContentBackgroundColor
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer.borderColor = tint.cgColor
            layer.backgroundColor = tint.withAlphaComponent(active ? 0.08 : 0.16).cgColor
        }
    }
}
final class PhotoCell: NSCollectionViewItem {
    private var tile: PhotoTileView { view as! PhotoTileView }
    private var task: Task<Void,Never>?
    override func loadView() { view = PhotoTileView(frame:.zero) }
    override var isSelected: Bool { didSet { tile.isSelected = isSelected } }
    override func prepareForReuse() { task?.cancel(); tile.picture.image = nil; super.prepareForReuse() }
    private func reset() {
        task?.cancel(); tile.picture.toolTip = nil; tile.picture.contentTintColor = nil
    }
    func configure(folder: BrowserFolder) {
        reset(); tile.isFolder = true; tile.caption.stringValue = folder.name
        for field in tile.marks { field.stringValue = "" }
        tile.picture.image = NSWorkspace.shared.icon(forFile:folder.path)
        task = Task { [weak self] in
            let image = await FolderIconLoader.image(path:folder.path,size:256)
            guard !Task.isCancelled else { return }
            self?.tile.picture.image = image
        }
        tile.setAccessibilityLabel("文件夹 \(folder.name)")
        tile.picture.contentTintColor = nil; tile.toolTip = "双击打开 \(folder.name)"
        tile.needsLayout = true
    }
    static let labelColors: [NSColor] = [.secondaryLabelColor,.systemRed,.systemYellow,.systemGreen,.systemBlue,.systemPurple]
    /// Flags and stars are drawn in `labelColor`, the same ink as the file name
    /// below them: white glyphs on the light tile background showed only their own
    /// shadow's edge and read as hollow, half-drawn shapes. The glow behind them is
    /// therefore light, which is what keeps them legible over a dark photo. Only the
    /// colour label carries a colour — tinting the stars made them read as a colour
    /// mark of their own.
    private static func mark(_ string: String,_ color: NSColor,size: CGFloat = PhotoTileView.markFont) -> NSAttributedString {
        guard !string.isEmpty else { return NSAttributedString() }
        let glow = NSShadow()
        glow.shadowColor = NSColor.textBackgroundColor.withAlphaComponent(0.9)
        glow.shadowBlurRadius = 3; glow.shadowOffset = .zero
        return NSAttributedString(string:string,attributes:[
            .font:NSFont.systemFont(ofSize:size,weight:.medium),
            .foregroundColor:color,.shadow:glow])
    }
    /// Writes the marks over a cell that already has its photo, so changing a rating
    /// costs one redraw of three labels instead of a cell rebuild.
    func updateMarks(_ asset: Asset) {
        tile.setAccessibilityLabel(Self.describe(asset))
        tile.flagMark.attributedStringValue = Self.mark(
            "\(asset.flag == 1 ? "⚑" : asset.flag == -1 ? "✕" : "")\(asset.missing ? " ⚠" : "")",
            asset.missing && asset.flag == 0 ? .systemOrange : .labelColor,
            size:PhotoTileView.markFont - 2)
        tile.labelMark.attributedStringValue = Self.mark(asset.label > 0 ? "●" : "",Self.labelColors[asset.label])
        tile.starMark.attributedStringValue = Self.mark(String(repeating:"★",count:asset.rating),.labelColor)
        tile.needsLayout = true
    }
    /// VoiceOver must hear the marks, not the ★ ⚑ glyphs the badge draws.
    private static func describe(_ asset: Asset) -> String {
        var parts = [asset.name]
        parts.append(asset.rating == 0 ? "未评分" : "\(asset.rating) 星")
        parts.append(asset.flag == 1 ? "保留" : asset.flag == -1 ? "拒绝" : "无旗标")
        parts.append(labelNames[asset.label])
        if asset.missing { parts.append("原文件不可访问") }
        return parts.joined(separator:"，")
    }
    /// Marking from the grid is keyboard, marking bar and context menu only; the
    /// tile itself just reports the marks.
    func configure(_ asset: Asset,service: ThumbnailService) {
        reset(); tile.isFolder = false; tile.caption.stringValue = asset.name; tile.toolTip = asset.name
        updateMarks(asset)
        tile.picture.image = NSImage(systemSymbolName:asset.missing ? "exclamationmark.triangle" : "photo",accessibilityDescription:asset.name)
        tile.needsLayout = true
        task = Task { [weak self] in
            do {
                let image = try await service.image(for:asset,pixels:512)
                guard !Task.isCancelled else { return }
                self?.tile.picture.image = NSImage(cgImage:image,size:.zero)
            } catch { if !Task.isCancelled { self?.tile.picture.toolTip = error.localizedDescription } }
        }
    }
}
