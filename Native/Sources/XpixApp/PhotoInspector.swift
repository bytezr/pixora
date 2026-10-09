import SwiftUI
import AppKit
import PhotoLibrary
import PhotoWorkflow

/// Looking at one photo and comparing several are the same job, so they are the
/// same feature: the inspector shows whatever is selected, full screen, and the
/// count decides the layout. One photo fills the screen; two to four sit side by
/// side. Everything else — the keys, the marking, the way it opens and closes —
/// is identical, so there is nothing to learn twice.
///
/// Nothing floats over the photo. A bar pinned to the top or the bottom covers
/// the thing being judged, and it is in the way exactly when the photo fills the
/// screen, which is most of the time. The file name sits under its photo, and
/// marking is the keyboard or the right button.
struct InspectorView: View {
    var model: LibraryModel
    /// One per viewing session, so the photos on screen zoom together.
    @State private var zoom = ZoomSync()
    private var assets: [Asset] { model.inspected }
    private var focused: Asset? { assets.first { $0.id == model.inspectorFocus } ?? assets.first }
    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            layout
        }
    }
    /// Two and three go in a row, four in a square: a fifth column would leave
    /// every photo a strip too narrow to judge.
    @ViewBuilder private var layout: some View {
        let shown = Array(assets.prefix(4))
        switch shown.count {
        case 0: ContentUnavailableView("没有可查看的照片",systemImage:"photo")
        case 1: tile(shown[0],alone:true)
        case 4:
            VStack(spacing:InspectorMetrics.gap) {
                HStack(spacing:InspectorMetrics.gap) { tile(shown[0]); tile(shown[1]) }
                HStack(spacing:InspectorMetrics.gap) { tile(shown[2]); tile(shown[3]) }
            }.padding(InspectorMetrics.gap)
        default:
            HStack(spacing:InspectorMetrics.gap) { ForEach(shown) { tile($0) } }
                .padding(InspectorMetrics.gap)
        }
    }
    private func tile(_ asset: Asset,alone: Bool = false) -> some View {
        InspectorTile(asset:asset,service:model.thumbnails,zoom:zoom,
                      // With one photo there is nothing to choose between, so it
                      // carries no selection ring.
                      selected:!alone && asset.id == focused?.id,
                      focus:{ model.inspectorFocus = asset.id },
                      menu:{ menu(for:asset) },
                      open:{ model.edit(asset) },
                      // Stepping only happens with one photo up; a comparison has no neighbours.
                      loaded:{ if alone { model.prefetchNeighbours(of:asset) } })
    }
    /// Built in AppKit because the photo is an `NSScrollView`: a SwiftUI context
    /// menu would never see the right button. `ActionMenuItem` is the grid's.
    private func menu(for asset: Asset) -> NSMenu {
        let menu = NSMenu()
        for value in 0...5 {
            let item = ActionMenuItem(title:value == 0 ? "清除评分" : "\(value) 星") { model.mark(ids:[asset.id],rating:value) }
            item.state = asset.rating == value ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        for (title,flag) in [("保留",1),("拒绝",-1),("清除旗标",0)] {
            let item = ActionMenuItem(title:title) { model.mark(ids:[asset.id],flag:flag) }
            item.state = asset.flag == flag ? .on : .off
            menu.addItem(item)
        }
        let labels = NSMenu()
        for value in 0...5 {
            let item = ActionMenuItem(title:labelNames[value]) { model.mark(ids:[asset.id],label:value) }
            item.state = asset.label == value ? .on : .off
            labels.addItem(item)
        }
        let labelItem = NSMenuItem(title:"色标",action:nil,keyEquivalent:"")
        labelItem.submenu = labels
        menu.addItem(labelItem)
        menu.addItem(.separator())
        menu.addItem(ActionMenuItem(title:"在 Finder 中显示") { NSWorkspace.shared.activateFileViewerSelecting([asset.url]) })
        menu.addItem(ActionMenuItem(title:"关闭查看") { model.closeInspector() })
        return menu
    }
}

enum InspectorMetrics {
    static let gap: CGFloat = 14
    static let caption: CGFloat = 22
}

