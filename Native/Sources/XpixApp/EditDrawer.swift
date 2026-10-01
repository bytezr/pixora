import SwiftUI
import AppKit
import PhotoLibrary
import XpixConfig
import XpixCore

/// Writes an edit out. The original is decoded at full size with the rendering the
/// app browses with — a RAW through Apple's standard rendering, trimmed like its
/// previews — so the copy looks like what was edited, not like the CLI's flat
/// starting point. `Pipeline.write` carries the EXIF, GPS and IPTC across.
actor PhotoEditService {
    private let pipeline = Pipeline()
    func saveCopy(of asset: Asset,grade: ColorGrade) throws -> URL {
        let document = try Self.edited(asset,grade:grade,pipeline:pipeline)
        let url = Self.copyURL(for:asset.url)
        try pipeline.write(document,to:url,configuration:Configuration())
        return url
    }
    /// The original at full size with the edit applied, the way it was seen while
    /// editing. Export uses it too, so an edit carried into the export drawer comes
    /// out of it exactly as it went in.
    static func edited(_ asset: Asset,grade: ColorGrade,pipeline: Pipeline) throws -> ImageDocument {
        var document = try source(asset,pipeline:pipeline)
        document.image = try grade.apply(to:document.image)
        return document
    }
    static func source(_ asset: Asset,pipeline: Pipeline) throws -> ImageDocument {
        var options = RAWOptions()
        options.rendering = .standard
        var document = try pipeline.open(asset.url,raw:options)
        if document.isRAW {
            // Half-float, so trimming does not cost the edit its precision.
            guard let full = pipeline.context.createCGImage(document.image,from:document.image.extent,format:.RGBAh,
                                                           colorSpace:CGColorSpace(name:CGColorSpace.extendedLinearSRGB))
            else { throw XpixError("RAW 渲染失败") }
            document.image = CIImage(cgImage:ThumbnailService.trimBlackEdges(full))
        }
        return document
    }
    /// Beside the original, `_edit` added; a second save does not overwrite the first.
    static func copyURL(for source: URL) -> URL {
        let folder = source.deletingLastPathComponent()
        let base = source.deletingPathExtension().lastPathComponent + "_edit"
        var name = base
        var suffix = 1
        while FileManager.default.fileExists(atPath:folder.appendingPathComponent(name).appendingPathExtension("jpg").path) {
            suffix += 1
            name = "\(base)-\(suffix)"
        }
        return folder.appendingPathComponent(name).appendingPathExtension("jpg")
    }
}

/// Renders the preview. The photo is decoded once, shrunk to screen size and kept
/// as pixels, so a slider move re-applies the numbers to a bitmap in memory
/// instead of going back to the file.
actor EditRenderer {
    private let context = CIContext(options:[.workingColorSpace:CGColorSpace(name:CGColorSpace.extendedLinearSRGB)!,
                                             .cacheIntermediates:false])
    private var source: CIImage?
    private var scale: CGFloat = 1
    /// The image as it was handed in, before shrinking, for what is zoomed into.
    private var detailSource: CIImage?
    private var detailScale: CGFloat = 1
    private static let limit: CGFloat = 2560
    /// `originalLongEdge` is the file's own size, so radii measured in its pixels
    /// can be scaled to the preview's. Returns the preview's pixels per original pixel.
    @discardableResult
    func load(_ image: CGImage,originalLongEdge: CGFloat) -> CGFloat {
        var input = CIImage(cgImage:image)
        detailSource = input
        detailScale = originalLongEdge > 0 ? max(input.extent.width,input.extent.height) / originalLongEdge : 1
        let long = max(input.extent.width,input.extent.height)
        if long > Self.limit {
            let f = CIFilter.lanczosScaleTransform()
            f.inputImage = input
            f.scale = Float(Self.limit / long)
            input = f.outputImage ?? input
        }
        guard let cached = context.createCGImage(input,from:input.extent.integral,format:.RGBAh,
                                                 colorSpace:CGColorSpace(name:CGColorSpace.extendedLinearSRGB))
        else { source = nil; return 1 }
        source = CIImage(cgImage:cached)
        scale = originalLongEdge > 0 ? min(long,Self.limit) / originalLongEdge : 1
        return scale
    }
    private let pipeline = Pipeline()
    func loadAsset(_ asset: Asset) throws -> (image: CGImage, scale: CGFloat, sourceSize: CGSize) {
        let document = try PhotoEditService.source(asset,pipeline:pipeline)
        let size = document.image.extent.size
        let factor = min(1,4096 / max(size.width,size.height))
        let proxy = document.image.transformed(by:CGAffineTransform(scaleX:factor,y:factor))
        guard let image = context.createCGImage(proxy,from:proxy.extent,format:.RGBAh,
                                                colorSpace:CGColorSpace(name:CGColorSpace.extendedLinearSRGB))
        else { throw XpixError("无法读取编辑预览") }
        let scale = load(image,originalLongEdge:max(size.width,size.height))
        return (image,scale,size)
    }
    func analysisImage() -> CGImage? {
        guard let source else { return nil }
        let factor = min(1,1536 / max(source.extent.width,source.extent.height))
        let proxy = source.transformed(by:CGAffineTransform(scaleX:factor,y:factor))
        return context.createCGImage(proxy,from:proxy.extent,format:.RGBA8,colorSpace:CGColorSpace(name:CGColorSpace.sRGB))
    }
    /// Part of the finished photo, sharper than the preview has it: what the photo
    /// is zoomed into. Rendered from the image as loaded, and only the part asked
    /// for, which is all Core Image computes.
    struct DetailRequest: Equatable {
        var asset: String?
        var grade: ColorGrade
        /// Fractions of the finished photo, from its top left.
        var rect: CGRect
        /// The pixels it will be drawn over.
        var pixels: CGSize
    }
    struct Detail {
        var asset: String?
        var grade: ColorGrade
        /// Where the rendered pixels fall, in fractions of the finished photo:
        /// rounding to whole pixels moves them a little from what was asked.
        var rect: CGRect
        var image: CGImage
    }
    func renderDetail(_ request: DetailRequest) -> Detail? {
        guard !Task.isCancelled,let detailSource,
              let output = try? request.grade.apply(to:detailSource,scale:detailScale) else { return nil }
        let e = output.extent
        let region = CGRect(x:e.minX + request.rect.minX * e.width,y:e.minY + (1 - request.rect.maxY) * e.height,
                            width:request.rect.width * e.width,height:request.rect.height * e.height).intersection(e)
        guard region.width >= 1,region.height >= 1 else { return nil }
        // No more pixels than there are to show; the image itself as the limit.
        let s = min(1,request.pixels.width / region.width)
        var image = output
        if s < 0.999 {
            let f = CIFilter.lanczosScaleTransform()
            f.inputImage = output
            f.scale = Float(s)
            image = f.outputImage ?? output
        }
        let rect = CGRect(x:region.minX * s,y:region.minY * s,width:region.width * s,height:region.height * s).integral
            .intersection(image.extent.integral)
        guard !Task.isCancelled,
              let cg = context.createCGImage(image,from:rect,format:.RGBA8,colorSpace:CGColorSpace(name:CGColorSpace.displayP3))
        else { return nil }
        // Back to fractions of the photo, top left first.
        let actual = CGRect(x:(rect.minX / s - e.minX) / e.width,y:1 - (rect.maxY / s - e.minY) / e.height,
                            width:rect.width / s / e.width,height:rect.height / s / e.height)
        return Detail(asset:request.asset,grade:request.grade,rect:actual,image:cg)
    }
    struct Request: Equatable {
        var asset: String?
        var grade: ColorGrade
        /// False while transforming: turned and flipped, but neither straightened
        /// nor cropped — the transform tool draws those itself.
        var cropped: Bool
        var warning: Bool
        var selectedMask: UUID? = nil
    }
    struct Result {
        var asset: String?
        var preview: CGImage
        var cropped: Bool
        /// Red where the highlights clip, blue where the shadows do, clear
        /// elsewhere; drawn over the preview, never into it.
        var warning: CGImage?
        var histogram: Histogram?
        var mask: CGImage?
    }
    /// The preview, and the histogram of what it shows, counted off the rendered
    /// preview itself. A second, small rendering for it ran the whole filter graph
    /// again and doubled the cost of a frame.
    func render(_ request: Request) -> Result? {
        guard !Task.isCancelled, let source else { return nil }
        let output = (try? request.grade.apply(to:source,scale:scale,cropped:request.cropped)) ?? source
        guard let preview = context.createCGImage(output,from:output.extent,format:.RGBA8,
                                                  colorSpace:CGColorSpace(name:CGColorSpace.displayP3))
        else { return nil }
        guard !Task.isCancelled else { return nil }
        let warning = request.warning ? clipping(preview) : nil
        var overlay: CGImage?
        if let selected = request.grade.masks.first(where:{ $0.id == request.selectedMask }),
           let mask = try? request.grade.maskImage(selected,sourceSize:source.extent.size,cropped:request.cropped) {
            let tint = mask.applyingFilter("CIColorMatrix",parameters:[
                "inputRVector":CIVector(x:0.5,y:0,z:0,w:0), "inputGVector":CIVector(x:0,y:0,z:0,w:0),
                "inputBVector":CIVector(x:0,y:0,z:0,w:0), "inputAVector":CIVector(x:0.5,y:0,z:0,w:0)])
            overlay = context.createCGImage(tint,from:tint.extent,format:.RGBA8,colorSpace:CGColorSpace(name:CGColorSpace.sRGB))
        }
        return Result(asset:request.asset,preview:preview,cropped:request.cropped,warning:warning,
                      histogram:try? HistogramService.count(preview,maxDimension:640),mask:overlay)
    }
    /// 修改前: the same turns, flip and crop, no grading, so it lines up with 修改后.
    func renderBefore(_ grade: ColorGrade) -> CGImage? {
        guard let source else { return nil }
        let output = (try? grade.geometryOnly.apply(to:source,scale:scale)) ?? source
        return context.createCGImage(output,from:output.extent,format:.RGBA8,
                                     colorSpace:CGColorSpace(name:CGColorSpace.displayP3))
    }
    /// Read off the rendered pixels as stored, not colour-managed: a vivid P3
    /// colour converted to sRGB would read as clipped when it is not. A channel at
    /// 255 is clipped highlight, all three at 0 clipped shadow.
    private let raw = CIContext(options:[.workingColorSpace:NSNull(),.outputColorSpace:NSNull()])
    private func clipping(_ preview: CGImage) -> CGImage? {
        let image = CIImage(cgImage:preview,options:[.colorSpace:NSNull()])
        func mask(_ component: CIImage,above threshold: Float,invert: Bool) -> CIImage {
            let f = CIFilter.colorThreshold()
            f.inputImage = component
            f.threshold = threshold
            guard let out = f.outputImage else { return component }
            return invert ? out.applyingFilter("CIColorInvert") : out
        }
        func tinted(_ mask: CIImage,_ r: CGFloat,_ g: CGFloat,_ b: CGFloat) -> CIImage {
            // The mask's grey becomes the alpha of a premultiplied solid colour.
            mask.applyingFilter("CIColorMatrix",parameters:[
                "inputRVector":CIVector(x:r,y:0,z:0,w:0),"inputGVector":CIVector(x:g,y:0,z:0,w:0),
                "inputBVector":CIVector(x:b,y:0,z:0,w:0),"inputAVector":CIVector(x:1,y:0,z:0,w:0),
                "inputBiasVector":CIVector(x:0,y:0,z:0,w:0)])
        }
        let high = mask(image.applyingFilter("CIMaximumComponent"),above:0.999,invert:false)
        let low = mask(image.applyingFilter("CIMaximumComponent"),above:0.001,invert:true)
        let overlay = tinted(low,0.1,0.35,1).composited(over:tinted(high,1,0.15,0.1)).cropped(to:image.extent)
        return raw.createCGImage(overlay,from:image.extent,format:.RGBA8,colorSpace:CGColorSpace(name:CGColorSpace.sRGB))
    }
}

