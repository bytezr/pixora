import SwiftUI
import AppKit
import PhotoLibrary

/// The gallery view: the current photo large, with the folder's photos as a
/// filmstrip underneath. It shares the grid's assets, selection and marks, so
/// switching views keeps the page, the selection and everything already marked.
/// Subfolders only appear in the grid — folder navigation stays in the sidebar.
struct GalleryView: View {
    @Bindable var model: LibraryModel
    var open: (Asset) -> Void
    var key: (NSEvent) -> Bool
    @State private var image: NSImage?
    @State private var failure: String?
    @State private var loading = false
    /// With nothing selected the gallery still has to show something, so it falls
    /// back to the first photo of the page rather than an empty stage.
    private var current: Asset? { model.selected.first ?? model.assets.first }
    var body: some View {
        VStack(spacing:0) {
            stage
            filmstrip
        }.task(id:current?.id) { await load() }
    }
    /// 4096 px is what the preview sheet asks for, so both share one cache entry
    /// per photo instead of filling the disk with two sizes of the same image.
    /// A RAW at that size is decoded from the sensor data (~300 ms), so the grid's
    /// cached thumbnail goes up first: stepping through photos must not leave the
    /// previous one on stage while the next decodes.
    private func load() async {
        guard let asset = current else { image = nil; failure = nil; return }
        loading = true; failure = nil
        // From memory before the first await, so the stage never shows the photo
        // stepped away from; otherwise the one queued ahead of the grid.
        if let hit = model.thumbnails.cachedImage(for:asset,pixels:4096) ?? model.thumbnails.cachedImage(for:asset,pixels:512) {
            image = NSImage(cgImage:hit,size:NSSize(width:hit.width,height:hit.height))
        } else if let quick = try? await model.thumbnails.image(for:asset,pixels:512,urgent:true), !Task.isCancelled {
            image = NSImage(cgImage:quick,size:NSSize(width:quick.width,height:quick.height))
        }
        do {
            let cg = try await model.thumbnails.image(for:asset,pixels:4096,urgent:true)
            if !Task.isCancelled { image = NSImage(cgImage:cg,size:NSSize(width:cg.width,height:cg.height)) }
        } catch {
            if !Task.isCancelled { image = nil; failure = error.localizedDescription }
        }
        if !Task.isCancelled { loading = false }
    }
    @ViewBuilder private var stage: some View {
        ZStack {
            if let image {
                Image(nsImage:image).resizable().interpolation(.high).scaledToFit()
                    .accessibilityLabel(current?.name ?? "照片")
            } else if let failure {
                ContentUnavailableView("无法预览",systemImage:"photo.badge.exclamationmark",description:Text(failure))
            } else if current == nil {
                ContentUnavailableView("此文件夹没有可显示的照片",systemImage:"photo",description:Text("子文件夹仍可在左侧目录树中打开。"))
            }
            if loading && image == nil { ProgressView() }
        }.frame(maxWidth:.infinity,maxHeight:.infinity)
            .overlay(GalleryScrollCatcher { model.navigate($0) })
            // The marking bar floats over the content, so the photo starts below it.
            .padding(.top,ChromeMetrics.top)
            .padding([.horizontal,.bottom],ChromeMetrics.margin)
    }
    /// The same cells as the grid, laid out horizontally: one click to change the
    /// stage, double-click for the full preview.
    private var filmstrip: some View {
        PhotoGrid(assets:model.assets,folders:[],selection:$model.selection,
                  thumbnailSize:ChromeMetrics.filmstripThumbnail,service:model.thumbnails,axis:.horizontal,
                  topInset:0,bottomInset:0,
                  resetToken:"\(model.currentFolder?.path ?? "")#\(model.page)",
                  open:open,openFolder:{ _ in },key:key,
                  rename:model.rename,trash:model.trashSelected)
            .frame(height:ChromeMetrics.filmstrip)
            .accessibilityLabel("胶片条")
    }
}

/// Catches scrolling over the stage, which has nothing of its own to scroll, and
/// steps through the photos with it. `GalleryScroll` decides what counts as a step.
private struct GalleryScrollCatcher: NSViewRepresentable {
    var step: (Int) -> Void
    func makeNSView(context: Context) -> View { View() }
    func updateNSView(_ view: View,context: Context) { view.step = step }
    final class View: NSView {
        var step: ((Int) -> Void)?
        private var scroll = GalleryScroll()
        override func scrollWheel(with event: NSEvent) {
            let phase: GalleryScroll.Phase
            if !event.momentumPhase.isEmpty { phase = .momentum }
            else if event.phase.contains(.began) || event.phase.contains(.mayBegin) { phase = .began }
            else if event.phase.contains(.ended) || event.phase.contains(.cancelled) { phase = .ended }
            else if event.phase.contains(.changed) { phase = .changed }
            else { phase = .none }
            let direction = scroll.step(deltaX:event.scrollingDeltaX,deltaY:event.scrollingDeltaY,
                                        precise:event.hasPreciseScrollingDeltas,phase:phase)
            if direction != 0 { step?(direction) }
        }
    }
}
