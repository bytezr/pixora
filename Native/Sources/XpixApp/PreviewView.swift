import SwiftUI
import AppKit
import QuickLookUI
import PhotoLibrary

struct PreviewView: View {
    let asset: Asset
    let selectionCount: Int
    let service: ThumbnailService
    var previous: () -> Void
    var next: () -> Void
    var mark: (Int?,Int?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var image: NSImage?
    @State private var error: String?
    @State private var actualSize = false
    @State private var systemPreview = true
    var body: some View {
        // Same shape as the main window: content underneath, Liquid Glass controls
        // floating over it, so the preview reads as one of the system's own.
        ZStack {
            previewContent.frame(maxWidth:.infinity,maxHeight:.infinity)
            GlassGroup(spacing:0) {
                VStack(spacing:0) {
                    topBar
                    Spacer(minLength:0)
                    bottomBar
                }
            }
        }.frame(minWidth:900,minHeight:650)
        .task(id:asset.id + String(systemPreview)) {
            guard !systemPreview else { image = nil; error = nil; return }
            image = nil; error = nil
            do { let cg = try await service.image(for:asset,pixels:4096); if !Task.isCancelled { image = NSImage(cgImage:cg,size:NSSize(width:cg.width,height:cg.height)) } }
            catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
    @ViewBuilder private var previewContent: some View {
        if systemPreview { SystemImagePreview(url:asset.url) }
        else if let image { ZoomImage(image:image,actualSize:actualSize) }
        else if let error { ContentUnavailableView("无法预览",systemImage:"photo.badge.exclamationmark",description:Text(error)) }
        else { ProgressView() }
    }
    private var topBar: some View {
        HStack(spacing:12) {
            Button { dismiss() } label: { Image(systemName:"xmark") }
                .keyboardShortcut(.cancelAction).help("关闭 Esc").accessibilityLabel("关闭预览")
            Text(asset.name).font(.headline).lineLimit(1).truncationMode(.middle)
            Spacer(minLength:8)
            Button("上一张",action:previous).keyboardShortcut(.leftArrow,modifiers:[])
            Button("下一张",action:next).keyboardShortcut(.rightArrow,modifiers:[])
            Picker("预览方式",selection:$systemPreview) {
                Text("系统预览").tag(true)
                Text("内嵌预览").tag(false)
            }.labelsHidden().frame(width:140)
            if !systemPreview {
                Picker("缩放",selection:$actualSize) { Text("适合窗口").tag(false); Text("预览 100%").tag(true) }
                    .pickerStyle(.segmented).labelsHidden().frame(width:176)
            }
        }.controlSize(.small).padding(.horizontal,14).frame(height:38)
            .glassBar(Capsule())
            .padding(.horizontal,12).padding(.top,12)
    }
    private var bottomBar: some View {
        // Ratings and flags are told apart by the gap between the groups, not by a rule.
        HStack(spacing:14) {
            if selectionCount > 1 { Text("标记作用于所选 \(selectionCount) 张").font(.caption).foregroundStyle(.secondary) }
            HStack(spacing:4) {
                ForEach(0...5,id:\.self) { value in
                    // With several photos selected the marks are written to all of them,
                    // so highlighting this one photo's rating would state a shared value
                    // the selection does not have.
                    Button(value == 0 ? "无评分" : "\(value)★") { mark(value,nil) }
                        .keyboardShortcut(KeyEquivalent(Character(String(value))),modifiers:.command)
                        .tint(selectionCount == 1 && asset.rating == value ? .accentColor : .secondary)
                }
            }
            HStack(spacing:4) {
                Button("保留 P") { mark(nil,1) }.keyboardShortcut("p",modifiers:[])
                Button("拒绝 X") { mark(nil,-1) }.keyboardShortcut("x",modifiers:[])
                Button("清除 U") { mark(nil,0) }.keyboardShortcut("u",modifiers:[])
            }
            Spacer(minLength:8)
            Text(systemPreview ? "Quick Look · 系统预览" : "内嵌预览图 · 双指缩放").font(.caption).foregroundStyle(.secondary)
        }.controlSize(.small).padding(.horizontal,14).frame(height:38)
            .glassBar(Capsule())
            .padding(.horizontal,12).padding(.bottom,12)
    }
}
/// Quick Look owns loading, color management and the native preview controls.
struct SystemImagePreview: NSViewRepresentable {
    let url: URL
    func makeNSView(context: Context) -> QLPreviewView {
        let view = QLPreviewView(frame:.zero,style:.normal)!
        view.shouldCloseWithWindow = false
        view.autostarts = false
        return view
    }
    func updateNSView(_ view: QLPreviewView, context: Context) {
        if view.previewItem?.previewItemURL != url { view.previewItem = url as NSURL }
    }
    static func dismantleNSView(_ view: QLPreviewView, coordinator: ()) { view.close() }
}

struct ZoomImage: NSViewRepresentable {
    let image: NSImage
    let actualSize: Bool
    func makeNSView(context: Context) -> ImagePreviewScrollView { ImagePreviewScrollView() }
    func updateNSView(_ scroll: ImagePreviewScrollView,context: Context) {
        scroll.display(image,actualSize:actualSize)
    }
}

/// Fit sizing must run after AppKit layout, when the clip view has real bounds.
final class ImagePreviewScrollView: NSScrollView {
    private let picture = NSImageView()
    private var actualSize = false
    private var lastViewport = NSSize.zero
    override init(frame frameRect: NSRect) {
        super.init(frame:frameRect)
        hasHorizontalScroller = true; hasVerticalScroller = true
        allowsMagnification = true; minMagnification = 0.05; maxMagnification = 8
        picture.imageScaling = .scaleProportionallyUpOrDown
        documentView = picture
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    func display(_ image: NSImage, actualSize: Bool) {
        guard picture.image !== image || self.actualSize != actualSize else { return }
        picture.image = image; self.actualSize = actualSize
        magnification = 1; lastViewport = .zero; needsLayout = true
    }
    override func layout() {
        super.layout()
        let viewport = contentSize
        guard viewport.width > 0, viewport.height > 0 else { return }
        if actualSize {
            if let size = picture.image?.size, picture.frame.size != size { picture.setFrameSize(size) }
        } else if viewport != lastViewport {
            lastViewport = viewport
            picture.setFrameSize(viewport)
        }
    }
}