/// One photo in the inspector: zoomable, with its name and marks underneath.
/// The image is the same 4096 px preview the gallery asks for, so moving between
/// the two costs no new decode.
private struct InspectorTile: View {
    let asset: Asset
    let service: AssetPreviewService
    let zoom: ZoomSync
    let selected: Bool
    var focus: () -> Void
    var menu: () -> NSMenu
    /// A double-click: the photo, in the edit drawer.
    var open: () -> Void
    /// Called once the large preview is up.
    var loaded: () -> Void = {}
    @State private var image: NSImage?
    @State private var failure: String?
    var body: some View {
        VStack(spacing:6) {
            ZStack {
                // The grid's thumbnail straight from memory until the task's own image
                // arrives, so opening a photo never draws a frame of black.
                if let image = image ?? cachedThumbnail { ZoomableImage(image:image,identity:asset.id,sync:zoom,focus:focus,menu:menu,open:open) }
                else if let failure {
                    ContentUnavailableView("无法预览",systemImage:"photo.badge.exclamationmark",description:Text(failure))
                } else { ProgressView() }
            }
            .frame(maxWidth:.infinity,maxHeight:.infinity)
            .overlay {
                if selected { RoundedRectangle(cornerRadius:4).strokeBorder(Color.accentColor,lineWidth:2) }
            }
            caption
        }
        .task(id:asset.previewKey) {
            image = nil; failure = nil
            var shown = false
            do {
                // A large preview takes 230–300 ms to decode; the stages cover it.
                try await showProgressively(asset,service:service) { next,_ in image = next; shown = true }
                if !Task.isCancelled { loaded() }
            } catch {
                if !Task.isCancelled && !shown { failure = error.localizedDescription }
            }
        }
        .accessibilityLabel(asset.name)
    }
    private var cachedThumbnail: NSImage? {
        (service.cachedImage(for:asset,pixels:4096) ?? service.cachedImage(for:asset,pixels:512)).map { NSImage(cgImage:$0,size:NSSize(width:$0.width,height:$0.height)) }
    }
    private var caption: some View {
        HStack(spacing:6) {
            Text(asset.name).lineLimit(1).truncationMode(.middle)
            if asset.rating > 0 { Text(String(repeating:"★",count:asset.rating)) }
            if asset.flag == 1 { Image(systemName:"flag.fill") } else if asset.flag == -1 { Image(systemName:"xmark") }
            if asset.label > 0 { Circle().fill(labelColors[asset.label]).frame(width:8,height:8) }
        }
        .font(.caption)
        .foregroundStyle(selected ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.white.opacity(0.75)))
        .frame(height:InspectorMetrics.caption)
    }
}

/// Comparing means looking at the same thing in each photo, so zooming or panning
/// one moves them all. The scroll views talk to each other directly rather than
/// through SwiftUI state: routing a scroll notch through a view update would
/// rebuild every photo on screen while the wheel is still turning.
@MainActor final class ZoomSync {
    private let views = NSHashTable<ZoomScrollView>.weakObjects()
    func register(_ view: ZoomScrollView) { views.add(view) }
    func broadcast(from origin: ZoomScrollView,magnification: CGFloat,centre: CGPoint) {
        for view in views.allObjects where view !== origin {
            view.apply(magnification:magnification,centre:centre)
        }
    }
}

/// Fit on arrival, then pinch or wheel to zoom; a double-click opens the photo in
/// the edit drawer. `NSScrollView` gives trackpad
/// magnification for free; the wheel has to be taken over, since its default is
/// to scroll a photo that has nowhere to scroll until it is zoomed in.
struct ZoomableImage: NSViewRepresentable {
    let image: NSImage
    /// Which photo this is: a sharper image of the same photo keeps the zoom.
    let identity: String
    var sync: ZoomSync
    var focus: () -> Void
    var menu: () -> NSMenu
    var open: () -> Void
    func makeNSView(context: Context) -> ZoomScrollView {
        let view = ZoomScrollView()
        view.sync = sync
        sync.register(view)
        return view
    }
    func updateNSView(_ view: ZoomScrollView,context: Context) {
        view.focusHandler = focus
        view.menuHandler = menu
        view.openHandler = open
        view.display(image,identity:identity)
    }
}

/// Keeps the photo in the middle once it is smaller than the window. A plain
/// `NSClipView` pins its document to the origin, which in an unflipped view is
/// the bottom left — so zooming out slid the photo into that corner instead of
/// shrinking it in place.
final class CentringClipView: NSClipView {
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var rect = super.constrainBoundsRect(proposedBounds)
        guard let documentView else { return rect }
        // Below 1:1 the visible rect, measured in document coordinates, is larger
        // than the document itself; that is the case to centre.
        if rect.width > documentView.frame.width { rect.origin.x = (documentView.frame.width - rect.width) / 2 }
        if rect.height > documentView.frame.height { rect.origin.y = (documentView.frame.height - rect.height) / 2 }
        return rect
    }
}

