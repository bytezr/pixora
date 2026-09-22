import SwiftUI
import AppKit
import PhotoLibrary

/// Looking at one photo and comparing several are the same job, so they are the
/// same feature: the inspector shows whatever is selected, full screen, and the
/// count decides the layout. One photo fills the screen; two to four sit side by
/// side. Everything else — the keys, the marking bar, the way it opens and
/// closes — is identical, so there is nothing to learn twice.
struct InspectorView: View {
    @ObservedObject var model: LibraryModel
    /// Chrome is hidden until the pointer moves, then hides itself again: a photo
    /// being judged should be the only thing on screen.
    @State private var chromeVisible = true
    @State private var hideTask: Task<Void,Never>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var assets: [Asset] { model.inspected }
    private var focused: Asset? { assets.first { $0.id == model.inspectorFocus } ?? assets.first }
    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            layout
            if chromeVisible {
                GlassGroup(spacing:0) {
                    VStack(spacing:0) {
                        topBar
                        Spacer(minLength:0)
                        markingBar
                    }
                }.transition(.opacity)
            }
        }
        .onContinuousHover { phase in if case .active = phase { reveal() } }
        .onAppear { reveal() }
        .onDisappear { hideTask?.cancel() }
    }
    /// A pointer that has stopped moving means the photo is being looked at.
    private func reveal() {
        hideTask?.cancel()
        if !chromeVisible { withAnimation(reduceMotion ? nil : .easeOut(duration:0.15)) { chromeVisible = true } }
        hideTask = Task {
            try? await Task.sleep(for:.seconds(2.5))
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration:0.4)) { chromeVisible = false }
        }
    }
    /// Two and three go in a row, four in a square: a fourth column would make
    /// every photo a strip too narrow to judge.
    @ViewBuilder private var layout: some View {
        let shown = Array(assets.prefix(4))
        switch shown.count {
        case 0: ContentUnavailableView("没有可查看的照片",systemImage:"photo")
        case 1: tile(shown[0],single:true)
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
    private func tile(_ asset: Asset,single: Bool = false) -> some View {
        InspectorTile(asset:asset,service:model.thumbnails,
                      focused:!single && asset.id == focused?.id,
                      caption:!single)
            .contentShape(Rectangle())
            .onTapGesture { model.inspectorFocus = asset.id }
    }
    private var topBar: some View {
        HStack(spacing:12) {
            Button { model.closeInspector() } label: { Image(systemName:"xmark") }
                .help("关闭 Esc").accessibilityLabel("关闭查看")
            Text(focused?.name ?? "").font(.headline).lineLimit(1).truncationMode(.middle)
            Spacer(minLength:8)
            if assets.count > 1 {
                Text(model.inspecting.count > 4 ? "对比 4 / 已选 \(model.inspecting.count) 张" : "对比 \(assets.count) 张")
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
            } else if model.total > 0, let index = model.assets.firstIndex(where: { $0.id == focused?.id }) {
                Text("\(index + 1) / \(model.assets.count)").font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
        }.controlSize(.small).padding(.horizontal,14).frame(height:InspectorMetrics.bar)
            .glassBar(Capsule())
            .padding(.horizontal,InspectorMetrics.gap).padding(.top,InspectorMetrics.gap)
    }
    /// The marks apply to the focused photo, never to the whole comparison: the
    /// point of putting two frames side by side is to rate one of them.
    private var markingBar: some View {
        HStack(spacing:14) {
            HStack(spacing:4) {
                Button { model.markInspected(rating:0) } label: { Image(systemName:"star.slash") }.help("清除评分 0")
                ForEach(1...5,id:\.self) { value in
                    Button { model.markInspected(rating:value) } label: {
                        Image(systemName:(focused?.rating ?? 0) >= value ? "star.fill" : "star")
                    }.help("\(value) 星").accessibilityLabel("\(value) 星")
                }
            }
            HStack(spacing:4) {
                Button { model.markInspected(flag:1) } label: { Image(systemName:"flag.fill") }.help("保留 P")
                Button { model.markInspected(flag:-1) } label: { Image(systemName:"xmark") }.help("拒绝 X")
                Button { model.markInspected(flag:0) } label: { Image(systemName:"flag.slash") }.help("清除旗标 U")
            }
            HStack(spacing:4) {
                ForEach(0...5,id:\.self) { value in
                    Button { model.markInspected(label:value) } label: {
                        LabelSwatch(color:labelColors[value],isNone:value == 0,isSelected:focused?.label == value)
                    }.buttonStyle(.plain).help(labelNames[value]).accessibilityLabel(labelNames[value])
                }
            }
            Spacer(minLength:8)
            if assets.count == 1 {
                Button { model.navigate(-1) } label: { Image(systemName:"chevron.left") }.help("上一张 ←")
                Button { model.navigate(1) } label: { Image(systemName:"chevron.right") }.help("下一张 →")
            }
        }.buttonStyle(.borderless).controlSize(.small)
            .padding(.horizontal,14).frame(height:InspectorMetrics.bar)
            .glassBar(Capsule())
            .padding(.horizontal,InspectorMetrics.gap).padding(.bottom,InspectorMetrics.gap)
    }
}

enum InspectorMetrics {
    static let bar: CGFloat = 38
    static let gap: CGFloat = 14
}

/// One photo in the inspector. The image is the same 4096 px preview the gallery
/// asks for, so switching between them costs no new decode.
private struct InspectorTile: View {
    let asset: Asset
    let service: ThumbnailService
    let focused: Bool
    let caption: Bool
    @State private var image: NSImage?
    @State private var failure: String?
    var body: some View {
        VStack(spacing:6) {
            ZStack {
                if let image { Image(nsImage:image).resizable().interpolation(.high).scaledToFit() }
                else if let failure {
                    ContentUnavailableView("无法预览",systemImage:"photo.badge.exclamationmark",description:Text(failure))
                } else { ProgressView() }
            }
            .frame(maxWidth:.infinity,maxHeight:.infinity)
            .overlay {
                if focused {
                    RoundedRectangle(cornerRadius:4).strokeBorder(Color.accentColor,lineWidth:2)
                }
            }
            if caption {
                HStack(spacing:6) {
                    Text(asset.name).lineLimit(1).truncationMode(.middle)
                    if asset.rating > 0 { Text(String(repeating:"★",count:asset.rating)) }
                    if asset.flag == 1 { Image(systemName:"flag.fill") } else if asset.flag == -1 { Image(systemName:"xmark") }
                    if asset.label > 0 { Circle().fill(labelColors[asset.label]).frame(width:8,height:8) }
                }.font(.caption).foregroundStyle(.white.opacity(0.85))
            }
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
