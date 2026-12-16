import SwiftUI
import AppKit
import PhotoLibrary
import PhotoWorkflow

/// The gallery view: the current photo large, with the folder's photos as a
/// filmstrip underneath. It shares the grid's assets, selection and marks, so
/// switching views keeps the page, the selection and everything already marked.
/// Subfolders only appear in the grid — folder navigation stays in the sidebar.
struct GalleryView: View {
    @Bindable var model: LibraryModel
    var open: (Asset) -> Void
    var key: (NSEvent) -> Bool
    /// The photo on stage, and a sharper image of the same photo fading in over it.
    @State private var base: NSImage?
    @State private var sharp: NSImage?
    @State private var sharpToken = 0
    @State private var failure: String?
    @State private var loading = false
    /// With nothing selected the gallery still has to show something, so it falls
    /// back to the first photo of the page rather than an empty stage.
    private var current: Asset? { model.currentPhoto ?? model.assets.first }
    var body: some View {
        VStack(spacing:0) {
            stage
            filmstrip
        }.task(id:current?.previewKey) { await load() }
    }
    /// 4096 px is what the preview sheet asks for, so both share one cache entry
    /// per photo instead of filling the disk with two sizes of the same image.
    /// A new photo cuts in at once; each sharper stage of it fades in over the last,
    /// and the neighbours are decoded next so stepping on needs no stages at all.
    private func load() async {
        guard let asset = current else { base = nil; sharp = nil; failure = nil; return }
        loading = true; failure = nil
        var shown = false
        do {
            try await showProgressively(asset,service:model.thumbnails) { image,sharpening in
                shown = true
                guard sharpening else { base = image; sharp = nil; return }
                if let sharp { base = sharp }
                withAnimation(.easeOut(duration:0.25)) { sharp = image; sharpToken += 1 }
            }
            if !Task.isCancelled { model.prefetchNeighbours(of:asset) }
        } catch {
            if !Task.isCancelled && !shown { base = nil; sharp = nil; failure = error.localizedDescription }
        }
        if !Task.isCancelled { loading = false }
    }
    @ViewBuilder private var stage: some View {
        ZStack {
            if let base {
                Image(nsImage:base).resizable().interpolation(.high).scaledToFit()
                    .overlay {
                        if let sharp {
                            Image(nsImage:sharp).resizable().interpolation(.high).scaledToFit()
                                .id(sharpToken).transition(.opacity)
                        }
                    }
                    .accessibilityLabel(current?.name ?? "照片")
            } else if let failure {
                ContentUnavailableView("无法预览",systemImage:"photo.badge.exclamationmark",description:Text(failure))
            } else if current == nil {
                ContentUnavailableView("此文件夹没有可显示的照片",systemImage:"photo",description:Text("子文件夹仍可在左侧目录树中打开。"))
            }
            if loading && base == nil { ProgressView() }
        }.frame(maxWidth:.infinity,maxHeight:.infinity)
            .overlay(GalleryScrollCatcher(step:{ model.navigate($0) },open:{ if let current { model.edit(current) } }))
            // The marking bar floats over the content, so the photo starts below it.
            .padding(.top,ChromeMetrics.top)
            .padding([.horizontal,.bottom],ChromeMetrics.margin)
    }
    /// The same cells as the grid, laid out horizontally: one click to change the
    /// stage, double-click to edit, Space or Return for the full preview.
    private var filmstrip: some View {
        PhotoGrid(assets:model.assets,folders:[],selection:$model.selection,
                  currentID:$model.gridCurrentID,focusRequest:model.gridFocusRequest,
                  thumbnailSize:model.filmstripThumbnailSize,service:model.thumbnails,axis:.horizontal,
                  topInset:0,bottomInset:0,
                  resetToken:"\(model.currentFolder?.path ?? "")#\(model.page)",
                  open:open,edit:{ model.edit($0) },openFolder:{ _ in },key:key,
                  rename:model.rename,trash:model.trashSelected,locate:model.locate)
            .frame(height:model.filmstripHeight)
            .accessibilityLabel("胶片条")
    }
}

/// Catches scrolling over the stage, which has nothing of its own to scroll, and
/// steps through the photos with it. `GalleryScroll` decides what counts as a step.
/// Lying over the stage it also gets the stage's clicks: a double-click edits the
/// photo, as it does in the inspector.
private struct GalleryScrollCatcher: NSViewRepresentable {
    var step: (Int) -> Void
    var open: () -> Void
    func makeNSView(context: Context) -> View { View() }
    func updateNSView(_ view: View,context: Context) { view.step = step; view.open = open }
    final class View: NSView {
        var step: ((Int) -> Void)?
        var open: (() -> Void)?
        private var scroll = GalleryScroll()
        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 { open?() } else { super.mouseDown(with:event) }
        }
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

/// Puts a photo up from the sharpest image already in memory, then each sharper
/// stage in turn, ahead of the grid's queue. `show` is told whether the image
/// replaces an earlier one of the same photo — the case to fade rather than cut.
/// A stage in between that fails is skipped; only the last one's error is thrown.
@MainActor
func showProgressively(_ asset: Asset,service: AssetPreviewService,show: (NSImage,_ sharpening: Bool) -> Void) async throws {
    func image(_ cg: CGImage) -> NSImage { NSImage(cgImage:cg,size:NSSize(width:cg.width,height:cg.height)) }
    let stages = ThumbnailService.previewStages(for:asset)
    var shown = 0
    for pixels in stages.reversed() {
        guard let hit = service.cachedImage(for:asset,pixels:pixels) else { continue }
        show(image(hit),false); shown = pixels; break
    }
    for pixels in stages where pixels > shown {
        do {
            let cg = try await service.image(for:asset,pixels:pixels,urgent:true)
            try Task.checkCancellation()
            show(image(cg),shown > 0); shown = pixels
        } catch where pixels != stages.last && !(error is CancellationError) {
            continue
        }
    }
}
