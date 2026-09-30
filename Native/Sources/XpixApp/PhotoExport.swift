import SwiftUI
import AppKit
import PhotoLibrary
import XpixConfig
import XpixCore

/// Export runs the CLI's own processing core — the app links `XpixCore` rather
/// than copying it, so a film preset means the same thing in both places and
/// there is one implementation to fix. Presets are built in and the watermark is
/// text, so nothing here needs a file from outside the sandbox.
actor PhotoExportService {
    struct Report: Sendable {
        var written = 0
        var failures: [String] = []
    }
    private let pipeline = Pipeline()
    /// The photo, read once and shrunk once, kept for the preview grid: every
    /// preset is then applied to the small version instead of re-reading a RAW
    /// file six times.
    private var previewSource: (id: String,pixels: CGFloat,image: CIImage)?
    /// Edits carried in from the edit drawer, by asset: exported through the edit,
    /// and previewed from the frame the edit drawer last rendered rather than
    /// from the file, so the drawer opens on the photo as it was left.
    private var edits: [String:(grade: ColorGrade,preview: CGImage?)] = [:]
    func carry(_ edits: [String:(grade: ColorGrade,preview: CGImage?)]) {
        self.edits = edits
        previewSource = nil
    }
    /// EXIF variables are read from the file, so a watermark being typed would
    /// reopen the photo on every keystroke without this.
    private var variablesCache: (id: String,values: [String:String])?

    /// The preset, and only the preset. The watermark is drawn over the preview by
    /// the view instead of being rendered into it: it is the thing being dragged
    /// and typed, and a CoreImage round trip per keystroke is not a live preview.
    func preview(_ asset: Asset,preset: FilmSimulation?,pixels: CGFloat) -> NSImage? {
        guard let source = try? small(asset,pixels:pixels) else { return nil }
        var image = source
        if let preset { image = (try? preset.apply(to:image)) ?? image }
        guard let cg = pipeline.context.createCGImage(image,from:image.extent) else { return nil }
        return NSImage(cgImage:cg,size:NSSize(width:cg.width,height:cg.height))
    }
    /// A rendered template, and what went wrong if anything did. An unknown
    /// variable throws rather than rendering empty, and a template that silently
    /// showed its own source would leave someone staring at `{{.Model}}` in their
    /// photo wondering why — so the reason comes back with the text.
    struct Rendered: Sendable {
        var text = ""
        var problem: String?
    }
    /// The watermark and the output name as the export will render them, for the
    /// view to show. One engine renders both, here and on the way out.
    func rendered(_ template: String,for asset: Asset,preset: String) -> Rendered {
        guard !template.isEmpty else { return Rendered() }
        do { return Rendered(text:try Template().render(template,variables:variables(asset,preset:preset))) }
        catch { return Rendered(text:template,problem:error.localizedDescription) }
    }
    /// Every offered variable rendered against this photo in one pass, so the
    /// insert menu can show what each one is actually worth here. One render for
    /// the lot: they share a variable table and the engine is cheap, the file read
    /// behind it is not.
    func values(of tokens: [String],for asset: Asset,preset: String) -> [String:String] {
        let separator = "\u{1}"
        guard let rendered = try? Template().render(tokens.joined(separator:separator),
                                                    variables:variables(asset,preset:preset))
        else { return [:] }
        let parts = rendered.components(separatedBy:separator)
        guard parts.count == tokens.count else { return [:] }
        return Dictionary(uniqueKeysWithValues:zip(tokens,parts))
    }

    func export(_ assets: [Asset],settings: ExportSettings,configuration: Configuration,
                to folder: URL,progress: (@Sendable (Int,Int) async -> Void)? = nil) async -> Report {
        var report = Report()
        var used: Set<String> = []
        let preset = settings.preset.isEmpty ? nil : try? FilmSimulation.named(settings.preset)
        for (index,asset) in assets.enumerated() {
            if Task.isCancelled { break }
            do {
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
                                          configuration:configuration,folder:folder,used:&used)
                try pipeline.write(document,to:url,configuration:configuration)
                report.written += 1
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
                             configuration: Configuration,folder: URL,used: inout Set<String>) throws -> URL {
        var variables = variables(asset,preset:settings.preset)
        variables["index"] = String(index + 1)
        let rendered = try Template().render(settings.filename,variables:variables)
        // `{{.preset}}` renders empty with no preset chosen, which would leave a
        // name ending in an underscore or nothing at all.
        let cleaned = rendered.trimmingCharacters(in:CharacterSet(charactersIn:" _-"))
        let base = cleaned.isEmpty ? asset.url.deletingPathExtension().lastPathComponent : cleaned
        let ext = ["png","webp"].contains(configuration.output.format) ? configuration.output.format : "jpg"
        var name = base
        var suffix = 1
        while used.contains(name.lowercased()) {
            suffix += 1
            name = "\(base)-\(suffix)"
        }
        used.insert(name.lowercased())
        return folder.appendingPathComponent(name).appendingPathExtension(ext)
    }

    /// The name the first photo would be written as, by the rule the export itself
    /// uses, extension included: a filename template is guesswork without it.
    func exampleName(for asset: Asset,settings: ExportSettings,configuration: Configuration) -> Rendered {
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
        if let variablesCache,variablesCache.id == asset.id { variables = variablesCache.values }
        else {
            variables = (try? pipeline.open(asset.url).metadata.variables) ?? [:]
            variablesCache = (asset.id,variables)
        }
        variables["name"] = asset.url.deletingPathExtension().lastPathComponent
        variables["preset"] = preset
        // The real one is filled in per photo when the name is built; here it
        // stands for "the first one", so a preview has something to show.
        variables["index"] = "1"
        return variables
    }

    private func small(_ asset: Asset,pixels: CGFloat) throws -> CIImage {
        // The size is part of the key: keyed on the asset alone, the 1800 px
        // source made for the big preview was handed back to the six thumbnails,
        // which then filtered a full-size image six times over.
        if let previewSource,previewSource.id == asset.id,previewSource.pixels == pixels { return previewSource.image }
        let source: CIImage
        if let frame = edits[asset.id]?.preview { source = CIImage(cgImage:frame) }
        else if let grade = edits[asset.id]?.grade { source = try PhotoEditService.edited(asset,grade:grade,pipeline:pipeline).image }
        else { source = try pipeline.open(asset.url).image }
        let extent = source.extent
        let scale = min(1,pixels / max(extent.width,extent.height))
        let image = source.transformed(by:CGAffineTransform(scaleX:scale,y:scale))
        previewSource = (asset.id,pixels,image)
        return image
    }
}

/// A drawer rather than a sheet: exporting is a workspace, not a question. It
/// slides in over the content column only — the sidebar stays put and in reach —
/// and keeps the main window's own shape: content on the left, a settings column
/// on the right, so there is no second visual language to learn. Every preset
/// previews live, because a film preset is not something anyone can pick from a
/// name; and the watermark is drawn over the photo rather than into it, so it can
/// be typed and dragged at the speed of a view instead of a render.
struct ExportDrawer: View {
    @Bindable var model: LibraryModel
    /// The photo is there before the first frame, so it slides in with the drawer:
    /// the edit drawer's last frame when an edit was carried in, otherwise the
    /// sharpest thumbnail in memory. The rendered preview replaces it when ready.
    init(model: LibraryModel) {
        self.model = model
        let subject = model.selected.first ?? model.assets.first
        var first: CGImage?
        if model.exportFromEdit { first = model.editPreview }
        if first == nil,let subject {
            first = ThumbnailService.previewStages(for:subject).reversed()
                .lazy.compactMap { model.thumbnails.cachedImage(for:subject,pixels:$0) }.first
        }
        _large = State(initialValue:first.map { NSImage(cgImage:$0,size:NSSize(width:$0.width,height:$0.height)) })
    }
    @State private var thumbnails: [String:NSImage] = [:]
    @State private var large: NSImage?
    /// The watermark and the output name with their templates already rendered
    /// against this photo's EXIF, which is what both the overlay and the settings
    /// column show.
    @State private var watermarkText = ""
    @State private var exampleName = ""
    /// What went wrong in a template, said where it was typed rather than left to
    /// be discovered as a watermark reading `{{.Model}}`.
    @State private var watermarkProblem: String?
    @State private var filenameProblem: String?
    /// Each offered variable's value for this photo, so the insert menu is also a
    /// look at the EXIF.
    @State private var variableValues: [String:String] = [:]
    @State private var naming = false
    @State private var templateName = ""
    @State private var dragging = false
    /// The mark's size on screen, measured rather than guessed: the offset is the
    /// distance between two corners, and one of them depends on how wide the text
    /// turned out to be.
    @State private var markSize: CGSize = .zero
    @State private var dragOrigin: CGPoint = .zero
    private var subject: Asset? { model.selected.first ?? model.assets.first }
    private var targets: [Asset] { model.selected }
    private var mark: Configuration.Watermark { model.exportOutput.watermark }
    /// The photo's own frame, so a drag can be read in the photo's coordinates
    /// rather than the window's.
    private static let photoSpace = "export.photo"
    /// The preset strip, on the gallery filmstrip's metrics: one row of frames,
    /// their labels, and the section's own heading above them.
    private static let tileHeight: CGFloat = 84
    private static let stripHeight: CGFloat = 142
    var body: some View {
        HStack(spacing:0) {
            // The drawer is shaped like the column it replaces: one glass bar
            // floating on top, the work below it. It has no status bar — the
            // browsing column's status bar counts photos, and there is nothing
            // here to count that the bar does not already say. Below the photo
            // sits the preset strip, where the gallery keeps its filmstrip: a LUT
            // is chosen by looking at the photo, so the choices belong under the
            // photo rather than in a column of settings.
            VStack(spacing:0) {
                ZStack(alignment:.top) {
                    preview
                    topBar
                }
                presetStrip
            }
            settingsColumn
        }
        .background(ContentCanvas.color)
        .background(EscapeToClose { model.closeExport() })
        .task {
            (model.exportSettings,model.exportOutput) = model.exportConfiguration()
            model.loadWatermarkTemplates()
            await reload()
        }
        .alert("存储水印模版",isPresented:$naming) {
            TextField("名称",text:$templateName)
            Button("存储") { model.storeWatermarkTemplate(named:templateName) }
            Button("取消",role:.cancel) {}
        } message: {
            Text("文字、字体、字号、颜色、底板和位置都会一起存下来。同名会覆盖。")
        }
        // Templates are rendered against the photo, so they follow both.
        .task(id:renderKey) { await renderTemplates() }
        // Settings are saved a moment after they stop changing: the file is the
        // same one the CLI reads, and it is where these values were read from, so
        // an edit that only lived in the window would be a second source of truth.
        .task(id:model.exportDocument) {
            try? await Task.sleep(for:.seconds(1))
            guard !Task.isCancelled else { return }
            model.saveExportConfiguration()
        }
    }
    private var renderKey: String {
        [model.exportSettings.watermark,model.exportSettings.filename,
         model.exportSettings.preset,model.exportOutput.output.format,subject?.id ?? ""].joined(separator:"\u{1}")
    }
    /// Floats where the marking bar floated over the grid, on the same metrics, so
    /// the bar that left and the bar that arrived occupy one position. 返回 and
    /// 导出 are not here: they are the window toolbar's two buttons, which change
    /// meaning with the page rather than being drawn twice.
    private var topBar: some View {
        HStack(spacing:12) {
            Text("导出 \(targets.count) 张").monospacedDigit().fixedSize()
            if model.exportBusy { ProgressView().controlSize(.mini).scaleEffect(0.7).frame(width:12,height:12) }
            if !model.exportStatus.isEmpty { Text(model.exportStatus).lineLimit(1) }
            // While the watermark is being dragged the bar says where it landed,
            // because the eye is on the photo, not on the settings column.
            if dragging {
                Text("水印位置：\(Self.positionTitle(mark.position))\(Self.nudge(mark))").fixedSize()
            }
            Spacer(minLength:8)
            Text(model.exportDestination?.lastPathComponent ?? "未选择目录")
                .lineLimit(1).truncationMode(.middle)
                .help(model.exportDestination?.path ?? "未选择导出目录")
        }
        .font(.caption).foregroundStyle(.secondary).controlSize(.small)
        .padding(.horizontal,14).frame(height:ChromeMetrics.markingHeight)
        .glassBar(Capsule())
        .padding(.horizontal,ChromeMetrics.margin).padding(.top,ChromeMetrics.gap)
    }
    /// The content area, and like the content area it is the photo that fills it.
    private var preview: some View {
        ZStack {
            ContentCanvas.color
            if let large {
                photo(large)
                    .padding(.top,ChromeMetrics.top).padding([.horizontal,.bottom],ChromeMetrics.margin)
            } else if subject == nil {
                ContentUnavailableView("没有可导出的照片",systemImage:"square.and.arrow.up")
            } else {
                ProgressView()
            }
        }.frame(maxWidth:.infinity,maxHeight:.infinity)
    }
    /// The photo at its fitted size with the watermark over it. The fitted size is
    /// computed rather than left to `scaledToFit`, because the overlay has to be
    /// placed against the photo's edges, not against the space around it.
    private func photo(_ image: NSImage) -> some View {
        GeometryReader { proxy in
            let box = Self.fitted(image.size,in:proxy.size)
            Image(nsImage:image).resizable().interpolation(.high)
                .frame(width:box.width,height:box.height)
                .overlay(alignment:.topLeading) { watermark(in:box) }
                .coordinateSpace(name:Self.photoSpace)
                .position(x:proxy.size.width / 2,y:proxy.size.height / 2)
        }
    }
    /// Drawn, not rendered: the same font, fraction and margin the exporter uses,
    /// so what is dragged here is what comes out. Font metrics differ a little
    /// between CoreText and SwiftUI, so this is a faithful placement rather than a
    /// pixel-exact proof.
    @ViewBuilder private func watermark(in box: CGSize) -> some View {
        if model.exportSettings.marksPhotos,!watermarkText.isEmpty {
            let origin = origin(mark,in:box)
            markLabel(in:box)
                .background {
                    GeometryReader { proxy in
                        Color.clear.onChange(of:proxy.size,initial:true) { markSize = proxy.size }
                    }
                }
                .offset(x:origin.x,y:origin.y)
                .gesture(drag(in:box))
                .help("拖动以改变水印位置")
        }
    }
    /// The mark itself, drawn with the settings the exporter will use: the font at
    /// the same fraction of the width, the plate with the same relative padding
    /// and radius, the same colours and opacity.
    private func markLabel(in box: CGSize) -> some View {
        let size = max(5,box.width * mark.fontSize)
        let padding = mark.plate ? size * mark.platePadding : 0
        return Text(watermarkText)
            .font(.custom(mark.fontName,size:size))
            .foregroundStyle(Color(hexTriplet:mark.color))
            .lineLimit(1).fixedSize()
            .padding(padding)
            .background {
                if mark.plate {
                    GeometryReader { proxy in
                        // The radius is relative to the short side, so 1 is a pill.
                        let radius = min(proxy.size.width,proxy.size.height) / 2 * mark.plateRadius
                        RoundedRectangle(cornerRadius:radius)
                            .fill(Color(hexTriplet:mark.plateColor).opacity(mark.plateOpacity))
                    }
                }
            }
            .opacity(mark.opacity)
            .contentShape(Rectangle())
    }
    /// Where the mark sits, by the exporter's own placement maths. CoreImage counts
    /// y from the bottom and the view counts it from the top, so the one thing done
    /// here is the flip.
    private func origin(_ configuration: Configuration.Watermark,in box: CGSize) -> CGPoint {
        // The margin is in pixels of the exported file, not of this preview, so it
        // is scaled by the original's width to mean the same thing on screen.
        let source = max(CGFloat(subject?.metadata.width ?? 0),1)
        let point = Watermark.placement(
            markSize:markSize,in:CGRect(origin:.zero,size:box),position:configuration.position,
            margin:CGFloat(configuration.margin) / source * box.width,
            offset:CGPoint(x:configuration.offsetX,y:configuration.offsetY))
        return CGPoint(x:point.x,y:box.height - point.y - markSize.height)
    }
    /// Dragging moves the mark freely — the seven named positions are anchors, not
    /// a grid to snap to, and a watermark is placed by eye. On release the nearest
    /// anchor is adopted and the offset recomputed against it: the mark does not
    /// move, but `position` keeps meaning something and the offset stays small.
    private func drag(in box: CGSize) -> some Gesture {
        DragGesture(minimumDistance:1,coordinateSpace:.named(Self.photoSpace))
            .onChanged { value in
                if !dragging { dragging = true; dragOrigin = CGPoint(x:mark.offsetX,y:mark.offsetY) }
                model.exportOutput.watermark.offsetX = dragOrigin.x + value.translation.width / box.width
                model.exportOutput.watermark.offsetY = dragOrigin.y + value.translation.height / box.height
            }
            .onEnded { _ in
                dragging = false
                reanchor(in:box)
            }
    }
    private func reanchor(in box: CGSize) {
        // Where it ended up, which is not where the drag asked for if the clamp
        // caught it.
        let shown = origin(mark,in:box)
        let centre = CGPoint(x:shown.x + markSize.width / 2,y:shown.y + markSize.height / 2)
        var anchored = mark
        anchored.position = WatermarkPlacement.nearest(to:centre,in:box)
        anchored.offsetX = 0; anchored.offsetY = 0
        let base = origin(anchored,in:box)
        model.exportOutput.watermark.position = anchored.position
        model.exportOutput.watermark.offsetX = (shown.x - base.x) / box.width
        model.exportOutput.watermark.offsetY = (shown.y - base.y) / box.height
    }
    /// The presets, laid out like the gallery's filmstrip: one row under the
    /// photo, each frame the photo's own shape, the chosen one outlined.
    private var presetStrip: some View {
        VStack(alignment:.leading,spacing:6) {
            Text("胶片预设").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                .padding(.horizontal,ChromeMetrics.margin)
            ScrollView(.horizontal,showsIndicators:false) {
                HStack(alignment:.top,spacing:10) {
                    presetTile(key:"",title:"原图")
                    ForEach(FilmSimulation.presets,id:\.key) { preset in
                        presetTile(key:preset.key,title:preset.name)
                    }
                }.padding(.horizontal,ChromeMetrics.margin)
            }
        }
        .padding(.vertical,ChromeMetrics.gap)
        .frame(height:Self.stripHeight)
    }
    /// The settings column, in the sidebar's rhythm. It scrolls as one, so a
    /// window at its minimum height can still reach the bottom of it.
    private var settingsColumn: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:14) {
                watermarkSection
                filenameSection
                outputSection
                destinationSection
                Text("透明度、字号与颜色仍在配置文件中；这里改的每一项都会写回同一个文件。")
                    .font(.caption2).foregroundStyle(.tertiary).fixedSize(horizontal:false,vertical:true)
            }
            .padding(.horizontal,12).padding(.top,ChromeMetrics.gap).padding(.bottom,12)
        }
        .frame(width:300)
    }
    private func section<Content: View>(_ title: String,@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment:.leading,spacing:6) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            content()
        }
    }
    private var watermarkSection: some View {
        VStack(alignment:.leading,spacing:8) {
            HStack(spacing:8) {
                Toggle(isOn:$model.exportSettings.watermarkEnabled) {
                    Text("水印").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                }.toggleStyle(.switch).controlSize(.mini)
                Spacer(minLength:0)
                templateMenu.disabled(!model.exportSettings.watermarkEnabled)
                variableMenu($model.exportSettings.watermark)
                    .disabled(!model.exportSettings.watermarkEnabled)
            }
            Group {
                TextField("水印文字",text:$model.exportSettings.watermark,axis:.vertical)
                    .textFieldStyle(.roundedBorder).font(.caption).lineLimit(1...3)
                    .accessibilityLabel("水印文字")
                if let watermarkProblem {
                    Label(watermarkProblem,systemImage:"exclamationmark.triangle")
                        .font(.caption2).foregroundStyle(.orange).lineLimit(2)
                } else if !watermarkText.isEmpty,watermarkText != model.exportSettings.watermark {
                    Text(watermarkText).font(.caption2).foregroundStyle(.tertiary)
                        .lineLimit(2).help("模板套用到当前照片的结果")
                }
                field("字体") {
                    Picker("字体",selection:$model.exportOutput.watermark.fontName) {
                        ForEach(Self.fontFamilies,id:\.self) { family in Text(family).tag(family) }
                    }.labelsHidden().font(.caption).accessibilityLabel("水印字体")
                }
                field("字号") {
                    slider($model.exportOutput.watermark.fontSize,in:0.004...0.08,
                           caption:percent(mark.fontSize,of:1,digits:1))
                }
                field("颜色") {
                    HStack(spacing:8) {
                        ColorPicker("",selection:color(\.color),supportsOpacity:false)
                            .labelsHidden().accessibilityLabel("水印颜色")
                        slider($model.exportOutput.watermark.opacity,in:0.05...1,
                               caption:percent(mark.opacity,of:1,digits:0))
                    }
                }
                plateControls
                positionPicker
            }.disabled(!model.exportSettings.watermarkEnabled)
        }
    }
    /// The plate is what turns a line of text into the badge that stays readable
    /// over a bright photo, so its controls sit with the text rather than in a
    /// panel of their own.
    private var plateControls: some View {
        VStack(alignment:.leading,spacing:6) {
            Toggle(isOn:$model.exportOutput.watermark.plate) {
                Text("底板").font(.caption).foregroundStyle(.secondary)
            }.toggleStyle(.switch).controlSize(.mini)
            Group {
                field("底色") {
                    HStack(spacing:8) {
                        ColorPicker("",selection:color(\.plateColor),supportsOpacity:false)
                            .labelsHidden().accessibilityLabel("底板颜色")
                        slider($model.exportOutput.watermark.plateOpacity,in:0...1,
                               caption:percent(mark.plateOpacity,of:1,digits:0))
                    }
                }
                field("留白") {
                    slider($model.exportOutput.watermark.platePadding,in:0...2,
                           caption:String(format:"%.1f×",mark.platePadding))
                }
                field("圆角") {
                    slider($model.exportOutput.watermark.plateRadius,in:0...1,
                           caption:percent(mark.plateRadius,of:1,digits:0))
                }
            }.disabled(!mark.plate)
        }
    }
    /// A watermark is a look someone settles on once and then wants back on every
    /// export, so it is worth a name. Storing keeps the styling with the words —
    /// the same line in a corner without its plate is not the same watermark.
    private var templateMenu: some View {
        Menu {
            Section("内置") {
                ForEach(WatermarkTemplate.builtIn) { template in
                    Button(template.name) { model.apply(template) }
                }
            }
            if !model.watermarkTemplates.isEmpty {
                Section("已存储") {
                    ForEach(model.watermarkTemplates) { template in
                        Button(template.name) { model.apply(template) }
                    }
                }
            }
            Section {
                Button("存储当前水印…") {
                    templateName = model.watermarkTemplates.isEmpty ? "我的水印" : ""
                    naming = true
                }
                if !model.watermarkTemplates.isEmpty {
                    Menu("删除") {
                        ForEach(model.watermarkTemplates) { template in
                            Button(template.name) { model.deleteWatermarkTemplate(template) }
                        }
                    }
                }
            }
        } label: {
            Text("模版").font(.caption2)
        }
        .menuStyle(.borderlessButton).fixedSize()
        .help("套用或存储水印模版").accessibilityLabel("水印模版")
    }
    /// The variables, with what each one is worth for this photo. A template
    /// language nobody can see the vocabulary of is a template language nobody
    /// uses; this is both the vocabulary and a look at the EXIF.
    private func variableMenu(_ target: Binding<String>) -> some View {
        Menu {
            ForEach(Self.variables,id:\.title) { group in
                Section(group.title) {
                    ForEach(group.items,id:\.token) { item in
                        Button { insert(item.token,into:target) } label: {
                            Text(value(of:item).isEmpty ? item.title : "\(item.title)　\(value(of:item))")
                        }
                    }
                }
            }
        } label: {
            Image(systemName:"curlybraces")
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help("插入变量").accessibilityLabel("插入变量")
    }
    private func value(of item: Self.Variable) -> String { variableValues[item.token] ?? "" }
    /// Appended, not inserted at the caret: a `TextField` does not lend out its
    /// selection, and quietly dropping the text in the middle of a word would be
    /// worse than putting it at the end where it can be seen and moved.
    private func insert(_ token: String,into target: Binding<String>) {
        let current = target.wrappedValue
        let separator = current.isEmpty || current.hasSuffix(" ") ? "" : " "
        target.wrappedValue = current + separator + token
    }
    /// A label column and a control, the sidebar's own row shape.
    private func field<Content: View>(_ title: String,@ViewBuilder content: () -> Content) -> some View {
        HStack(spacing:8) {
            Text(title).font(.caption).foregroundStyle(.secondary).frame(width:32,alignment:.leading)
            content()
        }
    }
    private func slider(_ value: Binding<Double>,in range: ClosedRange<Double>,caption: String) -> some View {
        HStack(spacing:6) {
            Slider(value:value,in:range).controlSize(.mini)
            Text(caption).font(.caption2).monospacedDigit().foregroundStyle(.secondary)
                .frame(width:34,alignment:.trailing)
        }
    }
    private func percent(_ value: Double,of whole: Double,digits: Int) -> String {
        String(format:"%.\(digits)f%%",value / whole * 100)
    }
    private func color(_ keyPath: WritableKeyPath<Configuration.Watermark,String>) -> Binding<Color> {
        Binding(get:{ Color(hexTriplet:model.exportOutput.watermark[keyPath:keyPath]) },
                set:{ model.exportOutput.watermark[keyPath:keyPath] = $0.hexTriplet })
    }
    /// The seven positions as the frame they describe, plus the name of the one in
    /// force — the picker and the photo are two ways to set the same thing.
    private var positionPicker: some View {
        HStack(alignment:.center,spacing:12) {
            Grid(horizontalSpacing:3,verticalSpacing:3) {
                ForEach(0..<3,id:\.self) { row in
                    GridRow {
                        ForEach(0..<3,id:\.self) { column in positionCell(row:row,column:column) }
                    }
                }
            }
            VStack(alignment:.leading,spacing:1) {
                Text("位置：\(Self.positionTitle(mark.position))\(Self.nudge(mark))").font(.caption)
                    .lineLimit(1)
                Text("也可直接在照片上拖动").font(.caption2).foregroundStyle(.tertiary)
            }
            Spacer(minLength:0)
        }
    }
    @ViewBuilder private func positionCell(row: Int,column: Int) -> some View {
        // The middle band holds one position: `middle-left` is not something the
        // exporter accepts, so there is nothing to offer in those two cells.
        if let key = Self.positionKey(row:row,column:column) {
            let chosen = mark.position == key
            Button { place(key) } label: {
                RoundedRectangle(cornerRadius:2)
                    .fill(chosen ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.quaternary))
                    .frame(width:14,height:10)
            }.buttonStyle(.plain).help(Self.positionTitle(key)).accessibilityLabel(Self.positionTitle(key))
        } else {
            Color.clear.frame(width:14,height:10)
        }
    }
    /// Picking a position puts the mark back on its anchor: the offset is a nudge
    /// away from one, and keeping an old nudge would mean the picker did not do
    /// what it says.
    private func place(_ key: String) {
        model.exportOutput.watermark.position = key
        model.exportOutput.watermark.offsetX = 0
        model.exportOutput.watermark.offsetY = 0
    }
    private var filenameSection: some View {
        VStack(alignment:.leading,spacing:6) {
            HStack(spacing:8) {
                Text("文件名").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Spacer(minLength:0)
                variableMenu($model.exportSettings.filename)
            }
            VStack(alignment:.leading,spacing:4) {
                TextField("{{.name}}",text:$model.exportSettings.filename)
                    .textFieldStyle(.roundedBorder).font(.caption).accessibilityLabel("文件名模板")
                if let filenameProblem {
                    Label(filenameProblem,systemImage:"exclamationmark.triangle")
                        .font(.caption2).foregroundStyle(.orange).lineLimit(2)
                } else {
                    Text(exampleName.isEmpty ? "—" : "例：\(exampleName)")
                        .font(.caption2).foregroundStyle(.tertiary)
                        .lineLimit(1).truncationMode(.middle)
                }
            }
        }
    }
    private var outputSection: some View {
        section("输出") {
            VStack(alignment:.leading,spacing:6) {
                Picker("格式",selection:formatBinding) {
                    Text("JPEG").tag("jpg"); Text("PNG").tag("png"); Text("WebP").tag("webp")
                }.pickerStyle(.segmented).labelsHidden().accessibilityLabel("输出格式")
                // Four steps, not a hundred: a stepped slider draws a tick per step
                // and 1–100 turned the control into a hairline ruler nobody could
                // read, to set a number nobody can see the difference between.
                VStack(alignment:.leading,spacing:4) {
                    Picker("质量",selection:qualityBinding) {
                        ForEach(Self.qualityLevels,id:\.value) { level in
                            Text(level.title).tag(level.value)
                        }
                    }.pickerStyle(.segmented).labelsHidden().accessibilityLabel("输出质量")
                    Text(qualityCaption).font(.caption2).foregroundStyle(.tertiary)
                }
                // PNG is lossless; the control would do nothing.
                .disabled(model.exportOutput.output.format == "png")
            }
        }
    }
    private var destinationSection: some View {
        section("目标") {
            VStack(alignment:.leading,spacing:6) {
                HStack(spacing:8) {
                    Text(model.exportDestination?.lastPathComponent ?? "未选择").font(.caption)
                        .lineLimit(1).truncationMode(.middle)
                        .help(model.exportDestination?.path ?? "未选择导出目录")
                    Spacer(minLength:8)
                    Button("选择…") { model.chooseExportDestination() }.controlSize(.small)
                }
                HStack(spacing:8) {
                    Button("显示配置文件") { model.revealExportConfiguration() }
                    Button("重新载入") {
                        Task { (model.exportSettings,model.exportOutput) = model.exportConfiguration(); await reload() }
                    }
                }.controlSize(.small)
            }
        }
    }
    /// The stored format is the CLI's, which also knows `auto` and `jpeg`; the
    /// picker offers the three the exporter actually writes.
    private var formatBinding: Binding<String> {
        Binding(get:{ ["png","webp"].contains(model.exportOutput.output.format) ? model.exportOutput.output.format : "jpg" },
                set:{ model.exportOutput.output.format = $0 })
    }
    /// A file written by hand can hold any number; the picker shows the step it is
    /// nearest to rather than blanking out, and only writes a number when tapped.
    private var qualityBinding: Binding<Int> {
        Binding(get:{
            let quality = model.exportOutput.output.quality
            return Self.qualityLevels.min { abs($0.value - quality) < abs($1.value - quality) }?.value ?? 92
        },set:{ model.exportOutput.output.quality = $0 })
    }
    private var qualityCaption: String {
        guard model.exportOutput.output.format != "png" else { return "PNG 无损，不使用质量" }
        return "\(model.exportOutput.output.format == "webp" ? "WebP" : "JPEG") 质量 \(model.exportOutput.output.quality)"
    }
    private func presetTile(key: String,title: String) -> some View {
        let chosen = model.exportSettings.preset == key
        return Button {
            model.exportSettings.preset = key
            Task { await reloadLarge() }
        } label: {
            VStack(spacing:4) {
                // No plate behind the thumbnail: a filled rectangle showed through
                // wherever the photo did not reach, so every tile sat in a grey box
                // of its own instead of on the canvas.
                ZStack {
                    if let image = thumbnails[key] { Image(nsImage:image).resizable().scaledToFit() }
                    else { ProgressView().controlSize(.small) }
                }
                .frame(width:tileWidth,height:Self.tileHeight)
                .overlay { if chosen { RoundedRectangle(cornerRadius:4).strokeBorder(Color.accentColor,lineWidth:2) } }
                Text(title).font(.caption).lineLimit(1)
                    .foregroundStyle(chosen ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
            }
        }.buttonStyle(.plain).help(title)
    }
    /// Every frame is the photo's own shape, so a row of them reads as one photo
    /// graded six ways rather than six different pictures.
    private var tileWidth: CGFloat {
        let size = large?.size ?? CGSize(width:CGFloat(subject?.metadata.width ?? 3),
                                         height:CGFloat(subject?.metadata.height ?? 2))
        guard size.width > 0,size.height > 0 else { return Self.tileHeight * 3 / 2 }
        return min(160,max(56,Self.tileHeight * size.width / size.height))
    }
    private func reload() async {
        guard let subject else { return }
        thumbnails = [:]
        await reloadLarge()
        for preset in [nil] + FilmSimulation.presets.map(Optional.init) {
            thumbnails[preset?.key ?? ""] = await model.exportService.preview(subject,preset:preset,pixels:420)
        }
    }
    /// The big preview is its own render: the thumbnails are too small to judge a
    /// grain or a watermark's placement by.
    private func reloadLarge() async {
        guard let subject else { return }
        let preset = model.exportSettings.preset.isEmpty ? nil : try? FilmSimulation.named(model.exportSettings.preset)
        large = await model.exportService.preview(subject,preset:preset,pixels:1800)
    }
    private func renderTemplates() async {
        guard let subject else {
            watermarkText = ""; exampleName = ""; variableValues = [:]
            watermarkProblem = nil; filenameProblem = nil
            return
        }
        let settings = model.exportSettings
        let watermark = await model.exportService.rendered(settings.watermark,for:subject,preset:settings.preset)
        watermarkText = watermark.text
        watermarkProblem = watermark.problem
        let name = await model.exportService.exampleName(for:subject,settings:settings,
                                                         configuration:model.exportOutput)
        exampleName = name.text
        filenameProblem = name.problem
        variableValues = await model.exportService.values(of:Self.variables.flatMap(\.items).map(\.token),
                                                          for:subject,preset:settings.preset)
    }
    /// The rectangle a photo of this size occupies when fitted into that space.
    private static func fitted(_ image: CGSize,in space: CGSize) -> CGSize {
        guard image.width > 0,image.height > 0 else { return space }
        let scale = min(space.width / image.width,space.height / image.height)
        return CGSize(width:image.width * scale,height:image.height * scale)
    }
    private static func positionTitle(_ position: String) -> String {
        switch position {
        case "top-left": "左上"
        case "top-center": "上中"
        case "top-right": "右上"
        case "bottom-left": "左下"
        case "bottom-center": "下中"
        case "bottom-right": "右下"
        default: "居中"
        }
    }
    /// How far the mark has been dragged off its anchor, said in percent of the
    /// frame — the number a drag produces, in the form it is stored.
    private static func nudge(_ configuration: Configuration.Watermark) -> String {
        let x = configuration.offsetX,y = configuration.offsetY
        guard abs(x) >= 0.005 || abs(y) >= 0.005 else { return "" }
        return String(format:" %+.0f%%, %+.0f%%",x * 100,y * 100)
    }
    /// Every family installed, which is what a font menu is for; the configured
    /// one is kept in the list even if the font has since gone away, so choosing
    /// something else stays possible.
    private static var fontFamilies: [String] {
        NSFontManager.shared.availableFontFamilies.sorted()
    }
    struct QualityLevel { let title: String; let value: Int }
    /// Four points on the curve worth having: small enough to mail, the usual
    /// good-enough, what a print wants, and no visible loss at all.
    static let qualityLevels = [
        QualityLevel(title:"较小",value:75),
        QualityLevel(title:"标准",value:88),
        QualityLevel(title:"高",value:95),
        QualityLevel(title:"最高",value:100),
    ]
    struct Variable { let title: String; let token: String }
    struct VariableGroup { let title: String; let items: [Variable] }
    /// The date is the capture date: `DateTimeRaw` is EXIF's own
    /// `DateTimeOriginal`, and `formatDateTime` takes Go's reference-date layout,
    /// which is why the year is spelled `2006`.
    static let variables: [VariableGroup] = [
        VariableGroup(title:"拍摄时间",items:[
            Variable(title:"日期",token:"{{formatDateTime .DateTimeRaw \"2006-01-02\"}}"),
            Variable(title:"年份",token:"{{formatDateTime .DateTimeRaw \"2006\"}}"),
            Variable(title:"年月",token:"{{formatDateTime .DateTimeRaw \"2006-01\"}}"),
            Variable(title:"时刻",token:"{{formatDateTime .DateTimeRaw \"15:04\"}}"),
            Variable(title:"日期与时刻",token:"{{.DateTime}}"),
        ]),
        VariableGroup(title:"器材",items:[
            Variable(title:"品牌",token:"{{.Make}}"),
            Variable(title:"型号",token:"{{.Model}}"),
            Variable(title:"镜头",token:"{{.LensModel}}"),
        ]),
        VariableGroup(title:"曝光",items:[
            Variable(title:"ISO",token:"{{.ISO}}"),
            Variable(title:"光圈",token:"{{.FNumber}}"),
            Variable(title:"快门",token:"{{.ExposureTime}}"),
            Variable(title:"焦距",token:"{{.FocalLength}}"),
            Variable(title:"曝光补偿",token:"{{.ExposureBias}}"),
        ]),
        VariableGroup(title:"文件",items:[
            Variable(title:"原文件名",token:"{{.name}}"),
            Variable(title:"含扩展名",token:"{{.FileName}}"),
            Variable(title:"预设",token:"{{.preset}}"),
            Variable(title:"序号",token:"{{.index}}"),
        ]),
        VariableGroup(title:"其他",items:[
            Variable(title:"宽",token:"{{.Width}}"),
            Variable(title:"高",token:"{{.Height}}"),
            Variable(title:"纬度",token:"{{.Latitude}}"),
            Variable(title:"经度",token:"{{.Longitude}}"),
            Variable(title:"软件",token:"{{.Software}}"),
        ]),
    ]
    private static func positionKey(row: Int,column: Int) -> String? {
        let columns = ["left","center","right"]
        switch row {
        case 0: return "top-\(columns[column])"
        case 2: return "bottom-\(columns[column])"
        default: return column == 1 ? "center" : nil
        }
    }
}