final class ZoomScrollView: NSScrollView {
    var focusHandler: (() -> Void)?
    var menuHandler: (() -> NSMenu)?
    var openHandler: (() -> Void)?
    weak var sync: ZoomSync?
    private var applying = false
    private let picture = NSImageView()
    private var lastViewport = NSSize.zero
    private var identity: String?
    private var drag: (mouse: NSPoint,bounds: NSPoint)?
    override init(frame: NSRect) {
        super.init(frame:frame)
        drawsBackground = false
        hasHorizontalScroller = false; hasVerticalScroller = false
        allowsMagnification = true
        // Half the fitted size is the floor. Making fit the floor meant the very
        // first thing anyone tried in the viewer — scrolling down to zoom out —
        // did nothing at all, which reads as broken rather than as a limit.
        minMagnification = 0.5; maxMagnification = 12
        picture.imageScaling = .scaleProportionallyUpOrDown
        picture.wantsLayer = true
        // The clip view has to be in place before the document it centres. A fresh
        // one does not inherit the scroll view's transparency — it draws its own
        // background, which is white — so it is turned off on the clip view itself.
        let clip = CentringClipView()
        clip.drawsBackground = false
        contentView = clip
        drawsBackground = false
        documentView = picture
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) unsupported") }
    /// The thumbnail is shown first and replaced by the full preview of the same
    /// photo once it decodes; resetting then would undo a zoom made in between.
    func display(_ image: NSImage,identity: String) {
        guard picture.image !== image else { return }
        picture.image = image
        guard identity != self.identity else {
            // A cross-fade rather than a cut, so sharpening does not read as a jump.
            let fade = CATransition(); fade.type = .fade; fade.duration = 0.25
            picture.layer?.add(fade,forKey:"sharpen")
            return
        }
        self.identity = identity
        magnification = 1; lastViewport = .zero; needsLayout = true
    }
    /// The document view is the viewport, and magnification does the rest.
    ///
    /// The viewport is read off `bounds`, never `contentSize`: `contentSize` is
    /// the clip view's, which *shrinks as the photo is magnified*. Measuring it
    /// here made every zoom look like a resize on the next layout pass, which
    /// reset the magnification to 1 — the zoom appeared not to work at all.
    override func layout() {
        super.layout()
        let viewport = bounds.size
        guard viewport.width > 0,viewport.height > 0,viewport != lastViewport else { return }
        lastViewport = viewport
        picture.setFrameSize(viewport)
        // Only a real resize returns the photo to fit.
        magnification = 1
    }
    /// Scrolling always zooms, whatever reported it. Deciding between zoom and pan
    /// by the device was the bug: a Magic Mouse and a trackpad both report precise
    /// deltas, so "wheel" scrolling panned as soon as the first notch had zoomed
    /// in. Panning a zoomed photo is dragging it, which no device is ambiguous
    /// about. The precise-delta scale is far smaller because those arrive by the
    /// dozen per gesture.
    override func scrollWheel(with event: NSEvent) {
        let delta = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.004 : 0.05)
        guard delta != 0 else { return }
        zoom(to:magnification * (1 + delta),at:event)
    }
    /// `NSScrollView` handles pinch itself, but only within its own limits; going
    /// through the same clamp keeps the trackpad and the wheel in step.
    override func magnify(with event: NSEvent) {
        zoom(to:magnification * (1 + event.magnification),at:event)
    }
    override func mouseDown(with event: NSEvent) {
        focusHandler?()
        drag = (event.locationInWindow,contentView.bounds.origin)
        super.mouseDown(with:event)
        // A double-click edits the photo; the wheel and a pinch are how it zooms.
        guard event.clickCount == 2 else { return }
        drag = nil
        openHandler?()
    }
    /// Drag to pan the zoomed photo. Measured from where the drag started in window
    /// coordinates, which do not move under the drag the way the clip view's own do,
    /// and where y grows upward: dragging up brings the lower part of the photo into
    /// view, so the visible rect moves down.
    override func mouseDragged(with event: NSEvent) {
        // Below 1 the whole photo is on screen and there is nothing to pan to.
        guard magnification > 1,let drag else { return }
        let proposed = NSPoint(x:drag.bounds.x - (event.locationInWindow.x - drag.mouse.x) / magnification,
                               y:drag.bounds.y - (event.locationInWindow.y - drag.mouse.y) / magnification)
        // `setBoundsOrigin` ignores the document's edges; the clip view knows them.
        let constrained = contentView.constrainBoundsRect(NSRect(origin:proposed,size:contentView.bounds.size))
        contentView.setBoundsOrigin(constrained.origin)
        reflectScrolledClipView(contentView)
        publish()
    }
    override func mouseUp(with event: NSEvent) {
        drag = nil
        super.mouseUp(with:event)
    }
    /// Right-clicking a photo also makes it the focused one, so what the menu acts
    /// on and what the keyboard acts on are never two different photos.
    override func menu(for event: NSEvent) -> NSMenu? {
        focusHandler?()
        return menuHandler?()
    }
    private func zoom(to factor: CGFloat,at event: NSEvent) {
        let point = contentView.convert(event.locationInWindow,from:nil)
        setMagnification(max(minMagnification,min(maxMagnification,factor)),centeredAt:point)
        publish()
    }
    /// Where the visible rect sits as a fraction of the photo, which is what lets
    /// photos of different shapes follow each other.
    private var unitCentre: CGPoint {
        let document = picture.frame.size
        guard document.width > 0,document.height > 0 else { return CGPoint(x:0.5,y:0.5) }
        return CGPoint(x:contentView.bounds.midX / document.width,y:contentView.bounds.midY / document.height)
    }
    private func publish() {
        guard !applying else { return }
        sync?.broadcast(from:self,magnification:magnification,centre:unitCentre)
    }
    func apply(magnification factor: CGFloat,centre: CGPoint) {
        applying = true
        defer { applying = false }
        magnification = max(minMagnification,min(maxMagnification,factor))
        let document = picture.frame.size
        let visible = contentView.bounds.size
        let origin = NSPoint(x:centre.x * document.width - visible.width / 2,
                             y:centre.y * document.height - visible.height / 2)
        let constrained = contentView.constrainBoundsRect(NSRect(origin:origin,size:visible))
        contentView.setBoundsOrigin(constrained.origin)
        reflectScrolledClipView(contentView)
    }
}