/// A drawer shaped like the export one: the photo on the left under a floating
/// bar, the controls in a column on the right. 返回 and 导出 are the window
/// toolbar's buttons, as 返回 and 导出 are for exporting.
struct EditDrawer: View {
    @Bindable var model: LibraryModel
    @State private var renderer = EditRenderer()
    @State private var original: NSImage?
    /// The last rendered frame and the photo it is of. Shown only while that photo
    /// is the one being edited, so it need not be cleared to switch photos — and a
    /// frame handed in on the way back from exporting is not wiped by the reload.
    @State private var renderedImage: NSImage?
    @State private var renderedID: String?
    private var rendered: NSImage? { renderedID == model.editingAsset?.id ? renderedImage : nil }
    @State private var selectedMask: UUID?
    @State private var maskOverlay: NSImage?
    @State private var sourceSize: CGSize = .zero
    @State private var maskTool: ManualMaskTool = .brush
    @State private var maskErasing = false
    @State private var brushSize: Double = 8
    @State private var smartTolerance: Float = 35
    @State private var maskSelectionTask: Task<Void,Never>?
    @State private var maskRequestID: UUID?
    @State private var history = EditHistory()
    @State private var historyActions = EditHistoryActions()
    @State private var eraserHardness: Float = 60
    @State private var eraserStrength: Float = 100
    @State private var showMask = true
    @State private var maskBusy = false
    @State private var maskDrawing = false
    @State private var secondaryPanelHeight: CGFloat = 0
    private let maskService = PhotoMaskService()
    @State private var ready = false
    @State private var renderRequests: AsyncStream<EditRenderer.Request>.Continuation?
    /// Whether `rendered` is the finished photo or the whole one 变换 shows.
    @State private var renderedCropped = true
    @State private var warning: NSImage?
    /// 修改前 with the edit's turns, flip and crop; nil while it has none.
    @State private var before: NSImage?
    /// How far the photo is zoomed, 1 being fitted, and how far it is moved off
    /// centre, in points. Only while nothing is compared or transformed.
    @State private var zoom: CGFloat = 1
    @State private var pan: CGSize = .zero
    /// The sharper part of the photo drawn over the preview once zoomed past it,
    /// and what is wanted next.
    @State private var detail: EditRenderer.Detail?
    @State private var detailRegion: DetailRegion?
    private struct DetailRegion: Equatable { var rect: CGRect; var pixels: CGSize }
    /// The preview's pixels per original pixel, for showing the zoom as a percentage.
    @State private var previewScale: CGFloat = 1
    /// Where the split comparison's divider sits, as a fraction of the width.
    @State private var split: CGFloat = 0.5
    /// The colour the HSL sliders are showing.
    @State private var hslBand: ColorGrade.Band = .red
    /// The tonal range the 色彩平衡 tabs show.
    @State private var balanceRange: ColorGrade.Range = .shadows
    /// The photo's own colour temperature, which 色温 is shown against: a RAW's
    /// as-shot white balance, read from the file; nil for a photo without one.
    @State private var asShotKelvin: Double?
    /// Folded modules, by title; everything starts open.
    @State private var collapsed: Set<String> = []
    private static let bands: [(ColorGrade.Band,String,Color)] = [
        (.red,"红色",.red),(.orange,"橙色",.orange),(.yellow,"黄色",.yellow),(.green,"绿色",.green),
        (.aqua,"浅绿色",.cyan),(.blue,"蓝色",.blue),(.purple,"紫色",.purple),(.magenta,"洋红",.pink),
    ]
    /// The photo is taken from memory here, before the first frame, so it slides
    /// in with the drawer. Loaded in `.task`, it arrived after the slide and
    /// appeared in place — while on the way out it left with the drawer.
    init(model: LibraryModel) {
        self.model = model
        _original = State(initialValue:Self.cachedImage(model))
        // Coming back from the export drawer: the edit as it was left, not the
        // original first and the edit a render later.
        _renderedImage = State(initialValue:model.editPreview.map { NSImage(cgImage:$0,size:NSSize(width:$0.width,height:$0.height)) })
        _renderedID = State(initialValue:model.editPreview == nil ? nil : model.editingAsset?.id)
    }
    private static func cachedImage(_ model: LibraryModel) -> NSImage? {
        guard let asset = model.editingAsset else { return nil }
        for pixels in ThumbnailService.previewStages(for:asset).reversed() {
            if let hit = model.thumbnails.cachedImage(for:asset,pixels:pixels) {
                return NSImage(cgImage:hit,size:NSSize(width:hit.width,height:hit.height))
            }
        }
        return nil
    }
    var body: some View {
        HStack(spacing:0) {
            VStack(spacing:0) {
                preview
                filmstrip
            }
            controls
        }
        .background(ContentCanvas.color)
        // Esc leaves 变换 first, then the drawer.
        .background(EscapeToClose {
            if model.editTransforming { withAnimation(.snappy(duration:0.2)) { model.editTransforming = false } }
            else if model.editMasking { model.editMasking = false }
            else { model.closeEdit() }
        })
        .task(id:model.editingAsset?.id) { await load() }
        .focusedSceneValue(\.photoEditHistory,historyActions)
        .onAppear { syncHistoryActions() }
        .onChange(of:model.grade) { _,grade in
            guard ready else { return }
            history.record(grade:grade,selectedMask:selectedMask,time:Date.timeIntervalSinceReferenceDate)
            syncHistoryActions()
        }
        .onChange(of:selectedMask) { _,selected in
            if history.current.grade == model.grade { history.select(selected) }
        }
        .onChange(of:maskBusy) { _,_ in syncHistoryActions() }
        .onChange(of:model.editBusy) { _,_ in syncHistoryActions() }
        .onDisappear {
            cancelMaskSelection()
            historyActions.undoAction = nil; historyActions.redoAction = nil
            historyActions.canUndo = false; historyActions.canRedo = false
            if ready,let asset = model.editingAsset { model.persistEdit(model.grade,asset:asset) }
        }
        // One in-flight render and one pending value. Continuous dragging still
        // publishes completed frames, without building a queue of obsolete edits.
        .task(id:ready) {
            guard ready else { return }
            let (requests, continuation) = AsyncStream<EditRenderer.Request>.makeStream(bufferingPolicy:.bufferingNewest(1))
            renderRequests = continuation
            defer { continuation.finish() }
            continuation.yield(request)
            for await request in requests {
                guard !Task.isCancelled else { break }
                await render(request)
            }
        }
        .onChange(of:request) { _, request in renderRequests?.yield(request) }
        .task(id:PersistenceKey(asset:model.editingAsset?.id,grade:model.grade,ready:ready)) {
            guard ready,let asset = model.editingAsset else { return }
            let grade = model.grade
            try? await Task.sleep(for:.milliseconds(400))
            guard !Task.isCancelled else { return }
            model.persistEdit(grade,asset:asset)
        }
        .onChange(of:model.editMasking) { _,active in
            if active { model.editTransforming = false; model.editComparison = .off }
            else { cancelMaskSelection() }
        }
        .onChange(of:model.editTransforming) { _,active in if active { model.editMasking = false } }
        // A newer request cancels the one in flight, so while a slider moves no
        // detail is rendered only to be thrown away; the preview carries it.
        .task(id:detailRequest) {
            guard ready,let wanted = detailRequest else { return }
            // A moment's pause, so a pan or a slider still moving costs no render.
            try? await Task.sleep(for:.milliseconds(60))
            guard !Task.isCancelled else { return }
            guard let result = await renderer.renderDetail(wanted),!Task.isCancelled,
                  result.asset == model.editingAsset?.id else { return }
            detail = result
        }
        // Zoom belongs to one photo, looked at plainly.
        .onChange(of:model.editingAsset?.id) { _,_ in resetZoom() }
        .onChange(of:model.editComparison) { _,mode in
            resetZoom()
            if mode != .off { model.editMasking = false }
        }
        .onChange(of:model.editTransforming) { _,_ in resetZoom() }
        .task(id:BeforeKey(ready:ready,geometry:model.grade.geometryOnly,shown:model.editComparison != .off)) {
            guard ready,model.editComparison != .off,model.grade.hasGeometry else { before = nil; return }
            before = await renderer.renderBefore(model.grade).map(image)
        }
    }
    private struct PersistenceKey: Equatable { var asset: String?; var grade: ColorGrade; var ready: Bool }
    private func load() async {
        guard let asset = model.editingAsset else { return }
        ready = false
        cancelMaskSelection()
        selectedMask = nil; maskOverlay = nil; sourceSize = .zero
        await model.restoreEdit(asset)
        guard !Task.isCancelled,model.editingAsset?.id == asset.id else { return }
        // Switching from the filmstrip: the new photo from memory at once, rather
        // than the one just left staying up until it has loaded.
        original = Self.cachedImage(model) ?? original
        asShotKelvin = nil
        if ThumbnailService.rawExtensions.contains(asset.url.pathExtension.lowercased()) {
            let url = asset.url
            asShotKelvin = await Task.detached { CIRAWFilter(imageURL:url).map { Double($0.neutralTemperature) } }.value
        }
        do {
            let loaded = try await renderer.loadAsset(asset)
            guard !Task.isCancelled,model.editingAsset?.id == asset.id else { return }
            original = image(loaded.image); previewScale = loaded.scale; sourceSize = loaded.sourceSize
            selectedMask = model.grade.masks.first?.id
            history.reset(grade:model.grade,selectedMask:selectedMask)
            ready = true
            syncHistoryActions()
        } catch { if !Task.isCancelled { model.editStatus = error.localizedDescription } }
    }
    private func appendStroke(_ stroke: MaskStroke) {
        guard let index = model.grade.masks.firstIndex(where:{ $0.id == selectedMask }) else { return }
        model.grade.masks[index].appendSelection(stroke)
    }
    private func smartBrushSelection(_ points: [MaskPoint],_ erasing: Bool) {
        recognizedBrushSelection(points,erasing,ai:false)
    }
    private func aiBrushSelection(_ points: [MaskPoint],_ erasing: Bool) {
        recognizedBrushSelection(points,erasing,ai:true)
    }
    private func cancelMaskSelection() {
        maskSelectionTask?.cancel(); maskSelectionTask = nil
        maskRequestID = nil; maskBusy = false
    }
    private func startMaskSelection(_ operation: @escaping (CGImage) async throws -> Void) {
        guard ready,!maskBusy,let asset = model.editingAsset else { return }
        let requestID = UUID()
        maskRequestID = requestID; maskBusy = true
        model.editStatus = ""
        maskSelectionTask = Task {
            defer {
                if maskRequestID == requestID { maskBusy = false; maskRequestID = nil; maskSelectionTask = nil }
            }
            do {
                guard let cg = await renderer.analysisImage() else { return }
                try Task.checkCancellation()
                guard maskRequestID == requestID,model.editingAsset?.id == asset.id,model.editing,model.editMasking else { return }
                try await operation(cg)
            } catch is CancellationError {
                // Vision may finish its current inference, but cancelled work never reaches the document.
            } catch {
                if maskRequestID == requestID,model.editingAsset?.id == asset.id,model.editing,model.editMasking {
                    model.editStatus = error.localizedDescription
                }
            }
        }
    }
    private func recognizedBrushSelection(_ points: [MaskPoint],_ erasing: Bool,ai: Bool) {
        guard let asset = model.editingAsset,let id = selectedMask else { return }
        let tolerance = smartTolerance
        startMaskSelection { cg in
            let path = points.map { CGPoint(x:$0.x,y:$0.y) }
            let png: Data
            if ai { png = try await maskService.aiBrush(for:cg,path:path) }
            else { png = try await maskService.smartBrush(for:cg,seeds:path,tolerance:tolerance) }
            try Task.checkCancellation()
            guard model.editingAsset?.id == asset.id,model.editing,model.editMasking,selectedMask == id,
                  let index = model.grade.masks.firstIndex(where:{ $0.id == id }) else { return }
            model.grade.masks[index].appendSelection(MaskStroke(erasing:erasing,rasterPNG:png))
        }
    }
    private func createSmartMask(_ kind: PhotoMaskService.Kind) {
        guard let asset = model.editingAsset else { return }
        startMaskSelection { cg in
            let selections = try await maskService.selections(for:cg,kind:kind)
            try Task.checkCancellation()
            guard model.editingAsset?.id == asset.id,model.editing,model.editMasking else { return }
            let created = selections.map { selection in
                var mask = LocalMask(name:selection.name,basePNG:selection.png)
                mask.inverted = kind == .background
                return mask
            }
            guard !created.isEmpty else { return }
            selectedMask = kind.hasCombinedLayer ? created.first?.id : created.last?.id
            model.grade.masks.append(contentsOf:created)
        }
    }
    private func syncHistoryActions() {
        historyActions.canUndo = ready && !maskBusy && !model.editBusy && history.canUndo
        historyActions.canRedo = ready && !maskBusy && !model.editBusy && history.canRedo
        historyActions.undoAction = { restoreHistory(redo:false) }
        historyActions.redoAction = { restoreHistory(redo:true) }
    }
    private func restoreHistory(redo: Bool) {
        guard ready,!maskBusy,!model.editBusy else { return }
        guard let snapshot = redo ? history.redo() : history.undo() else { return }
        model.grade = snapshot.grade
        selectedMask = snapshot.selectedMask.flatMap { id in snapshot.grade.masks.contains { $0.id == id } ? id : nil }
        model.editStatus = ""
        syncHistoryActions()
    }
    private var request: EditRenderer.Request {
        var grade = model.grade
        // 变换 draws the angle and the crop over the whole photo itself, so moving
        // them is not a new render; only a turn or the mirror is.
        if model.editTransforming { grade.angle = 0; grade.crop = .full }
        return EditRenderer.Request(asset:model.editingAsset?.id,grade:grade,cropped:!model.editTransforming,
                                    warning:model.editClipWarning,selectedMask:model.editMasking && showMask ? selectedMask : nil)
    }
    private struct BeforeKey: Equatable { var ready: Bool; var geometry: ColorGrade; var shown: Bool }
    private func render(_ request: EditRenderer.Request) async {
        guard ready, !Task.isCancelled else { return }
        guard let result = await renderer.render(request),!Task.isCancelled else { return }
        // A frame finished for a photo already switched away from is not shown.
        guard result.asset == model.editingAsset?.id else { return }
        renderedImage = image(result.preview)
        renderedID = result.asset
        renderedCropped = result.cropped
        // The export drawer starts from this frame when the edit is carried into it.
        if result.cropped { model.editPreview = result.preview }
        maskOverlay = result.mask.map(image)
        warning = result.warning.map(image)
        model.editHistogram = result.histogram
    }
    private func image(_ cg: CGImage) -> NSImage { NSImage(cgImage:cg,size:NSSize(width:cg.width,height:cg.height)) }

