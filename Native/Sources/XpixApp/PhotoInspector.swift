import SwiftUI
import AppKit
import PhotoLibrary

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
        InspectorTile(asset:asset,service:model.thumbnails,
                      // With one photo there is nothing to choose between, so it
                      // carries no selection ring.
                      selected:!alone && asset.id == focused?.id,
                      focus:{ model.inspectorFocus = asset.id },
                      menu:{ menu(for:asset) })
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
    let service: ThumbnailService
    let selected: Bool
    var focus: () -> Void
    var menu: () -> NSMenu
    @State private var image: NSImage?
    @State private var failure: String?
    var body: some View {
        VStack(spacing:6) {
            ZStack {
                if let image { ZoomableImage(image:image,focus:focus,menu:menu) }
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
        .task(id:asset.id) {
            image = nil; failure = nil
            do {
                let cg = try await service.image(for:asset,pixels:4096)
                if !Task.isCancelled { image = NSImage(cgImage:cg,size:NSSize(width:cg.width,height:cg.height)) }
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
        }
        .accessibilityLabel(asset.name)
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

/// Fit on arrival, then pinch or wheel to zoom. `NSScrollView` gives trackpad
/// magnification for free; the wheel has to be taken over, since its default is
/// to scroll a photo that has nowhere to scroll until it is zoomed in.
struct ZoomableImage: NSViewRepresentable {
    let image: NSImage
    var focus: () -> Void
    var menu: () -> NSMenu
    func makeNSView(context: Context) -> ZoomScrollView { ZoomScrollView() }
    func updateNSView(_ view: ZoomScrollView,context: Context) {
        view.focusHandler = focus
        view.menuHandler = menu
        view.display(image)
    }
}

final class ZoomScrollView: NSScrollView {
    var focusHandler: (() -> Void)?
    var menuHandler: (() -> NSMenu)?
    private let picture = NSImageView()
    private var lastViewport = NSSize.zero
    override init(frame: NSRect) {
        super.init(frame:frame)
        drawsBackground = false
        hasHorizontalScroller = false; hasVerticalScroller = false
        allowsMagnification = true
        // Fit is the floor: zooming out past the whole photo shows nothing useful.
        minMagnification = 1; maxMagnification = 12
        picture.imageScaling = .scaleProportionallyUpOrDown
        documentView = picture
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) unsupported") }
    func display(_ image: NSImage) {
        guard picture.image !== image else { return }
        picture.image = image
        magnification = 1; lastViewport = .zero; needsLayout = true
    }
    /// The document view is the viewport, and magnification does the rest: the
    /// photo is always fitted before it is zoomed.
    override func layout() {
        super.layout()
        let viewport = contentSize
        guard viewport.width > 0,viewport.height > 0,viewport != lastViewport else { return }
        lastViewport = viewport
        picture.setFrameSize(viewport)
        magnification = 1
    }
    override func scrollWheel(with event: NSEvent) {
        // A trackpad reports precise deltas and should pan the zoomed photo; a
        // mouse wheel reports coarse ones and zooms.
        guard !event.hasPreciseScrollingDeltas else { super.scrollWheel(with:event); return }
        zoom(to:magnification * (1 + event.scrollingDeltaY * 0.05),at:event)
    }
    override func mouseDown(with event: NSEvent) {
        focusHandler?()
        super.mouseDown(with:event)
        guard event.clickCount == 2 else { return }
        zoom(to:magnification > 1.01 ? 1 : 3,at:event)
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