private extension Color {
    /// `#RRGGBB`, the only form the CLI's configuration accepts.
    init(hexTriplet: String) {
        let value = UInt32(hexTriplet.dropFirst(),radix:16) ?? 0xFFFFFF
        self = Color(.sRGB,red:Double((value >> 16) & 255) / 255,
                     green:Double((value >> 8) & 255) / 255,blue:Double(value & 255) / 255)
    }
    /// And back, through sRGB: the file holds eight bits a channel, so the colour
    /// the picker returns has to be brought into that space before it is written.
    var hexTriplet: String {
        guard let srgb = NSColor(self).usingColorSpace(.sRGB) else { return "#FFFFFF" }
        let value = (Int((srgb.redComponent * 255).rounded()) << 16)
            | (Int((srgb.greenComponent * 255).rounded()) << 8)
            | Int((srgb.blueComponent * 255).rounded())
        return String(format:"#%06X",value)
    }
}

/// Esc leaves the drawer wherever the keyboard focus is. `.onExitCommand` only
/// fired with focus inside the drawer, and opening it leaves focus on the grid it
/// slid off screen, or in the sidebar, so Esc did nothing. The key is left alone
/// while a sheet is up (it dismisses the sheet), while an input method is
/// composing (it cancels the composition), and in any other window.
struct EscapeToClose: NSViewRepresentable {
    var close: () -> Void
    func makeNSView(context: Context) -> Monitor { Monitor() }
    func updateNSView(_ view: Monitor,context: Context) { view.close = close }
    static func dismantleNSView(_ view: Monitor,coordinator: ()) { view.stop() }
    final class Monitor: NSView {
        var close: (() -> Void)?
        private var token: Any?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            token = NSEvent.addLocalMonitorForEvents(matching:.keyDown) { [weak self] event in
                guard let self,let window = self.window,event.window === window,event.keyCode == 53,
                      window.attachedSheet == nil,
                      event.modifierFlags.intersection([.command,.control,.option,.shift]).isEmpty,
                      (window.firstResponder as? NSTextView)?.hasMarkedText() != true else { return event }
                self.close?()
                return nil
            }
        }
        func stop() {
            if let token { NSEvent.removeMonitor(token) }
            token = nil
        }
    }
}