    /// The gallery's filmstrip, under the photo: clicking a photo edits it. The
    /// selection is the library's own, so leaving the drawer finds it on the
    /// photo last edited.
    private var filmstrip: some View {
        PhotoGrid(assets:model.assets,folders:[],selection:$model.selection,
                  thumbnailSize:ChromeMetrics.filmstripThumbnail,service:model.thumbnails,axis:.horizontal,
                  topInset:0,bottomInset:0,
                  resetToken:"\(model.currentFolder?.path ?? "")#\(model.page)",
                  open:{ _ in },openFolder:{ _ in },key:{ _ in false },
                  rename:model.rename,trash:model.trashSelected)
            .frame(height:ChromeMetrics.filmstrip)
            .disabled(model.editBusy)
            .accessibilityLabel("胶片条")
            .onChange(of:model.selection) { _,selection in
                guard selection.count == 1,let id = selection.first,
                      let asset = model.assets.first(where: { $0.id == id }) else { return }
                model.switchEdit(to:asset)
            }
    }
    private var preview: some View {
        ZStack {
            ContentCanvas.color
            if let original {
                let after = rendered ?? original
                if model.editTransforming {
                    // The whole turned photo under the crop; until that frame
                    // arrives the finished one would put the crop in the wrong place.
                    if let rendered,!renderedCropped {
                        TransformEditor(image:rendered,grade:$model.grade,
                                        ratio:model.cropAspect.ratio(photo:rendered.size.width / max(1,rendered.size.height),
                                                                     portrait:model.cropPortrait),
                                        inset:EdgeInsets(top:max(ChromeMetrics.top,secondaryPanelHeight) + ChromeMetrics.margin,leading:28,bottom:28,trailing:28))
                            .accessibilityLabel(model.editingAsset?.name ?? "照片")
                    } else {
                        ProgressView()
                    }
                } else {
                    Group {
                        switch model.editComparison {
                        case .off:
                            ZoomablePhoto(image:after,detail:currentDetail,
                                          originalWidth:after.size.width / max(previewScale,1e-6),
                                          zoom:$zoom,pan:$pan,wantDetail:wantDetail,allowsPanning:!model.editMasking) { frame in
                                if model.editClipWarning,let warning {
                                    Image(nsImage:warning).resizable().interpolation(.none).allowsHitTesting(false)
                                        .frame(width:frame.width,height:frame.height)
                                        .position(x:frame.midX,y:frame.midY)
                                }
                                if model.editGuides { GuideOverlay(frame:frame) }
                                if model.editMasking,ready,selectedMask != nil {
                                    ManualMaskCanvas(frame:frame,overlay:maskOverlay,tool:maskTool,brushSize:brushSize,
                                                     sourceSize:sourceSize,grade:model.grade,erasing:maskErasing,
                                                     eraserHardness:eraserHardness,eraserStrength:eraserStrength,
                                                     commit:appendStroke,drawingChanged:{ maskDrawing = $0 },
                                                     smartSelection:smartBrushSelection,aiSelection:aiBrushSelection)
                                        .disabled(maskBusy)
                                }
                            }
                        case .sideBySide:
                            HStack(spacing:ChromeMetrics.margin) {
                                Image(nsImage:before ?? original).resizable().interpolation(.high).scaledToFit()
                                    .overlay(alignment:.topLeading) { Self.tag("修改前") }
                                shown(after).overlay(alignment:.topLeading) { Self.tag("修改后") }
                            }
                        case .split:
                            SplitComparison(before:before ?? original,after:after,fraction:$split)
                                .overlay { if model.editGuides { GuideOverlay() } }
                        }
                    }
                    .padding(ChromeMetrics.margin)
                    .accessibilityLabel(model.editingAsset?.name ?? "照片")
                }
            } else {
                ProgressView()
            }
        }.frame(maxWidth:.infinity,maxHeight:.infinity)
        .overlay(alignment:.top) {
            if model.editTransforming {
                GlassGroup(spacing:0) {
                    transformBar.secondaryToolPanel()
                        .onGeometryChange(for:CGFloat.self) { $0.size.height } action: { secondaryPanelHeight = $0 }
                }
                    .transition(.move(edge:.top).combined(with:.opacity))
            } else if model.editMasking {
                GlassGroup(spacing:0) {
                    MaskControls(masks:$model.grade.masks,selected:$selectedMask,
                                 tool:$maskTool,erasing:$maskErasing,tolerance:$smartTolerance,brushSize:$brushSize,
                                 eraserHardness:$eraserHardness,eraserStrength:$eraserStrength,showOverlay:$showMask,
                                 busy:maskBusy,canUndo:historyActions.canUndo,canRedo:historyActions.canRedo,
                                 undo:{ restoreHistory(redo:false) },redo:{ restoreHistory(redo:true) },createSmart:createSmartMask,
                                 finish:{ withAnimation(.snappy(duration:0.2)) { model.editMasking = false } })
                        .secondaryToolPanel()
                        .disabled(model.editBusy || !ready)
                }
                .opacity(maskDrawing ? 0 : 1)
                .allowsHitTesting(!maskDrawing)
                .accessibilityHidden(maskDrawing)
                .animation(.easeInOut(duration:0.15),value:maskDrawing)
                .transition(.move(edge:.top).combined(with:.opacity))
            }
        }
        .animation(.snappy(duration:0.2),value:model.editMasking)
        .animation(.snappy(duration:0.2),value:model.editTransforming)
        // A new ratio re-frames the crop: the largest of that shape, centred.
        .onChange(of:[model.cropAspect.rawValue,String(model.cropPortrait)]) { _,_ in fitCropToAspect() }
    }
    /// 变换's controls, floating over the top of the photo where the export
    /// drawer's bar floats: the crop's ratio, the quarter turns and the mirror,
    /// the angle, and the way back.
    private var transformBar: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack(spacing:12) {
                Label("变换",systemImage:"crop.rotate").fontWeight(.semibold)
                Spacer(minLength:0)
                Button { model.resetTransform() } label: { Label("还原",systemImage:"arrow.uturn.backward") }
                    .disabled(model.grade.quarterTurns == 0 && !model.grade.mirrored && model.grade.angle == 0
                              && model.grade.crop == .full && model.cropAspect == .free)
                    .help("撤销旋转、镜像与裁剪")
                SecondaryToolDoneButton(title:"完成变换") {
                    withAnimation(.snappy(duration:0.2)) { model.editTransforming = false }
                }
            }
            ViewThatFits(in:.horizontal) {
                HStack(spacing:16) { transformGeometryControls; transformAngleControls }
                VStack(alignment:.leading,spacing:12) { transformGeometryControls; transformAngleControls }
            }
        }.disabled(model.editBusy)
    }
    private var transformGeometryControls: some View {
        HStack(spacing:12) {
            Menu {
                Picker("裁剪比例",selection:$model.cropAspect) {
                    ForEach(CropAspect.allCases) { aspect in Text(aspect.title).tag(aspect) }
                }.pickerStyle(.inline).labelsHidden()
                Divider()
                Toggle("竖向",isOn:$model.cropPortrait)
                    .disabled(model.cropAspect == .free || model.cropAspect == .original || model.cropAspect == .square)
                Button("还原裁剪") { model.grade.crop = .full; model.cropAspect = .free }.disabled(model.grade.crop == .full)
            } label: {
                Label(model.cropAspect.title,systemImage:"aspectratio")
            }
            .menuStyle(.borderlessButton).fixedSize()
            .help("裁剪比例").accessibilityLabel("裁剪比例")
            HStack(spacing:4) {
                barButton("rotate.left","逆时针旋转 90°") { model.rotateEdit(clockwise:false) }
                barButton("rotate.right","顺时针旋转 90°") { model.rotateEdit(clockwise:true) }
                barButton("arrow.left.and.right.righttriangle.left.righttriangle.right","水平镜像") { model.mirrorEdit() }
            }
        }
    }
    private var transformAngleControls: some View {
        let angle = Binding<Float>(get:{ Float(model.grade.angle) },
                                   set:{ model.grade.angle = min(45,max(-45,Double($0))) })
        return HStack(spacing:8) {
            Text("角度").foregroundStyle(.secondary)
            ResetSlider(value:angle,range:-45...45,step:0.1,neutral:0)
                .frame(width:140)
                .help("拉直，双击归零；也可在裁剪框外拖动照片旋转")
                .accessibilityLabel("旋转角度")
            Text(String(format:"%.1f°",model.grade.angle == 0 ? 0 : model.grade.angle))
                .monospacedDigit().foregroundStyle(.secondary)
                .frame(width:44,alignment:.trailing)
                .onTapGesture(count:2) { model.grade.angle = 0 }
                .help("双击归零")
        }
    }
    /// The detail, once it is of the photo as it now stands: a slider moved since
    /// would put the old colours over the new, so until it catches up the
    /// preview shows alone.
    private var currentDetail: EditRenderer.Detail? {
        guard let detail,detail.asset == model.editingAsset?.id,detail.grade == model.grade,renderedCropped else { return nil }
        return detail
    }
    private func wantDetail(_ wanted: (rect: CGRect,pixels: CGSize)?) {
        detailRegion = wanted.map { DetailRegion(rect:$0.rect,pixels:$0.pixels) }
    }
    /// The region on screen with the edit as it now stands, so a slider moved
    /// while zoomed asks for the detail again.
    private var detailRequest: EditRenderer.DetailRequest? {
        guard let detailRegion,!model.editTransforming,model.editComparison == .off else { return nil }
        return EditRenderer.DetailRequest(asset:model.editingAsset?.id,grade:model.grade,
                                          rect:detailRegion.rect,pixels:detailRegion.pixels)
    }
    private func resetZoom() {
        zoom = 1; pan = .zero; detail = nil; detailRegion = nil
    }
    /// The edited photo with what the toolbar asks to be drawn over it.
    private func shown(_ image: NSImage) -> some View {
        Image(nsImage:image).resizable().interpolation(.high).scaledToFit()
            .overlay {
                if model.editClipWarning,let warning {
                    Image(nsImage:warning).resizable().interpolation(.none).allowsHitTesting(false)
                }
            }
            .overlay { if model.editGuides { GuideOverlay() } }
    }
    /// A symbol at the size of the bar's text rather than of a small control, on
    /// a target as tall as the bar allows.
    private func barButton(_ symbol: String,_ title: String,action: @escaping () -> Void) -> some View {
        Button(action:action) {
            Image(systemName:symbol).font(.system(size:15,weight:.medium))
                .frame(width:30,height:26).contentShape(Rectangle())
        }
        .help(title).accessibilityLabel(title)
    }
    private func fitCropToAspect() {
        guard let rendered,!renderedCropped,let ratio = model.cropAspect.ratio(photo:rendered.size.width / max(1,rendered.size.height),
                                                             portrait:model.cropPortrait) else { return }
        // Normalised width over height for that pixel ratio.
        let k = Double(ratio) / Double(rendered.size.width / max(1,rendered.size.height))
        var width = min(1,k),height = width / k
        if height > 1 { height = 1; width = k }
        model.grade.crop = ColorGrade.Crop(x:(1 - width) / 2,y:(1 - height) / 2,width:width,height:height)
    }
    static func tag(_ text: String) -> some View {
        Text(text).font(.caption2.weight(.medium))
            .padding(.horizontal,6).padding(.vertical,2)
            .background(.ultraThinMaterial,in:Capsule())
            .padding(6)
    }
    private var selectedMaskExists: Bool { model.grade.masks.contains { $0.id == selectedMask } }
    private var selectedMaskEnabled: Bool { model.grade.masks.first { $0.id == selectedMask }?.enabled == true }
    /// One tool panel, targeting the global grade or the selected layer's full grade.
    private var adjustmentGrade: Binding<ColorGrade> {
        Binding(get:{
            guard model.editMasking else { return model.grade }
            return model.grade.masks.first { $0.id == selectedMask }?.adjustments ?? ColorGrade()
        },set:{ value in
            if model.editMasking {
                guard let index = model.grade.masks.firstIndex(where:{ $0.id == selectedMask }) else { return }
                model.grade.masks[index].adjustments = value
            } else { model.grade = value }
        })
    }
    private var controls: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:10) {
                adjustmentTools.disabled(model.editMasking && (!selectedMaskExists || !selectedMaskEnabled))
                Text("调整只保存为参数，导出时才按原尺寸渲染，原图不变。")
                    .font(.caption2).foregroundStyle(.tertiary).fixedSize(horizontal:false,vertical:true)
            }
            .padding(.horizontal,12).padding(.top,ChromeMetrics.gap).padding(.bottom,12)
            .disabled(model.editBusy || !ready)
        }
        .frame(width:300)
    }
    private var adjustmentTools: some View {
        VStack(alignment:.leading,spacing:10) {
            section("影调",reset:{ $0.exposure = 0; $0.contrast = 0; $0.highlights = 0; $0.shadows = 0; $0.whites = 0; $0.blacks = 0 }) {
                row("曝光",adjustmentGrade.exposure,in:-3...3,step:0.05) { String(format:"%+.2f EV",$0) }
                row("对比度",adjustmentGrade.contrast,in:-100...100)
                row("高光",adjustmentGrade.highlights,in:-100...100)
                row("阴影",adjustmentGrade.shadows,in:-100...100)
                row("白色色阶",adjustmentGrade.whites,in:-100...100)
                row("黑色色阶",adjustmentGrade.blacks,in:-100...100)
            }
            section("白平衡",reset:{ $0.temperature = 0; $0.tint = 0 }) {
                // A RAW's colour temperature is its own, read from the file. A
                // JPEG's white balance is already baked into its colours, so,
                // as in Lightroom, it can only be shifted and is shown relative.
                if let base = asShotKelvin {
                    // The slider is the Kelvin scale itself: the knob sits where
                    // the photo's white balance is, as-shot where it was taken.
                    let kelvin = Binding<Float>(
                        get:{ Float(ColorGrade.kelvin(adjustmentGrade.wrappedValue.temperature,base:base)) },
                        // Kept inside what the grade accepts, for an as-shot value far
                        // from the middle of the scale.
                        set:{ adjustmentGrade.wrappedValue.temperature = min(400,max(-400,ColorGrade.temperature(kelvin:Double($0),base:base))) })
                    row("色温",kelvin,in:Self.kelvinRange,step:50,track:[.blue,.gray,.yellow],
                        neutral:Float(base),alwaysFormat:true) { "\(Int(($0 / 10).rounded()) * 10) K" }
                } else {
                    row("色温",adjustmentGrade.temperature,in:-100...100,track:[.blue,.gray,.yellow])
                }
                row("色调",adjustmentGrade.tint,in:-100...100,track:[.green,.gray,Color(red:0.85,green:0.2,blue:0.75)])
            }
            section("颜色",reset:{ $0.vibrance = 0; $0.saturation = 0 }) {
                row("自然饱和度",adjustmentGrade.vibrance,in:-100...100)
                row("饱和度",adjustmentGrade.saturation,in:-100...100)
            }
            section("效果",reset:{ $0.texture = 0; $0.clarity = 0; $0.dehaze = 0 }) {
                row("纹理",adjustmentGrade.texture,in:-100...100)
                row("清晰度",adjustmentGrade.clarity,in:-100...100)
                row("去雾",adjustmentGrade.dehaze,in:-100...100)
            }
            section("颗粒",reset:{ $0.grain = 0; $0.grainSize = ColorGrade().grainSize; $0.grainType = ColorGrade().grainType }) {
                Picker("颗粒类型",selection:adjustmentGrade.grainType) {
                    ForEach(Self.grainTypes,id:\.0) { type,title,_ in Text(title).tag(type) }
                }.pickerStyle(.segmented).labelsHidden().controlSize(.small)
                    .help(Self.grainTypes.first { $0.0 == adjustmentGrade.wrappedValue.grainType }?.2 ?? "")
                row("强度",adjustmentGrade.grain,in:0...100) { String(format:"%.0f",$0) }
                row("颗粒度",adjustmentGrade.grainSize,in:0...100,neutral:ColorGrade().grainSize,alwaysFormat:true) { String(format:"%.0f",$0) }
                    .disabled(adjustmentGrade.wrappedValue.grain == 0)
            }
            section("暗角",reset:{ $0.vignette = 0; $0.vignetteMidpoint = ColorGrade().vignetteMidpoint; $0.vignetteFeather = ColorGrade().vignetteFeather }) {
                row("数量",adjustmentGrade.vignette,in:-100...100)
                row("中点",adjustmentGrade.vignetteMidpoint,in:0...100,neutral:ColorGrade().vignetteMidpoint,alwaysFormat:true) { String(format:"%.0f",$0) }
                    .disabled(adjustmentGrade.wrappedValue.vignette == 0)
                row("羽化",adjustmentGrade.vignetteFeather,in:0...100,neutral:ColorGrade().vignetteFeather,alwaysFormat:true) { String(format:"%.0f",$0) }
                    .disabled(adjustmentGrade.wrappedValue.vignette == 0)
            }
            section("细节",reset:{ $0.sharpness = 0; $0.noiseReduction = 0; $0.colorNoiseReduction = 0 }) {
                row("锐化",adjustmentGrade.sharpness,in:0...100) { String(format:"%.0f",$0) }
                row("亮度降噪",adjustmentGrade.noiseReduction,in:0...100) { String(format:"%.0f",$0) }
                row("色彩降噪",adjustmentGrade.colorNoiseReduction,in:0...100) { String(format:"%.0f",$0) }
            }
            section("畸变矫正",target:$model.grade,reset:{ $0.distortion = 0 }) {
                // Geometry always belongs to the whole photo.
                row("扭曲度",$model.grade.distortion,in:-100...100)
            }.disabled(model.editMasking)
            section("曲线",reset:{ grade in
                for channel in ColorGrade.CurveChannel.allCases { grade[channel] = ColorGrade.CurvePoint.linear }
            }) {
                CurveAdjustment(grade:adjustmentGrade,histogram:model.editHistogram)
            }
            section("HSL",reset:{ $0.hsl = ColorGrade().hsl }) {
                hslBands
                let band = hslBand
                let hue = band.centre / 360
                row("色相",hsl(band,\.hue),in:-100...100,
                    track:[Color(hue:(hue - 30 / 360 + 1).truncatingRemainder(dividingBy:1),saturation:0.8,brightness:0.9),
                           Color(hue:hue,saturation:0.8,brightness:0.9),
                           Color(hue:(hue + 30 / 360).truncatingRemainder(dividingBy:1),saturation:0.8,brightness:0.9)])
                row("饱和度",hsl(band,\.saturation),in:-100...100,
                    track:[.gray,Color(hue:hue,saturation:0.9,brightness:0.9)])
                row("明亮度",hsl(band,\.luminance),in:-100...100,
                    track:[.black,Color(hue:hue,saturation:0.8,brightness:0.8),.white])
            }
            section("色彩平衡",reset:{ $0.grading = ColorGrade().grading }) {
                Picker("色调范围",selection:$balanceRange) {
                    ForEach(Self.ranges,id:\.0) { range,title in Text(title).tag(range) }
                }.pickerStyle(.segmented).labelsHidden().controlSize(.small)
                grading(balanceRange,Self.ranges.first { $0.0 == balanceRange }?.1 ?? "")
            }
            HStack {
                Spacer()
                Button("重置调色") {
                    var reset = adjustmentGrade.wrappedValue.geometryOnly
                    reset.distortion = adjustmentGrade.wrappedValue.distortion
                    reset.masks = adjustmentGrade.wrappedValue.masks
                    adjustmentGrade.wrappedValue = reset
                }
                    .disabled(adjustmentGrade.wrappedValue.isNeutral).controlSize(.small)
            }
        }
    }
    /// The RAW colour-temperature scale. Wider than a JPEG's relative ±100 because
    /// a RAW's white balance can be set anywhere, not only nudged.
    static let kelvinRange: ClosedRange<Float> = 2000...12000
    /// The six grains, under names of this project's own: plain words for how each looks.
    private static let grainTypes: [(ColorGrade.GrainType,String,String)] = [
        (.fine,"细腻","细小均匀的颗粒，集中在中间调"),
        (.silverRich,"银盐","细颗粒叠在颗粒团上，一直延伸到暗部，浓郁如银盐照片"),
        (.soft,"柔和","较大而柔和的颗粒，质感温和"),
        (.cubic,"立方","方形边缘的晶体颗粒"),
        (.tabular,"扁平","极细的扁平晶体，像现代扁平颗粒胶片，高光保持干净"),
        (.harsh,"粗粝","粗大、高反差的颗粒团，颗粒感强烈"),
    ]
    private static let ranges: [(ColorGrade.Range,String)] = [(.shadows,"阴影"),(.midtones,"中间调"),(.highlights,"高光")]
    private static let rainbow: [Color] = stride(from:0.0,through:1,by:1.0 / 6).map { Color(hue:$0,saturation:0.8,brightness:0.9) }
    /// One tonal range: the hue it leans to, over a rainbow, and how far.
    private func grading(_ range: ColorGrade.Range,_ title: String) -> some View {
        // The tab above already names the range, so there is no heading here.
        VStack(alignment:.leading,spacing:4) {
            row("色相",adjustmentGrade.grading[range.rawValue].hue,in:0...360,track:Self.rainbow) { String(format:"%.0f°",$0) }
            row("强度",adjustmentGrade.grading[range.rawValue].saturation,in:0...100) { String(format:"%.0f",$0) }
        }
    }
    /// The colours as tabs: a swatch each, the chosen one ringed, a dot under any
    /// colour that has been moved, so changes elsewhere are not forgotten.
    private var hslBands: some View {
        HStack(spacing:0) {
            ForEach(Self.bands,id:\.0) { band,title,color in
                Button { hslBand = band } label: {
                    VStack(spacing:3) {
                        Circle().fill(color).frame(width:16,height:16)
                            .overlay(Circle().strokeBorder(Color.primary.opacity(hslBand == band ? 0.9 : 0),lineWidth:2).padding(-3))
                        Circle().fill(adjustmentGrade.wrappedValue.hsl[band.rawValue].isNeutral ? Color.clear : Color.secondary)
                            .frame(width:4,height:4)
                    }
                    .frame(maxWidth:.infinity).padding(.vertical,4).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(title).accessibilityLabel(title)
                .accessibilityAddTraits(hslBand == band ? .isSelected : [])
            }
        }
    }
    /// One value of the chosen colour.
    private func hsl(_ band: ColorGrade.Band,_ path: WritableKeyPath<ColorGrade.HSL,Float>) -> Binding<Float> {
        Binding(get:{ adjustmentGrade.wrappedValue.hsl[band.rawValue][keyPath:path] },
                set:{ adjustmentGrade.wrappedValue.hsl[band.rawValue][keyPath:path] = $0 })
    }
    /// A module of the panel: a header that folds it away, and a reset for its
    /// values alone, shown once any of them has moved.
    private func section<Content: View>(_ title: String,target: Binding<ColorGrade>? = nil,reset: @escaping (inout ColorGrade) -> Void,
                                        @ViewBuilder content: () -> Content) -> some View {
        let target = target ?? adjustmentGrade
        var neutral = target.wrappedValue
        reset(&neutral)
        let changed = neutral != target.wrappedValue
        let open = !collapsed.contains(title)
        return VStack(alignment:.leading,spacing:8) {
            HStack(spacing:6) {
                Button {
                    withAnimation(.snappy(duration:0.2)) { if open { collapsed.insert(title) } else { collapsed.remove(title) } }
                } label: {
                    HStack(spacing:4) {
                        Image(systemName:"chevron.right").font(.caption2.weight(.semibold))
                            .rotationEffect(.degrees(open ? 90 : 0))
                        Text(title).font(.caption.weight(.semibold))
                        if changed { Circle().fill(Color.accentColor).frame(width:5,height:5) }
                    }.foregroundStyle(.secondary).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel(open ? "折叠\(title)" : "展开\(title)")
                Spacer()
                if changed {
                    Button("重置") { reset(&target.wrappedValue) }.buttonStyle(.plain)
                        .font(.caption2).foregroundStyle(.secondary).help("把\(title)恢复为原值")
                }
            }
            if open { content() }
            Divider().padding(.top,2)
        }
    }
    /// A label, its value, and the slider under them. Double-clicking the slider
    /// or the value puts it back to its neutral. `track` draws the scale's colours under a
    /// slider whose ends are colours rather than amounts.
    /// `neutral` is what a double-click returns to, zero unless given; with
    /// `alwaysFormat` the value is shown formatted even at zero — a colour
    /// temperature is never "0".
    private func row(_ title: String,_ value: Binding<Float>,in range: ClosedRange<Float>,step: Float = 1,
                     swatch: Color? = nil,track: [Color]? = nil,neutral: Float? = nil,alwaysFormat: Bool = false,
                     format: @escaping (Float) -> String = { String(format:"%+.0f",$0) }) -> some View {
        let neutral: Float = neutral ?? (range.contains(0) ? 0 : range.lowerBound)
        return VStack(spacing:2) {
            HStack(spacing:6) {
                if let swatch { Circle().fill(swatch).frame(width:8,height:8) }
                Text(title).font(.caption)
                Spacer(minLength:4)
                Text(value.wrappedValue == 0 && !alwaysFormat ? "0" : format(value.wrappedValue))
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    .onTapGesture(count:2) { value.wrappedValue = neutral }
                    .help("双击归零")
            }
            ResetSlider(value:value,range:range,step:step,neutral:neutral)
                .help("双击恢复默认值")
                .accessibilityLabel(title)
            if let track {
                LinearGradient(colors:track,startPoint:.leading,endPoint:.trailing)
                    .frame(height:3).clipShape(Capsule()).padding(.horizontal,6).opacity(0.8)
            }
        }
    }
}

/// Thirds, drawn in white over a thin dark line so they read on any photo; a
/// finer grid, for lining up a horizon while the photo is turned.
struct GuideOverlay: View {
    var divisions = 3
    /// Where the photo is, when it is larger than the view drawn in — zoomed in,
    /// the guides are drawn over the part on screen only; nil for the whole view.
    var frame: CGRect?
    var body: some View {
        Canvas { context,size in
            let r = frame ?? CGRect(origin:.zero,size:size)
            var path = Path()
            for i in 1..<divisions {
                let x = r.minX + r.width * CGFloat(i) / CGFloat(divisions),y = r.minY + r.height * CGFloat(i) / CGFloat(divisions)
                path.move(to:CGPoint(x:x,y:max(0,r.minY))); path.addLine(to:CGPoint(x:x,y:min(size.height,r.maxY)))
                path.move(to:CGPoint(x:max(0,r.minX),y:y)); path.addLine(to:CGPoint(x:min(size.width,r.maxX),y:y))
            }
            context.stroke(path,with:.color(.black.opacity(0.35)),lineWidth:2)
            context.stroke(path,with:.color(.white.opacity(0.75)),lineWidth:0.75)
        }.allowsHitTesting(false)
    }
}

/// 变换 on the photo itself: the whole turned photo, straightened by the angle
/// and grown to fill its frame as it will be written, the kept part clear and
/// the rest dimmed, thirds inside. Corners and edges resize the crop and the
/// inside moves it, keeping the ratio when one is set; dragging anywhere outside
/// the crop turns the photo about its centre, settling on multiples of 45°.
/// Everything is in fractions of the frame, as `Crop` is.
struct TransformEditor: View {
    /// Turned and flipped, neither straightened nor cropped.
    let image: NSImage
    @Binding var grade: ColorGrade
    /// Width over height in pixels, or nil for free.
    let ratio: CGFloat?
    /// Room kept around the photo, so there is always somewhere outside it to turn it from.
    let inset: EdgeInsets
    @State private var grip: Grip?
    @State private var start = ColorGrade.Crop.full
    @State private var startAngle = 0.0
    enum Grip { case move,rotate,left,right,top,bottom,topLeft,topRight,bottomLeft,bottomRight }
    private static let minimum = 0.05
    /// How close, in degrees, a turn has to come to a multiple of 45° to settle on it.
    private static let snap = 2.0
    var body: some View {
        GeometryReader { proxy in
            let space = CGSize(width:max(1,proxy.size.width - inset.leading - inset.trailing),
                               height:max(1,proxy.size.height - inset.top - inset.bottom))
            let box = Self.fitted(image.size,in:space)
            let origin = CGPoint(x:inset.leading + (space.width - box.width) / 2,y:inset.top + (space.height - box.height) / 2)
            let crop = grade.crop
            let rect = CGRect(x:crop.x * box.width,y:crop.y * box.height,width:crop.width * box.width,height:crop.height * box.height)
            let grown = ColorGrade.straightenScale(angle:grade.angle,aspect:box.width / max(1,box.height))
            ZStack(alignment:.topLeading) {
                Image(nsImage:image).resizable().interpolation(.high)
                    .frame(width:box.width,height:box.height)
                    .scaleEffect(grown).rotationEffect(.degrees(grade.angle))
                    .frame(width:box.width,height:box.height).clipped()
                Path { path in
                    path.addRect(CGRect(origin:.zero,size:box))
                    path.addRect(rect)
                }.fill(Color.black.opacity(0.55),style:FillStyle(eoFill:true))
                GuideOverlay(divisions:grip == .rotate ? 9 : 3)
                    .frame(width:rect.width,height:rect.height).offset(x:rect.minX,y:rect.minY)
                Rectangle().strokeBorder(.white,lineWidth:1.5)
                    .frame(width:rect.width,height:rect.height).offset(x:rect.minX,y:rect.minY)
                ForEach(Array(Self.handles(rect).enumerated()),id:\.offset) { _,point in
                    RoundedRectangle(cornerRadius:1.5).fill(.white)
                        .frame(width:10,height:10).shadow(color:.black.opacity(0.4),radius:1.5)
                        .offset(x:point.x - 5,y:point.y - 5)
                }
            }
            .frame(width:box.width,height:box.height)
            .offset(x:origin.x,y:origin.y)
            .frame(width:proxy.size.width,height:proxy.size.height,alignment:.topLeading)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance:0).onChanged { value in
                let local = CGPoint(x:value.startLocation.x - origin.x,y:value.startLocation.y - origin.y)
                if grip == nil { grip = Self.grip(at:local,in:rect) ?? .rotate; start = grade.crop; startAngle = grade.angle }
                guard let grip else { return }
                if grip == .rotate {
                    let centre = CGPoint(x:origin.x + box.width / 2,y:origin.y + box.height / 2)
                    // y grows downwards, so a growing angle is clockwise, as `angle` is.
                    let from = atan2(value.startLocation.y - centre.y,value.startLocation.x - centre.x)
                    let to = atan2(value.location.y - centre.y,value.location.x - centre.x)
                    var turn = Double(to - from) * 180 / .pi
                    if turn > 180 { turn -= 360 } else if turn < -180 { turn += 360 }
                    let angle = Self.settled(startAngle + turn)
                    if angle != grade.angle,angle.truncatingRemainder(dividingBy:45) == 0 {
                        NSHapticFeedbackManager.defaultPerformer.perform(.alignment,performanceTime:.now)
                    }
                    grade.angle = angle
                } else {
                    grade.crop = resized(start,grip,dx:value.translation.width / box.width,dy:value.translation.height / box.height,
                                         photo:box.width / max(1,box.height))
                }
            }.onEnded { _ in grip = nil })
            .help("拖动四角或四边调整裁剪，拖动内部移动；在裁剪框外拖动旋转，靠近 45° 的整数倍时吸附；Esc 完成")
        }
    }
    /// Inside the range, a tenth of a degree at a time, and on a multiple of 45°
    /// once close enough to one.
    static func settled(_ angle: Double) -> Double {
        let clamped = min(ColorGrade.angleRange.upperBound,max(ColorGrade.angleRange.lowerBound,angle))
        let nearest = (clamped / 45).rounded() * 45
        if abs(clamped - nearest) < snap { return nearest == 0 ? 0 : nearest }
        return (clamped * 10).rounded() / 10
    }
    private static func handles(_ r: CGRect) -> [CGPoint] {
        [CGPoint(x:r.minX,y:r.minY),CGPoint(x:r.midX,y:r.minY),CGPoint(x:r.maxX,y:r.minY),CGPoint(x:r.maxX,y:r.midY),
         CGPoint(x:r.maxX,y:r.maxY),CGPoint(x:r.midX,y:r.maxY),CGPoint(x:r.minX,y:r.maxY),CGPoint(x:r.minX,y:r.midY)]
    }
    private static func grip(at p: CGPoint,in r: CGRect) -> Grip? {
        let reach: CGFloat = 12
        let nearLeft = abs(p.x - r.minX) < reach,nearRight = abs(p.x - r.maxX) < reach
        let nearTop = abs(p.y - r.minY) < reach,nearBottom = abs(p.y - r.maxY) < reach
        let insideX = p.x > r.minX - reach && p.x < r.maxX + reach
        let insideY = p.y > r.minY - reach && p.y < r.maxY + reach
        switch (nearLeft,nearRight,nearTop,nearBottom) {
        case (true,_,true,_): return .topLeft
        case (_,true,true,_): return .topRight
        case (true,_,_,true): return .bottomLeft
        case (_,true,_,true): return .bottomRight
        case (true,_,_,_) where insideY: return .left
        case (_,true,_,_) where insideY: return .right
        case (_,_,true,_) where insideX: return .top
        case (_,_,_,true) where insideX: return .bottom
        default: return r.contains(p) ? .move : nil
        }
    }
    /// The crop after dragging `grip` by (dx, dy), kept inside the photo, no smaller
    /// than the minimum, and at the ratio when one is set.
    private func resized(_ c: ColorGrade.Crop,_ grip: Grip,dx: Double,dy: Double,photo: Double) -> ColorGrade.Crop {
        var left = c.x,top = c.y,right = c.x + c.width,bottom = c.y + c.height
        if grip == .move {
            let x = min(1 - c.width,max(0,c.x + dx)),y = min(1 - c.height,max(0,c.y + dy))
            return ColorGrade.Crop(x:x,y:y,width:c.width,height:c.height)
        }
        let m = Self.minimum
        switch grip {
        case .left,.topLeft,.bottomLeft: left = min(right - m,max(0,left + dx))
        case .right,.topRight,.bottomRight: right = max(left + m,min(1,right + dx))
        default: break
        }
        switch grip {
        case .top,.topLeft,.topRight: top = min(bottom - m,max(0,top + dy))
        case .bottom,.bottomLeft,.bottomRight: bottom = max(top + m,min(1,bottom + dy))
        default: break
        }
        guard let ratio else { return ColorGrade.Crop(x:left,y:top,width:right - left,height:bottom - top) }
        // Normalised width over height for the pixel ratio.
        let k = Double(ratio) / photo
        var width = right - left,height = bottom - top
        switch grip {
        case .left,.right:
            // Width leads; height follows about the middle.
            height = width / k
        case .top,.bottom:
            width = height * k
        default:
            // Corners: whichever side moved further leads.
            if abs(dx) >= abs(dy) { height = width / k } else { width = height * k }
        }
        // The fixed corner or edge is where the drag did not reach.
        let anchorX: Double,anchorY: Double
        switch grip {
        case .left,.topLeft,.bottomLeft: anchorX = c.x + c.width
        case .right,.topRight,.bottomRight: anchorX = c.x
        default: anchorX = c.x + c.width / 2
        }
        switch grip {
        case .top,.topLeft,.topRight: anchorY = c.y + c.height
        case .bottom,.bottomLeft,.bottomRight: anchorY = c.y
        default: anchorY = c.y + c.height / 2
        }
        // Room from the anchor to the photo's edge in the direction it grows.
        func room(_ anchor: Double,_ grows: Int) -> Double {
            grows < 0 ? anchor : grows > 0 ? 1 - anchor : 2 * min(anchor,1 - anchor)
        }
        let growX = [Grip.left,.topLeft,.bottomLeft].contains(grip) ? -1 : [Grip.right,.topRight,.bottomRight].contains(grip) ? 1 : 0
        let growY = [Grip.top,.topLeft,.topRight].contains(grip) ? -1 : [Grip.bottom,.bottomLeft,.bottomRight].contains(grip) ? 1 : 0
        let scale = min(1,room(anchorX,growX) / max(width,1e-9),room(anchorY,growY) / max(height,1e-9))
        width *= scale; height *= scale
        if width < m || height < m {
            let up = max(m / max(width,1e-9),m / max(height,1e-9)); width *= up; height *= up
        }
        let x = growX < 0 ? anchorX - width : growX > 0 ? anchorX : anchorX - width / 2
        let y = growY < 0 ? anchorY - height : growY > 0 ? anchorY : anchorY - height / 2
        return ColorGrade.Crop(x:min(max(0,x),1 - width),y:min(max(0,y),1 - height),width:min(1,width),height:min(1,height))
    }
    private static func fitted(_ image: CGSize,in space: CGSize) -> CGSize {
        guard image.width > 0,image.height > 0 else { return space }
        let scale = min(space.width / image.width,space.height / image.height)
        return CGSize(width:image.width * scale,height:image.height * scale)
    }
}

