import Foundation
import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import PhotoLibrary
import XpixCore
import XpixConfig

/// Writes an edit out. The original is decoded at full size with the rendering the
/// app browses with — a RAW through Apple's standard rendering, trimmed like its
/// previews — so the copy looks like what was edited, not like the CLI's flat
/// starting point. `Pipeline.write` carries the EXIF, GPS and IPTC across.
public actor PhotoEditService {
    public init() {}
    private let pipeline = Pipeline()
    public func saveCopy(of asset: Asset,grade: ColorGrade) throws -> URL {
        let document = try Self.edited(asset,grade:grade,pipeline:pipeline)
        let url = Self.copyURL(for:asset.url)
        try pipeline.write(document,to:url,configuration:Configuration(),policy:.createNew)
        return url
    }
    /// The original at full size with the edit applied, the way it was seen while
    /// editing. Export uses it too, so an edit carried into the export drawer comes
    /// out of it exactly as it went in.
    public static func edited(_ asset: Asset,grade: ColorGrade,pipeline: Pipeline) throws -> ImageDocument {
        var document = try source(asset,pipeline:pipeline)
        document.image = try grade.apply(to:document.image)
        return document
    }
    public static func source(_ asset: Asset,pipeline: Pipeline) throws -> ImageDocument {
        try SourceRevision(asset).validate(asset)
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
    public static func copyURL(for source: URL) -> URL {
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
public actor EditRenderer {
    private let performance: RenderPerformance
    public init(performance: RenderPerformance = RenderPerformance()) { self.performance = performance }
    private let context = CIContext(options:[.workingColorSpace:CGColorSpace(name:CGColorSpace.extendedLinearSRGB)!,
                                             .cacheIntermediates:false])
    private var source: CIImage?
    private var scale: CGFloat = 1
    /// The image as it was handed in, before shrinking, for what is zoomed into.
    private var detailSource: CIImage?
    private var detailScale: CGFloat = 1
    private var loadedAsset: String?
    private var loadedSource: SourceRevision?
    private static let limit: CGFloat = 2560
    /// `originalLongEdge` is the file's own size, so radii measured in its pixels
    /// can be scaled to the preview's. Returns the preview's pixels per original pixel.
    @discardableResult
    private func load(_ image: CGImage,originalLongEdge: CGFloat) -> CGFloat {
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
    public func loadAsset(_ asset: Asset) throws -> (image: CGImage, scale: CGFloat, sourceSize: CGSize) {
        let measurement = performance.begin(.sourceLoad)
        var outcome = RenderPerformance.Outcome.failed
        defer { performance.end(measurement,outcome:Task.isCancelled ? .cancelled : outcome) }
        loadedAsset = nil; loadedSource = nil; source = nil; detailSource = nil
        let document = try PhotoEditService.source(asset,pipeline:pipeline)
        let size = document.image.extent.size
        let factor = min(1,4096 / max(size.width,size.height))
        let proxy = document.image.transformed(by:CGAffineTransform(scaleX:factor,y:factor))
        guard let image = context.createCGImage(proxy,from:proxy.extent,format:.RGBAh,
                                                colorSpace:CGColorSpace(name:CGColorSpace.extendedLinearSRGB))
        else { throw XpixError("无法读取编辑预览") }
        let scale = load(image,originalLongEdge:max(size.width,size.height))
        // Keep the full source graph for original-pixel region renders.
        detailSource = document.image
        detailScale = 1
        loadedAsset = asset.id
        loadedSource = SourceRevision(asset)
        outcome = .completed
        return (image,scale,size)
    }
    public func analysisImage() -> CGImage? {
        guard let source else { return nil }
        let factor = min(1,1536 / max(source.extent.width,source.extent.height))
        let proxy = source.transformed(by:CGAffineTransform(scaleX:factor,y:factor))
        return context.createCGImage(proxy,from:proxy.extent,format:.RGBA8,colorSpace:CGColorSpace(name:CGColorSpace.sRGB))
    }
    /// Part of the finished photo, sharper than the preview has it: what the photo
    /// is zoomed into. Rendered from the image as loaded, and only the part asked
    /// for, which is all Core Image computes.
    public struct DetailRequest: Equatable {
        public init(asset: String?, grade: ColorGrade, rect: CGRect, pixels: CGSize) {
            self.asset = asset; self.grade = grade; self.rect = rect; self.pixels = pixels
        }
        public var asset: String?
        public var grade: ColorGrade
        /// Fractions of the finished photo, from its top left.
        public var rect: CGRect
        /// The pixels it will be drawn over.
        public var pixels: CGSize
    }
    public struct Detail {
        public var source: SourceRevision
        public var asset: String?
        public var grade: ColorGrade
        /// Where the rendered pixels fall, in fractions of the finished photo:
        /// rounding to whole pixels moves them a little from what was asked.
        public var rect: CGRect
        public var image: CGImage
    }
    public func renderDetail(_ request: DetailRequest) -> Detail? {
        let measurement = performance.begin(.editDetail)
        var outcome = RenderPerformance.Outcome.failed
        defer { performance.end(measurement,outcome:Task.isCancelled ? .cancelled : outcome) }
        guard !Task.isCancelled,request.asset == loadedAsset,let loadedSource,let detailSource,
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
        outcome = .completed
        return Detail(source:loadedSource,asset:request.asset,grade:request.grade,rect:actual,image:cg)
    }
    public struct Request: Equatable, Sendable {
        public init(asset: String?, grade: ColorGrade, cropped: Bool, warning: Bool, selectedMask: UUID? = nil) {
            self.asset = asset; self.grade = grade; self.cropped = cropped
            self.warning = warning; self.selectedMask = selectedMask
        }
        public var asset: String?
        public var grade: ColorGrade
        /// False while transforming: turned and flipped, but neither straightened
        /// nor cropped — the transform tool draws those itself.
        public var cropped: Bool
        public var warning: Bool
        public var selectedMask: UUID? = nil
    }
    public struct Result: Sendable {
        public var source: SourceRevision
        public var grade: ColorGrade
        public var asset: String?
        public var preview: CGImage
        public var cropped: Bool
        /// Red where the highlights clip, blue where the shadows do, clear
        /// elsewhere; drawn over the preview, never into it.
        public var warning: CGImage?
        public var histogram: Histogram?
        public var mask: CGImage?
    }
    /// The preview, and the histogram of what it shows, counted off the rendered
    /// preview itself. A second, small rendering for it ran the whole filter graph
    /// again and doubled the cost of a frame.
    public func render(_ request: Request) -> Result? {
        let measurement = performance.begin(.editPreview)
        var outcome = RenderPerformance.Outcome.failed
        defer { performance.end(measurement,outcome:Task.isCancelled ? .cancelled : outcome) }
        guard !Task.isCancelled, request.asset == loadedAsset, let loadedSource, let source,
              let output = try? request.grade.apply(to:source,scale:scale,cropped:request.cropped) else { return nil }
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
        let histogramMeasurement = performance.begin(.histogram)
        let histogram = try? HistogramService.count(preview,maxDimension:640)
        performance.end(histogramMeasurement,outcome:histogram == nil ? .failed : .completed)
        outcome = .completed
        return Result(source:loadedSource,grade:request.grade,asset:request.asset,preview:preview,cropped:request.cropped,warning:warning,
                      histogram:histogram,mask:overlay)
    }
    /// 修改前: the same turns, flip and crop, no grading, so it lines up with 修改后.
    public func renderBefore(_ grade: ColorGrade) -> CGImage? {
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
