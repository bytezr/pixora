import Foundation
import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import PhotoLibrary
import XpixCore
import XpixConfig

/// Prepared once, with all recipes resolved before any output is written.
public struct PhotoExportRequest: Sendable {
    public let assets: [Asset]
    public let settings: ExportSettings
    public let configuration: Configuration
    public let destination: URL
    let edits: [String:EditSnapshot]
}

/// Export runs the CLI's own processing core — the app links `XpixCore` rather
/// than copying it, so a film preset means the same thing in both places and
/// there is one implementation to fix. Presets are built in and the watermark is
/// text, so nothing here needs a file from outside the sandbox.
public actor PhotoExportService {
    private let versions: AssetPreviewService?
    public nonisolated let performance: RenderPerformance
    public init(versions: AssetPreviewService? = nil,performance: RenderPerformance = RenderPerformance()) {
        self.versions = versions; self.performance = performance
    }
    public struct Report: Sendable {
        public var written = 0
        public var failures: [String] = []
        public var cancelled = false
    }
    private let pipeline = Pipeline()
    /// The photo, read once and shrunk once, kept for the preview grid: every
    /// preset is then applied to the small version instead of re-reading a RAW
    /// file six times.
    private var previewSource: (source: SourceRevision,version: String?,pixels: CGFloat,image: CIImage)?
    /// Both preview and export render this immutable recipe. A possibly stale
    /// UI frame is never used as input to the export processing graph.
    private var edits: [String:EditSnapshot] = [:]
    public func carry(_ edits: [String:EditSnapshot]) {
        self.edits = edits
        previewSource = nil
    }
    /// EXIF variables are read from the file, so a watermark being typed would
    /// reopen the photo on every keystroke without this.
    private var variablesCache: (source: SourceRevision,path: String,values: [String:String])?

    /// The preset, and only the preset. The watermark is drawn over the preview by
    /// the view instead of being rendered into it: it is the thing being dragged
    /// and typed, and a CoreImage round trip per keystroke is not a live preview.
    public func preview(_ asset: Asset,preset: FilmSimulation?,pixels: CGFloat) async -> NSImage? {
        guard let source = try? await small(asset,pixels:pixels) else { return nil }
        var image = source
        if let preset { image = (try? preset.apply(to:image)) ?? image }
        guard let cg = pipeline.context.createCGImage(image,from:image.extent) else { return nil }
        return NSImage(cgImage:cg,size:NSSize(width:cg.width,height:cg.height))
    }
    /// A rendered template, and what went wrong if anything did. An unknown
    /// variable throws rather than rendering empty, and a template that silently
    /// showed its own source would leave someone staring at `{{.Model}}` in their
    /// photo wondering why — so the reason comes back with the text.
    public struct Rendered: Sendable {
        public var text = ""
        public var problem: String?
    }
    /// The watermark and the output name as the export will render them, for the
    /// view to show. One engine renders both, here and on the way out.
    public func rendered(_ template: String,for asset: Asset,preset: String) -> Rendered {
        guard !template.isEmpty else { return Rendered() }
        do { return Rendered(text:try Template().render(template,variables:variables(asset,preset:preset))) }
        catch { return Rendered(text:template,problem:error.localizedDescription) }
    }
    /// Every offered variable rendered against this photo in one pass, so the
    /// insert menu can show what each one is actually worth here. One render for
    /// the lot: they share a variable table and the engine is cheap, the file read
    /// behind it is not.
    public func values(of tokens: [String],for asset: Asset,preset: String) -> [String:String] {
        let separator = "\u{1}"
        guard let rendered = try? Template().render(tokens.joined(separator:separator),
                                                    variables:variables(asset,preset:preset))
        else { return [:] }
        let parts = rendered.components(separatedBy:separator)
        guard parts.count == tokens.count else { return [:] }
        return Dictionary(uniqueKeysWithValues:zip(tokens,parts))
    }

    public func export(_ assets: [Asset],settings: ExportSettings,configuration: Configuration,
                to folder: URL,progress: (@Sendable (Int,Int) async -> Void)? = nil) async -> Report {
        do {
            let request = try await prepare(assets,settings:settings,configuration:configuration,to:folder)
            return await export(request,progress:progress)
        } catch is CancellationError { var report = Report(); report.cancelled = true; return report }
        catch { var report = Report(); report.failures = [error.localizedDescription]; return report }
    }
    public func prepare(_ assets: [Asset],settings: ExportSettings,configuration: Configuration,
                        to folder: URL) async throws -> PhotoExportRequest {
        guard !assets.isEmpty, Set(assets.map(\.id)).count == assets.count else { throw XpixError("导出照片不能为空或重复") }
        try configuration.validate()
        if !settings.preset.isEmpty { _ = try FilmSimulation.named(settings.preset) }
        // Capture carried edits before any await; later carry calls only affect
        // later requests, including while source revisions are being resolved.
        let selectedIDs = Set(assets.map(\.id))
        var resolved = edits.filter { selectedIDs.contains($0.key) }
        for asset in assets {
            try Task.checkCancellation()
            if resolved[asset.id] == nil { resolved[asset.id] = try await versions?.snapshot(for:asset) }
            guard asset.editVersion == nil || resolved[asset.id] != nil else { throw XpixError("当前编辑版本不可用，请刷新后重试") }
            try SourceRevision(asset).validate(asset)
            if let edit = resolved[asset.id] { try edit.source.validate(asset); try edit.grade.validate() }
        }
        return PhotoExportRequest(assets:assets,settings:settings,configuration:configuration,destination:folder,edits:resolved)
    }
    public func export(_ request: PhotoExportRequest,progress: (@Sendable (Int,Int) async -> Void)? = nil) async -> Report {
        let assets = request.assets, settings = request.settings, configuration = request.configuration
        let edits = request.edits, folder = request.destination
        var report = Report()
        var used: Set<String> = []
        let protected = Set(assets.map { $0.url.resolvingSymlinksInPath().standardizedFileURL.path.lowercased() })
        let preset = settings.preset.isEmpty ? nil : try? FilmSimulation.named(settings.preset)
        for (index,asset) in assets.enumerated() {
            if Task.isCancelled { report.cancelled = true; break }
            do {
                let measurement = performance.begin(.exportPhoto)
                var outcome = RenderPerformance.Outcome.failed
                defer { performance.end(measurement,outcome:Task.isCancelled ? .cancelled : outcome) }
                try SourceRevision(asset).validate(asset)
                if let edit = edits[asset.id] { try edit.source.validate(asset) }
                var document = try edits[asset.id].map { try PhotoEditService.edited(asset,grade:$0.grade,pipeline:pipeline) }
                    ?? pipeline.open(asset.url)
                var operations: [any ImageOperation] = []
                if let preset { operations.append(preset) }
                if settings.marksPhotos {
                    // The same variables the filename gets, so a template that
                    // previews cannot fail here for having been given less.
                    var values = document.metadata.variables
                    values["name"] = asset.url.deletingPathExtension().lastPathComponent
                    values["preset"] = settings.preset
                    values["index"] = String(index + 1)
                    let text = try Template().render(settings.watermark,variables:values)
                    operations.append(Watermark(text:text,position:configuration.watermark.position,
                                                opacity:configuration.watermark.opacity,
                                                configuration:configuration.watermark))
                }
                try pipeline.apply(operations,to:&document)
                let url = try destination(for:asset,index:index,settings:settings,
                                          configuration:configuration,folder:folder,used:&used,protected:protected)
                try pipeline.write(document,to:url,configuration:configuration,policy:.createNew)
                report.written += 1
                outcome = .completed
            } catch {
                report.failures.append("\(asset.name)：\(error.localizedDescription)")
            }
            await progress?(index + 1,assets.count)
        }
        return report
    }

    /// The filename comes from the same template engine as the watermark, which is
    /// what makes batch renaming fall out of exporting rather than being a second
    /// feature. A template that renders to the same name twice would silently drop
    /// photos, so a collision gets a suffix instead.
    private func destination(for asset: Asset,index: Int,settings: ExportSettings,
                             configuration: Configuration,folder: URL,used: inout Set<String>,protected: Set<String> = []) throws -> URL {
        var variables = variables(asset,preset:settings.preset)
        variables["index"] = String(index + 1)
        let rendered = try Template().render(settings.filename,variables:variables)
        // `{{.preset}}` renders empty with no preset chosen, which would leave a
        // name ending in an underscore or nothing at all.
        let cleaned = rendered.trimmingCharacters(in:CharacterSet(charactersIn:" _-"))
        let base = cleaned.isEmpty ? asset.url.deletingPathExtension().lastPathComponent : cleaned
        guard base != ".", base != "..", !base.contains("/"), !base.contains("\\"),
              !base.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw XpixError("文件名不能包含路径或控制字符")
        }
        let ext = ["png","webp","tif","tiff"].contains(configuration.output.format) ? configuration.output.format : "jpg"
        var name = base
        var suffix = 1
        func unavailable(_ name: String) -> Bool {
            let url = folder.appendingPathComponent(name).appendingPathExtension(ext)
            return used.contains(name.lowercased()) || FileManager.default.fileExists(atPath:url.path)
                || protected.contains(url.resolvingSymlinksInPath().standardizedFileURL.path.lowercased())
        }
        while unavailable(name) {
            suffix += 1
            name = "\(base)-\(suffix)"
        }
        used.insert(name.lowercased())
        return folder.appendingPathComponent(name).appendingPathExtension(ext)
    }

    /// The name the first photo would be written as, by the rule the export itself
    /// uses, extension included: a filename template is guesswork without it.
    public func exampleName(for asset: Asset,settings: ExportSettings,configuration: Configuration) -> Rendered {
        var used: Set<String> = []
        do {
            let url = try destination(for:asset,index:0,settings:settings,configuration:configuration,
                                      folder:URL(fileURLWithPath:"/"),used:&used)
            return Rendered(text:url.lastPathComponent)
        } catch {
            return Rendered(problem:error.localizedDescription)
        }
    }

    /// EXIF variables plus the two the app adds, so one template engine serves the
    /// watermark and the output name alike.
    private func variables(_ asset: Asset,preset: String) -> [String:String] {
        var variables: [String:String]
        if let variablesCache,variablesCache.source == SourceRevision(asset),variablesCache.path == asset.path { variables = variablesCache.values }
        else {
            variables = (try? pipeline.open(asset.url).metadata.variables) ?? [:]
            variablesCache = (SourceRevision(asset),asset.path,variables)
        }
        variables["name"] = asset.url.deletingPathExtension().lastPathComponent
        variables["preset"] = preset
        // The real one is filled in per photo when the name is built; here it
        // stands for "the first one", so a preview has something to show.
        variables["index"] = "1"
        return variables
    }

    private func small(_ asset: Asset,pixels: CGFloat) async throws -> CIImage {
        let edit: EditSnapshot?
        if let carried = edits[asset.id] { edit = carried }
        else { edit = try await versions?.snapshot(for:asset) }
        // The size is part of the key: keyed on the asset alone, the 1800 px
        // source made for the big preview was handed back to the six thumbnails,
        // which then filtered a full-size image six times over.
        try SourceRevision(asset).validate(asset)
        if let edit { try edit.source.validate(asset) }
        if let previewSource,previewSource.source == SourceRevision(asset),previewSource.version == asset.editVersion,previewSource.pixels == pixels { return previewSource.image }
        let source: CIImage
        if let grade = edit?.grade { source = try PhotoEditService.edited(asset,grade:grade,pipeline:pipeline).image }
        else { source = try pipeline.open(asset.url).image }
        let extent = source.extent
        let scale = min(1,pixels / max(extent.width,extent.height))
        let image = source.transformed(by:CGAffineTransform(scaleX:scale,y:scale))
        previewSource = (SourceRevision(asset),asset.editVersion,pixels,image)
        return image
    }
}