/// The edited photo, fitted, and zoomed with the wheel or a pinch about the
/// pointer, as the inspector zooms; dragged to pan once zoomed; a double-click
/// between fitted and 100%. Past the preview's own pixels the part on screen is
/// asked for again, sharper, and drawn over it. The overlay is given where the
/// photo is on screen, so what it draws stays in step at any zoom without being
/// drawn at the photo's zoomed size.
struct ZoomablePhoto<Overlay: View>: View {
    let image: NSImage
    let detail: EditRenderer.Detail?
    /// The finished photo's width in the original's pixels: where 100% is.
    let originalWidth: CGFloat
    @Binding var zoom: CGFloat
    @Binding var pan: CGSize
    /// Called with the part on screen and its pixels once the preview is too
    /// coarse for it, and with nil once it is not.
    var wantDetail: ((rect: CGRect,pixels: CGSize)?) -> Void
    var allowsPanning = true
    @ViewBuilder var overlay: (CGRect) -> Overlay
    @Environment(\.displayScale) private var displayScale
    @State private var panStart: CGSize?
    var body: some View {
        GeometryReader { proxy in
            let view = proxy.size
            let box = Self.fitted(image.size,in:view)
            let shown = CGSize(width:box.width * zoom,height:box.height * zoom)
            let frame = CGRect(x:(view.width - shown.width) / 2 + pan.width,y:(view.height - shown.height) / 2 + pan.height,
                               width:shown.width,height:shown.height)
            let full = max(1,originalWidth / max(1,box.width * displayScale))
            ZStack(alignment:.topLeading) {
                Image(nsImage:image).resizable().interpolation(.high)
                    .frame(width:frame.width,height:frame.height)
                    .position(x:frame.midX,y:frame.midY)
                if let detail {
                    Image(nsImage:NSImage(cgImage:detail.image,size:NSSize(width:detail.image.width,height:detail.image.height)))
                        .resizable().interpolation(.high)
                        .frame(width:detail.rect.width * frame.width,height:detail.rect.height * frame.height)
                        .position(x:frame.minX + detail.rect.midX * frame.width,y:frame.minY + detail.rect.midY * frame.height)
                }
                overlay(frame)
            }
            .frame(width:view.width,height:view.height)
            .clipped()
            .contentShape(Rectangle())
            .background(WheelZoom { factor,point in zoom(by:factor,at:point,box:box,view:view,full:full) })
            .gesture(DragGesture(minimumDistance:2).onChanged { value in
                guard allowsPanning,zoom > 1 else { return }
                let start = panStart ?? pan
                panStart = start
                pan = Self.clamped(CGSize(width:start.width + value.translation.width,height:start.height + value.translation.height),
                                   box:box,zoom:zoom,view:view)
            }.onEnded { _ in panStart = nil })
            .simultaneousGesture(SpatialTapGesture(count:2).onEnded { value in
                // Fitted to 100%, and back; a photo smaller than 100% fitted goes to twice.
                guard allowsPanning else { return }
                let target = zoom > 1.01 ? 1 : (full > 1.05 ? full : 2)
                zoom(by:target / zoom,at:value.location,box:box,view:view,full:full)
            })
            .overlay(alignment:.bottomTrailing) {
                if zoom > 1.001 {
                    Button { withAnimation(.snappy(duration:0.2)) { zoom = 1; pan = .zero } } label: {
                        Text("\(Int((shown.width * displayScale / max(1,originalWidth) * 100).rounded()))%")
                            .font(.caption2.weight(.medium).monospacedDigit())
                            .padding(.horizontal,7).padding(.vertical,3)
                            .background(.ultraThinMaterial,in:Capsule())
                    }
                    .buttonStyle(.plain).padding(8)
                    .help("当前缩放；点按适应窗口").accessibilityLabel("适应窗口")
                }
            }
            .onChange(of:DetailKey(frame:frame,view:view,image:image.size,scale:displayScale),initial:true) { _,key in
                wantDetail(Self.needed(key))
            }
            .help("滚轮或捏合缩放，拖动平移，双击在适应窗口与 100% 之间切换")
        }
    }
    private struct DetailKey: Equatable { var frame: CGRect; var view: CGSize; var image: CGSize; var scale: CGFloat }
    /// The part of the photo on screen, in fractions of it, and the pixels it
    /// covers — once those are more than the preview has.
    private static func needed(_ key: DetailKey) -> (rect: CGRect,pixels: CGSize)? {
        let f = key.frame
        guard f.width * key.scale > key.image.width * 1.05 else { return nil }
        let visible = f.intersection(CGRect(origin:.zero,size:key.view))
        guard visible.width > 1,visible.height > 1 else { return nil }
        let rect = CGRect(x:(visible.minX - f.minX) / f.width,y:(visible.minY - f.minY) / f.height,
                          width:visible.width / f.width,height:visible.height / f.height)
        return (rect,CGSize(width:visible.width * key.scale,height:visible.height * key.scale))
    }
    /// Zooms by `factor` keeping the point under `point` where it is: up to twice
    /// 100%, never below fitted.
    private func zoom(by factor: CGFloat,at point: CGPoint,box: CGSize,view: CGSize,full: CGFloat) {
        let next = min(max(2,full * 2),max(1,zoom * factor))
        guard next != zoom else { return }
        // The point, from the photo's centre, in fitted points.
        let q = CGPoint(x:(point.x - view.width / 2 - pan.width) / zoom,y:(point.y - view.height / 2 - pan.height) / zoom)
        let moved = CGSize(width:point.x - view.width / 2 - q.x * next,height:point.y - view.height / 2 - q.y * next)
        zoom = next
        pan = Self.clamped(moved,box:box,zoom:next,view:view)
    }
    /// No further than keeps the photo over the view, and centred on an axis it does not fill.
    private static func clamped(_ pan: CGSize,box: CGSize,zoom: CGFloat,view: CGSize) -> CGSize {
        let x = max(0,(box.width * zoom - view.width) / 2),y = max(0,(box.height * zoom - view.height) / 2)
        return CGSize(width:min(x,max(-x,pan.width)),height:min(y,max(-y,pan.height)))
    }
    private static func fitted(_ image: CGSize,in space: CGSize) -> CGSize {
        guard image.width > 0,image.height > 0 else { return space }
        let scale = min(space.width / image.width,space.height / image.height)
        return CGSize(width:image.width * scale,height:image.height * scale)
    }
}

