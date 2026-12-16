import SwiftUI
import AppKit
import PhotoLibrary
import PhotoWorkflow

struct PhotoGrid: NSViewRepresentable {
    var assets: [Asset]
    var folders: [BrowserFolder]
    @Binding var selection: Set<String>
    @Binding var currentID: String?
    var focusRequest = 0
    var thumbnailSize: Double
    let service: AssetPreviewService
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
    /// Space and Return, and 查看 in the menu: the inspector.
    var open: (Asset) -> Void
    /// A double-click on a photo: the edit drawer. A folder opens either way.
    var edit: (Asset) -> Void = { _ in }
    var openFolder: (BrowserFolder) -> Void
    var key: (NSEvent) -> Bool
    var rename: (Asset) -> Void
    var trash: () -> Void
    var locate: (Asset) -> Void = { _ in }
    var count: Int { folders.count + assets.count }
    func id(at index: Int) -> String { index < folders.count ? folders[index].id : assets[index-folders.count].id }
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = axis == .horizontal ? FilmstripScrollView() : NSScrollView()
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
        grid.selectionChanged = { [weak grid,weak coordinator = context.coordinator] index,extend in
            guard let grid,let coordinator else { return }
            coordinator.publish(grid,preferred:index,extend:extend)
        }
        grid.openAction = { context.coordinator.open($0) }
        grid.doubleClickAction = { context.coordinator.doubleClick($0) }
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
            + value.assets.map { ItemStamp(id:$0.id,content:"\($0.path):\($0.previewKey):\($0.missing)",
                                          marks:"\($0.rating):\($0.flag):\($0.label)") }
    }
    func updateNSView(_ scroll: NSScrollView,context: Context) {
        let old = context.coordinator.parent; context.coordinator.parent = self
        guard let grid = scroll.documentView as? KeyboardCollectionView, let layout = grid.collectionViewLayout as? NSCollectionViewFlowLayout else { return }
        context.coordinator.updating = true
        let resized = old.thumbnailSize != thumbnailSize
        let itemSize = NSSize(width:thumbnailSize,height:thumbnailSize + (axis == .horizontal ? 44 : 28))
        if layout.itemSize != itemSize { layout.itemSize = itemSize; layout.invalidateLayout() }
        if scroll.contentInsets.top != topInset || scroll.contentInsets.bottom != bottomInset {
            scroll.contentInsets = NSEdgeInsets(top:topInset,left:0,bottom:bottomInset,right:0)
            scroll.scrollerInsets = NSEdgeInsets(top:topInset,left:0,bottom:bottomInset,right:0)
        }
        let previous = stamps(old), current = stamps(self)
        let ids = current.map(\.id)
        if previous.map(\.id) != ids || grid.numberOfItems(inSection:0) != count {
            grid.anchor = nil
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
                else if pair.0.marks != pair.1.marks || resized, index >= folders.count,
                        let cell = grid.item(at:path) as? PhotoCell {
                    cell.updateMarks(assets[index - folders.count],width:thumbnailSize)
                }
            }
            if !reload.isEmpty { grid.reloadItems(at:reload) }
        }
        // Set last, because reloadItems clears the selection of the items it
        // rebuilds — but only when it actually differs. Assigning
        // `selectionIndexPaths` discards the collection view's selection anchor,
        // the item a ⇧-click measures its range from, and writing it back on every
        // update left ⇧ and ⌘ both behaving like a plain click on one item.
        let wanted = Set((0..<count).filter { selection.contains(id(at:$0)) }.map { IndexPath(item:$0,section:0) })
        if grid.selectionIndexPaths != wanted {
            grid.anchor = nil
            grid.selectionIndexPaths = wanted
        }
        let index = GridSelection.currentIndex(in:ids,selection:selection,preferred:currentID)
        let moved = grid.currentIndex != index
        grid.currentIndex = index
        if context.coordinator.initialPosition || old.resetToken != resetToken {
            context.coordinator.initialPosition = false
            grid.layoutSubtreeIfNeeded()
            scroll.contentView.scroll(to:NSPoint(x:0,y:-topInset))
            scroll.reflectScrolledClipView(scroll.contentView)
        }
        let returning = old.focusRequest != focusRequest
        if returning {
            grid.anchor = index
            scroll.window?.makeFirstResponder(grid)
        }
        if returning || (axis == .horizontal && (moved || resized)) { grid.revealCurrent() }
        context.coordinator.updating = false
    }
    final class Coordinator: NSObject, NSCollectionViewDataSource, NSCollectionViewDelegate {
        var parent: PhotoGrid; var updating = false
        var initialPosition = true
        weak var grid: KeyboardCollectionView?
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
            cell.keyboardCurrent = grid?.keyboardIndex == indexPath.item
            cell.configureCaption(filmstrip:parent.axis == .horizontal)
            if indexPath.item < parent.folders.count { cell.configure(folder:parent.folders[indexPath.item]) }
            else {
                let asset = parent.assets[indexPath.item-parent.folders.count]
                cell.configure(asset,service:parent.service,width:parent.thumbnailSize)
            }
            return cell
        }
        func collectionView(_ collectionView: NSCollectionView,didSelectItemsAt indexPaths: Set<IndexPath>) {
            publish(collectionView,preferred:indexPaths.count == 1 ? indexPaths.first?.item : nil)
        }
        func collectionView(_ collectionView: NSCollectionView,didDeselectItemsAt indexPaths: Set<IndexPath>) { publish(collectionView) }
        /// Publishing an unchanged selection re-renders the whole window and, when the
        /// callback arrives inside an update pass, trips SwiftUI's publishing warning.
        func publish(_ grid: NSCollectionView,preferred: Int? = nil,extend: Bool? = nil) {
            guard !updating else { return }
            let visible = Set(grid.selectionIndexPaths.compactMap { $0.item < parent.count ? parent.id(at:$0.item) : nil })
            let modifiers = NSApplication.shared.currentEvent?.modifierFlags ?? []
            let ids = GridSelection.mergingPages(parent.selection,visibleIDs:Set((0..<parent.count).map { parent.id(at:$0) }),
                                                visibleSelection:visible,extend:extend ?? (modifiers.contains(.command) || modifiers.contains(.shift)))
            if ids != parent.selection { parent.selection = ids }
            if let preferred, preferred < parent.count {
                let id = parent.id(at:preferred)
                if visible.contains(id), parent.currentID != id { parent.currentID = id }
            }
        }
        func open(_ index: Int) {
            guard index < parent.count else { return }
            if index < parent.folders.count { parent.openFolder(parent.folders[index]) }
            else { parent.open(parent.assets[index-parent.folders.count]) }
        }
        func doubleClick(_ index: Int) {
            guard index < parent.count else { return }
            if index < parent.folders.count { parent.openFolder(parent.folders[index]) }
            else { parent.edit(parent.assets[index-parent.folders.count]) }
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
            parent.currentID = asset.id
            if asset.missing {
                menu.addItem(ActionMenuItem(title:"定位丢失文件…") { self.parent.locate(asset) })
                return menu
            }
            for (title,action) in [("查看", { self.parent.open(asset) }), ("编辑", { self.parent.edit(asset) }), ("在 Finder 中显示", { NSWorkspace.shared.activateFileViewerSelecting([asset.url]) }), ("用默认应用打开", { NSWorkspace.shared.open(asset.url); return () }), ("重命名…", { self.parent.rename(asset) }), ("移到废纸篓…", { self.parent.trash() })] {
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
/// A mouse wheel only turns vertically, and a horizontal scroll view ignores
/// vertical deltas, so the filmstrip did not move under the wheel at all. Vertical
/// scrolling moves the strip directly: down moves it toward later photos.
/// Re-sending the event with its axes swapped lost the deltas of precise events
/// (smooth-scrolling mice), and a line only moved 10 pt, which read as no response.
/// Horizontal swipes still go to the scroll view, keeping momentum and elasticity.
final class FilmstripScrollView: NSScrollView {
    /// Points per wheel line: about half a filmstrip thumbnail per notch.
    private let lineStep: CGFloat = 40
    override func scrollWheel(with event: NSEvent) {
        guard abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX),let document = documentView else {
            super.scrollWheel(with:event); return
        }
        let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * lineStep
        let clip = contentView
        let maxX = max(0,document.frame.width - clip.bounds.width)
        let x = min(max(0,clip.bounds.origin.x - delta),maxX)
        guard x != clip.bounds.origin.x else { return }
        clip.scroll(to:NSPoint(x:x,y:clip.bounds.origin.y))
        reflectScrolledClipView(clip)
    }
}
final class KeyboardCollectionView: NSCollectionView {
    var keyHandler: ((NSEvent)->Bool)?
    /// Return and Space on the selection.
    var openAction: ((Int)->Void)?
    var doubleClickAction: ((Int)->Void)?
    var contextAction: ((Int)->NSMenu?)?
    var selectionChanged: ((Int?,Bool) -> Void)?
    var currentIndex: Int? {
        didSet { if currentIndex != oldValue { updateKeyboardTarget() } }
    }
    private var hasKeyboardFocus = false
    var keyboardIndex: Int? { hasKeyboardFocus ? currentIndex : nil }
    private func updateKeyboardTarget() {
        for case let cell as PhotoCell in visibleItems() {
            cell.keyboardCurrent = keyboardIndex != nil && indexPath(for:cell)?.item == keyboardIndex
        }
    }
    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        hasKeyboardFocus = true; updateKeyboardTarget()
        return true
    }
    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        hasKeyboardFocus = false; updateKeyboardTarget()
        return true
    }
    /// The item a ⇧-click measures its run from: the last one clicked without it.
    var anchor: Int? { didSet { keyboardBase = nil } }
    private var keyboardBase: Set<Int>?
    func revealCurrent() {
        guard let currentIndex, let layout = collectionViewLayout as? NSCollectionViewFlowLayout else { return }
        layoutSubtreeIfNeeded()
        let path = IndexPath(item:currentIndex,section:0)
        if layout.scrollDirection == .horizontal {
            scrollToItems(at:[path],scrollPosition:.centeredHorizontally)
        } else if var frame = layout.layoutAttributesForItem(at:path)?.frame, let scroll = enclosingScrollView {
            // Keep an already visible tile in place, clear of the floating bars.
            frame.origin.y -= scroll.contentInsets.top
            frame.size.height += scroll.contentInsets.top + scroll.contentInsets.bottom
            scrollToVisible(frame)
        }
    }
    /// AppKit navigates from the first selected path after a programmatic
    /// selection. The inspector can return to any one of those paths.
    private func moveCurrent(_ event: NSEvent) -> Bool {
        guard (123...126).contains(event.keyCode),
              event.modifierFlags.intersection([.command,.option,.control]).isEmpty,
              let currentIndex, let layout = collectionViewLayout as? NSCollectionViewFlowLayout else { return false }
        let count = numberOfItems(inSection:0)
        var step = 1
        if event.keyCode >= 125, layout.scrollDirection == .vertical {
            // Use the laid-out first row so resizing, insets and spacing all agree.
            let y = layout.layoutAttributesForItem(at:IndexPath(item:0,section:0))?.frame.minY
            while step < count, layout.layoutAttributesForItem(at:IndexPath(item:step,section:0))?.frame.minY == y { step += 1 }
        }
        let next = currentIndex + (event.keyCode == 123 || event.keyCode == 126 ? -step : step)
        guard (0..<count).contains(next) else { return true }
        let extend = event.modifierFlags.contains(.shift) && allowsMultipleSelection
        if extend {
            if anchor == nil { anchor = currentIndex }
            let base = keyboardBase ?? Set(selectionIndexPaths.map(\.item))
            keyboardBase = base
            let run = GridSelection.extending(base,from:anchor ?? currentIndex,to:next)
            selectionIndexPaths = Set(run.map { IndexPath(item:$0,section:0) })
        } else {
            anchor = next
            selectionIndexPaths = [IndexPath(item:next,section:0)]
        }
        self.currentIndex = next
        selectionChanged?(next,extend)
        revealCurrent()
        return true
    }
    override func keyDown(with event: NSEvent) {
        if moveCurrent(event) { return }
        if event.modifierFlags.intersection([.command,.option,.control,.shift]) == .command, event.charactersIgnoringModifiers == "a" {
            keyboardBase = nil; selectAll(nil); selectionChanged?(currentIndex,true); return
        }
        if event.keyCode == 36 || event.charactersIgnoringModifiers == " " {
            if let index = currentIndex, selectionIndexPaths.contains(IndexPath(item:index,section:0)) { openAction?(index); return }
        }
        if keyHandler?(event) != true { super.keyDown(with:event) }
    }
    /// ⇧-click selects everything between the last clicked item and this one, the
    /// way Finder does. `NSCollectionView` does not do this itself — unlike
    /// `NSTableView`, it treats every modified click as a toggle, so a ⇧-click
    /// added one item instead of a run. ⌘-click stays the collection view's own.
    override func mouseDown(with event: NSEvent) {
        keyboardBase = nil
        guard let index = indexPathForItem(at:convert(event.locationInWindow,from:nil)) else {
            super.mouseDown(with:event); return
        }
        let extend = event.modifierFlags.contains(.shift) && allowsMultipleSelection
        if extend,let anchor {
            window?.makeFirstResponder(self)
            let run = GridSelection.extending(Set(selectionIndexPaths.map(\.item)),from:anchor,to:index.item)
            selectionIndexPaths = Set(run.map { IndexPath(item:$0,section:0) })
            // A programmatic selection never calls the delegate, so it is announced
            // here or the rest of the window never hears about it.
            selectionChanged?(index.item,true)
            return
        }
        super.mouseDown(with:event)
        selectionChanged?(index.item,extend || event.modifierFlags.contains(.command))
        anchor = GridSelection.anchor(after:index.item,extend:extend,previous:anchor)
        if event.clickCount == 2 { doubleClickAction?(index.item) }
    }
    override func menu(for event: NSEvent) -> NSMenu? {
        guard let index = indexPathForItem(at:convert(event.locationInWindow,from:nil)) else { return nil }
        return contextAction?(index.item)
    }
}
final class PhotoTileView: NSView {
    let picture = NSImageView()
    let caption = NSTextField(labelWithString:"")
    var captionBand: CGFloat = 28
    /// The mark band: flag on the left, colour label in the middle, rating on the
    /// right. Three stacks rather than one, so each mark keeps its place whatever
    /// the others are set to.
    let flagMark = NSStackView()
    let labelMark = NSStackView()
    let starMark = NSStackView()
    /// The band follows the marking bar's rhythm: a 24 pt row of marks inset from
    /// the tile's edge by the same gap the floating bars use, rather than a thin
    /// strip pressed against the top border.
    /// The band scales with the tile. The gallery's 84 pt filmstrip cells cannot
    /// carry the grid's 11 pt symbols: five stars plus a flag overrun the row, and a
    /// stack view does not clip, so the marks drew on top of each other.
    /// One symbol size covers every mark, SF Symbols being drawn to a common optical
    /// size — the Unicode glyphs this replaced each needed their own measured size.
    static func metrics(_ width: CGFloat) -> (symbol: CGFloat,spacing: CGFloat,height: CGFloat,inset: CGFloat) {
        // One flat 7 pt everywhere: marks are an overview, and a rating that scaled
        // with the thumbnail competed with the photo for weight at the large end.
        let symbol: CGFloat = 7
        // The band is the symbol's image box (9 pt at 7 pt nominal) plus 3 pt of air
        // above and below it. Lightroom, Capture One and Photo Mechanic all give the
        // marks their own padded strip in the cell rather than crowding the photo.
        return (symbol,1,symbol + 8,max(4,min(7,(width * 0.05).rounded())))
    }
    var marks: [NSStackView] { [flagMark,labelMark,starMark] }
    var isFolder = false
    var keyboardCurrent = false { didSet { if keyboardCurrent != oldValue { updateSelectionAppearance() } } }
    var isSelected = false { didSet { updateSelectionAppearance() } }
    override init(frame: NSRect) {
        super.init(frame:frame); wantsLayer = true; layer?.cornerRadius = 5
        picture.imageScaling = .scaleProportionallyUpOrDown
        picture.imageAlignment = .alignBottom
        caption.maximumNumberOfLines = 1; caption.lineBreakMode = .byTruncatingMiddle; caption.font = .systemFont(ofSize:12); caption.alignment = .center
        // No chip and no glow behind the marks: the band is outside the photo, so the
        // symbols sit on the tile's own background and are legible as they are.
        for stack in marks {
            stack.orientation = .horizontal; stack.spacing = 2; stack.alignment = .centerY
            stack.detachesHiddenViews = true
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
        // All the chrome is on one side: the marks sit directly above the file name and
        // the photo is aligned to its bottom edge, so the distance between a photo and
        // its own marks is the same whatever its aspect ratio, and every bit of slack
        // collects in one place above it. Marks over the photo were unreadable on a
        // portrait frame; marks above it left two gaps that both moved with the ratio.
        let metrics = Self.metrics(bounds.width)
        let markRow = isFolder ? 0 : metrics.height
        picture.frame = NSRect(x:inset,y:captionBand + markRow + (isFolder ? 15 : 0),width:max(1,bounds.width-inset*2),
                               height:max(1,bounds.height - captionBand - markRow - 2 - (isFolder ? 30 : 0)))
        caption.frame = NSRect(x:4,y:5,width:max(1,bounds.width-8),height:captionBand - 10)
        let margin = metrics.inset
        let available = max(0,bounds.width - margin*2)
        let gap = metrics.spacing * 2
        func width(_ stack: NSStackView) -> CGFloat { stack.fittingSize.width.rounded(.up) }
        // Flag left, rating right, colour dot centred — until the tile gets too narrow
        // for all three. The rating is never given up, being the mark that carries a
        // count; the dot goes first, the flag second. A mark that cannot fit is hidden
        // outright rather than squeezed into a box it overflows.
        let starWidth = min(width(starMark),available)
        var flagWidth = width(flagMark), labelWidth = width(labelMark)
        if flagWidth > 0, flagWidth + gap > available - starWidth { flagWidth = 0 }
        if labelWidth > 0, labelWidth + gap*2 > available - starWidth - flagWidth { labelWidth = 0 }
        let starX = bounds.width - margin - starWidth
        var labelX = (bounds.width - labelWidth)/2
        let low = margin + flagWidth + (flagWidth > 0 ? gap : 0), high = starX - gap - labelWidth
        if high >= low { labelX = min(max(labelX,low),high) }
        // All three sit on one centre line, in the row between photo and file name.
        let centre = captionBand + metrics.height/2
        func place(_ stack: NSStackView,_ x: CGFloat,_ width: CGFloat) {
            stack.isHidden = width == 0
            let height = max(metrics.height,stack.fittingSize.height.rounded(.up))
            stack.frame = NSRect(x:x,y:centre - height/2,width:width,height:height)
        }
        place(flagMark,margin,flagWidth)
        place(labelMark,labelX,labelWidth)
        place(starMark,starX,starWidth)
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
    /// The marking bar's own symbols, at one point size. Unicode glyphs drew from
    /// whatever font the cascade list happened to supply, so they matched neither
    /// each other nor the bar.
    func setMarks(flag: [(String,NSColor)],label: [(String,NSColor)],rating: [(String,NSColor)],width: CGFloat) {
        let metrics = Self.metrics(width)
        for (stack,symbols) in zip(marks,[flag,label,rating]) {
            stack.spacing = metrics.spacing
            for view in stack.arrangedSubviews { stack.removeArrangedSubview(view); view.removeFromSuperview() }
            for (symbol,colour) in symbols {
                let view = NSImageView()
                view.image = NSImage(systemSymbolName:symbol,accessibilityDescription:nil)?
                    .withSymbolConfiguration(.init(pointSize:metrics.symbol,weight:.medium))
                view.contentTintColor = colour
                view.imageScaling = .scaleNone
                view.setAccessibilityElement(false)
                stack.addArrangedSubview(view)
            }
        }
        needsLayout = true
    }
    func updateSelectionAppearance() {
        guard let layer else { return }
        let active = window?.isKeyWindow ?? false
        let focused = keyboardCurrent && isSelected && active
        caption.drawsBackground = focused
        caption.backgroundColor = focused ? .selectedContentBackgroundColor : .clear
        caption.textColor = focused ? .alternateSelectedControlTextColor : .labelColor
        caption.font = .systemFont(ofSize:12,weight:focused ? .semibold : .regular)
        setAccessibilityValue(focused ? "键盘当前项" : nil)
        layer.borderWidth = isSelected ? 2 : 0
        guard isSelected else { layer.borderColor = nil; layer.backgroundColor = nil; return }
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
    var keyboardCurrent: Bool {
        get { tile.keyboardCurrent }
        set { tile.keyboardCurrent = newValue }
    }
    override var isSelected: Bool { didSet { tile.isSelected = isSelected } }
    override func prepareForReuse() { task?.cancel(); tile.picture.image = nil; super.prepareForReuse() }
    func configureCaption(filmstrip: Bool) {
        tile.captionBand = filmstrip ? 44 : 28
        tile.caption.maximumNumberOfLines = filmstrip ? 2 : 1
        tile.caption.lineBreakMode = filmstrip ? .byWordWrapping : .byTruncatingMiddle
        tile.needsLayout = true
    }
    private func reset() {
        task?.cancel(); tile.picture.toolTip = nil; tile.picture.contentTintColor = nil
    }
    func configure(folder: BrowserFolder) {
        reset(); tile.isFolder = true; tile.caption.stringValue = folder.name
        tile.setMarks(flag:[],label:[],rating:[],width:0)
        // A folder icon has no marks to sit against, so it stays centred.
        tile.picture.imageAlignment = .alignCenter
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
    /// Flags and stars are drawn in `labelColor`, the same ink as the file name below
    /// them; only the colour label carries a colour, since tinting the stars made
    /// them read as a colour mark of their own.
    /// Writes the marks onto a cell that already has its photo, so changing a rating
    /// costs three small stacks instead of a cell rebuild.
    func updateMarks(_ asset: Asset,width: CGFloat) {
        tile.setAccessibilityLabel(Self.describe(asset))
        var flag: [(String,NSColor)] = []
        if asset.flag == 1 { flag.append(("flag.fill",.labelColor)) }
        else if asset.flag == -1 { flag.append(("xmark",.labelColor)) }
        if asset.missing { flag.append(("exclamationmark.triangle.fill",.systemOrange)) }
        tile.setMarks(flag:flag,
                      label:asset.label > 0 ? [("circle.fill",Self.labelColors[asset.label])] : [],
                      rating:Array(repeating:("star.fill",NSColor.labelColor),count:asset.rating),
                      width:width)
    }
    /// VoiceOver must hear the marks, not the symbols the band draws.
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
    func configure(_ asset: Asset,service: AssetPreviewService,width: CGFloat) {
        reset(); tile.isFolder = false; tile.caption.stringValue = asset.name; tile.toolTip = asset.name
        tile.picture.imageAlignment = .alignBottom
        updateMarks(asset,width:width)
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