/// A borderless window the size of the screen, with the menu bar and Dock hidden
/// while it is up. A sheet cannot go full screen, and macOS's own full-screen
/// mode moves the app to another Space and animates for half a second — too slow
/// for something opened and closed on every photo.
@MainActor final class InspectorWindow {
    private var window: InspectorNSWindow?
    private var restoreOptions: NSApplication.PresentationOptions = []
    func show(_ model: LibraryModel) {
        if let window { window.makeKeyAndOrderFront(nil); return }
        let frame = (NSScreen.main ?? NSScreen.screens.first)?.frame ?? NSRect(x:0,y:0,width:1440,height:900)
        let window = InspectorNSWindow(contentRect:frame,styleMask:[.borderless],backing:.buffered,defer:false)
        window.isOpaque = true
        window.backgroundColor = .black
        window.level = .floating
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.fullScreenAuxiliary]
        window.contentView = NSHostingView(rootView:InspectorView(model:model))
        window.keyHandler = { [weak model] event in model?.handleInspectorKey(event) ?? false }
        window.closeHandler = { [weak model] in model?.closeInspector() }
        restoreOptions = NSApp.presentationOptions
        NSApp.presentationOptions = [.autoHideMenuBar,.autoHideDock]
        window.makeKeyAndOrderFront(nil)
        self.window = window
    }
    func close() {
        guard let window else { return }
        NSApp.presentationOptions = restoreOptions
        window.orderOut(nil)
        self.window = nil
    }
}

final class InspectorNSWindow: NSWindow {
    var keyHandler: ((NSEvent) -> Bool)?
    var closeHandler: (() -> Void)?
    // A borderless window is not key by default, and without keys the inspector
    // would be a picture with no way to mark it.
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    override func keyDown(with event: NSEvent) {
        if keyHandler?(event) != true { super.keyDown(with:event) }
    }
    override func resignKey() {
        super.resignKey()
        // Clicking another window drops an always-on-top borderless window into a
        // black rectangle over everything, so it leaves instead.
        closeHandler?()
    }
}