/// The wheel and a trackpad pinch over the view it backs, as zoom factors at a
/// point in its own top-left coordinates. SwiftUI has no wheel gesture on macOS,
/// so a local event monitor reads them while the pointer is over this view.
private struct WheelZoom: NSViewRepresentable {
    var zoom: (CGFloat,CGPoint) -> Void
    func makeNSView(context: Context) -> Catcher { Catcher() }
    func updateNSView(_ view: Catcher,context: Context) { view.zoom = zoom }
    static func dismantleNSView(_ view: Catcher,coordinator: ()) { view.stop() }
    final class Catcher: NSView {
        var zoom: ((CGFloat,CGPoint) -> Void)?
        private var monitor: Any?
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching:[.scrollWheel,.magnify]) { [weak self] event in
                guard let self,let window,event.window === window else { return event }
                let point = convert(event.locationInWindow,from:nil)
                guard bounds.contains(point) else { return event }
                // The same rates as the inspector's, so a notch zooms alike in both.
                let factor = event.type == .magnify ? 1 + event.magnification
                    : 1 + event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.004 : 0.05)
                guard factor != 1 else { return nil }
                zoom?(factor,point)
                return nil
            }
        }
        func stop() { if let monitor { NSEvent.removeMonitor(monitor) }; monitor = nil }
        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
    }
}

/// One photo, edited on the right of a divider and as it was on the left. The
/// divider is dragged anywhere across the photo; both images are laid in the same
/// fitted box, so the halves line up pixel for pixel.
struct SplitComparison: View {
    let before: NSImage
    let after: NSImage
    @Binding var fraction: CGFloat
    var body: some View {
        GeometryReader { proxy in
            let box = Self.fitted(after.size,in:proxy.size)
            ZStack(alignment:.topLeading) {
                Image(nsImage:after).resizable().interpolation(.high)
                Image(nsImage:before).resizable().interpolation(.high)
                    .mask(alignment:.leading) { Rectangle().frame(width:box.width * fraction) }
                Rectangle().fill(.white).frame(width:1.5)
                    .shadow(color:.black.opacity(0.4),radius:1.5)
                    .offset(x:box.width * fraction - 0.75)
                Circle().fill(.white).frame(width:22,height:22)
                    .shadow(color:.black.opacity(0.35),radius:2)
                    .overlay(Image(systemName:"arrow.left.and.right").font(.system(size:10,weight:.bold)).foregroundStyle(.black.opacity(0.7)))
                    .offset(x:box.width * fraction - 11,y:box.height / 2 - 11)
                EditDrawer.tag("修改前")
                EditDrawer.tag("修改后").frame(width:box.width,alignment:.trailing)
            }
            .frame(width:box.width,height:box.height)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance:0).onChanged { value in
                fraction = min(1,max(0,value.location.x / box.width))
            })
            .onTapGesture(count:2) { fraction = 0.5 }
            .help("拖动分割线对比修改前后，双击回到中间")
            .position(x:proxy.size.width / 2,y:proxy.size.height / 2)
        }
    }
    private static func fitted(_ image: CGSize,in space: CGSize) -> CGSize {
        guard image.width > 0,image.height > 0 else { return space }
        let scale = min(space.width / image.width,space.height / image.height)
        return CGSize(width:image.width * scale,height:image.height * scale)
    }
}

/// A slider without tick marks — SwiftUI's `Slider(step:)` draws one per step on
/// macOS, a comb of them across a -100...100 range — that goes back to its
/// neutral on a double-click anywhere on it. SwiftUI's slider takes the clicks
/// itself, so a double-tap gesture on it was not reliably seen; this is the
/// AppKit slider with the double-click read off the event. The step is applied
/// to the value written back rather than to the knob, which stays continuous.
struct ResetSlider: NSViewRepresentable {
    @Binding var value: Float
    var range: ClosedRange<Float>
    var step: Float
    var neutral: Float
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> Control {
        let slider = Control(value:Double(value),minValue:Double(range.lowerBound),maxValue:Double(range.upperBound),
                             target:context.coordinator,action:#selector(Coordinator.changed(_:)))
        slider.controlSize = .small
        slider.isContinuous = true
        slider.numberOfTickMarks = 0
        slider.reset = { [weak coordinator = context.coordinator] in coordinator?.reset() }
        return slider
    }
    func updateNSView(_ slider: Control,context: Context) {
        context.coordinator.parent = self
        slider.minValue = Double(range.lowerBound)
        slider.maxValue = Double(range.upperBound)
        slider.isEnabled = context.environment.isEnabled
        if abs(slider.doubleValue - Double(value)) > 1e-6 { slider.doubleValue = Double(value) }
    }
    final class Coordinator: NSObject {
        var parent: ResetSlider
        init(_ parent: ResetSlider) { self.parent = parent }
        @objc func changed(_ sender: NSSlider) {
            let step = parent.step,range = parent.range
            let stepped = step > 0 ? (Float(sender.doubleValue) / step).rounded() * step : Float(sender.doubleValue)
            parent.value = min(range.upperBound,max(range.lowerBound,stepped))
        }
        func reset() { parent.value = parent.neutral }
    }
    final class Control: NSSlider {
        var reset: (() -> Void)?
        override func mouseDown(with event: NSEvent) {
            // The first click of the pair has already gone through as an ordinary
            // one; the second puts value and knob back together.
            guard event.clickCount == 2 else { super.mouseDown(with:event); return }
            reset?()
        }
    }
}
