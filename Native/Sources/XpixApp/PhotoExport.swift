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
    private var previewSource: (id: String,image: CIImage)?

    func preview(_ asset: Asset,settings: ExportSettings,preset: FilmSimulation?,
                 configuration: Configuration,pixels: CGFloat) -> NSImage? {
        guard let source = try? small(asset,pixels:pixels) else { return nil }
        var image = source
        if let preset { image = (try? preset.apply(to:image)) ?? image }
        if !settings.watermark.isEmpty {
            let text = (try? Template().render(settings.watermark,variables:variables(asset,preset:settings.preset))) ?? settings.watermark
            let mark = Watermark(text:text,position:configuration.watermark.position,
                                 opacity:configuration.watermark.opacity,configuration:configuration.watermark)
            image = (try? mark.apply(to:image)) ?? image
        }
        guard let cg = pipeline.context.createCGImage(image,from:image.extent) else { return nil }
        return NSImage(cgImage:cg,size:NSSize(width:cg.width,height:cg.height))
    }

    func export(_ assets: [Asset],settings: ExportSettings,configuration: Configuration,
                to folder: URL,progress: (@Sendable (Int,Int) async -> Void)? = nil) async -> Report {
        var report = Report()
        var used: Set<String> = []
        let preset = settings.preset.isEmpty ? nil : try? FilmSimulation.named(settings.preset)
        for (index,asset) in assets.enumerated() {
            if Task.isCancelled { break }
            do {
                var document = try pipeline.open(asset.url)
                var operations: [any ImageOperation] = []
                if let preset { operations.append(preset) }
                if !settings.watermark.isEmpty {
                    let text = try Template().render(settings.watermark,variables:document.metadata.variables)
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
        let ext = configuration.output.format == "png" ? "png" : "jpg"
        var name = base
        var suffix = 1
        while used.contains(name.lowercased()) {
            suffix += 1
            name = "\(base)-\(suffix)"
        }
        used.insert(name.lowercased())
        return folder.appendingPathComponent(name).appendingPathExtension(ext)
    }

    /// EXIF variables plus the two the app adds, so one template engine serves the
    /// watermark and the output name alike.
    private func variables(_ asset: Asset,preset: String) -> [String:String] {
        var variables = (try? pipeline.open(asset.url).metadata.variables) ?? [:]
        variables["name"] = asset.url.deletingPathExtension().lastPathComponent
        variables["preset"] = preset
        return variables
    }

    private func small(_ asset: Asset,pixels: CGFloat) throws -> CIImage {
        if let previewSource,previewSource.id == asset.id { return previewSource.image }
        let document = try pipeline.open(asset.url)
        let extent = document.image.extent
        let scale = min(1,pixels / max(extent.width,extent.height))
        let image = document.image.transformed(by:CGAffineTransform(scaleX:scale,y:scale))
        previewSource = (asset.id,image)
        return image
    }
}

/// A drawer rather than a sheet: exporting is a workspace, not a question. It
/// slides in over the content column only — the sidebar stays put and in reach —
/// and keeps the main window's own shape: content on the left, a settings column
/// on the right, one status bar along the bottom, so there is no second visual
/// language to learn. Every preset previews live, because a film preset is not
/// something anyone can pick from a name.
struct ExportDrawer: View {
    var model: LibraryModel
    @State private var settings = ExportSettings()
    @State private var configuration = Configuration()
    @State private var thumbnails: [String:NSImage] = [:]
    @State private var large: NSImage?
    @State private var destination: URL?
    @State private var status = ""
    @State private var busy = false
    private var subject: Asset? { model.selected.first ?? model.assets.first }
    private var targets: [Asset] { model.selected }
    var body: some View {
        VStack(spacing:0) {
            HStack(spacing:0) {
                // The bar floats over the photo exactly where the marking bar
                // floated over the grid: the photos and their bar leave together,
                // and this arrives in the space they left.
                ZStack(alignment:.top) {
                    preview
                    topBar
                }
                Divider()
                settingsColumn
            }
            statusBar
        }
        .background(ContentCanvas.color)
        .onExitCommand { close() }
        .task {
            (settings,configuration) = model.exportConfiguration()
            await reload()
        }
    }
    /// The way back is a button, not a keystroke someone has to know about.
    private var topBar: some View {
        HStack(spacing:10) {
            // Bordered, like the toolbar button that opened the drawer: one is the
            // way in and the other the way out.
            Button { close() } label: { Label("返回",systemImage:"chevron.left") }
                .buttonStyle(.bordered)
                .help("返回照片浏览 Esc").accessibilityLabel("返回")
            Text("导出 \(targets.count) 张").font(.callout.weight(.medium))
            Spacer(minLength:8)
            Text(subject?.name ?? "").font(.caption).foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.middle)
        }
        .controlSize(.small)
        .padding(.horizontal,10).frame(height:ChromeMetrics.markingHeight)
        .glassBar(Capsule())
        .padding(.horizontal,ChromeMetrics.margin).padding(.top,ChromeMetrics.gap)
    }
    /// The content area, and like the content area it is the photo that fills it.
    private var preview: some View {
        ZStack {
            ContentCanvas.color
            if let large {
                Image(nsImage:large).resizable().interpolation(.high).scaledToFit()
                    .padding(.top,ChromeMetrics.top).padding([.horizontal,.bottom],ChromeMetrics.margin)
            } else if subject == nil {
                ContentUnavailableView("没有可导出的照片",systemImage:"square.and.arrow.up")
            } else {
                ProgressView()
            }
        }.frame(maxWidth:.infinity,maxHeight:.infinity)
    }
    /// The settings column, in the sidebar's material and the sidebar's rhythm.
    private var settingsColumn: some View {
        VStack(alignment:.leading,spacing:0) {
            Text("胶片预设").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                .padding(.horizontal,12).frame(height:ChromeMetrics.panelHeader,alignment:.leading)
            ScrollView {
                VStack(spacing:8) {
                    presetTile(key:"",title:"原图")
                    ForEach(FilmSimulation.presets,id:\.key) { preset in
                        presetTile(key:preset.key,title:preset.name)
                    }
                }.padding(.horizontal,12).padding(.bottom,8)
            }
            Divider()
            VStack(alignment:.leading,spacing:8) {
                row("水印",settings.watermark.isEmpty ? "无" : settings.watermark)
                row("文件名",settings.filename)
                row("输出","\(configuration.output.format == "png" ? "PNG" : "JPEG") · 质量 \(configuration.output.quality)")
                HStack(spacing:8) {
                    Text("目标").font(.caption).foregroundStyle(.secondary).frame(width:44,alignment:.leading)
                    Text(destination?.lastPathComponent ?? "未选择").font(.caption)
                        .lineLimit(1).truncationMode(.middle)
                        .help(destination?.path ?? "未选择导出目录")
                    Spacer(minLength:8)
                    Button("选择…") { chooseDestination() }.controlSize(.small)
                }
                HStack(spacing:8) {
                    Button("显示配置文件") { model.revealExportConfiguration() }
                    Button("重新载入") { Task { (settings,configuration) = model.exportConfiguration(); await reload() } }
                }.controlSize(.small)
                Text("水印、文件名与输出格式暂由配置文件管理。")
                    .font(.caption2).foregroundStyle(.tertiary).fixedSize(horizontal:false,vertical:true)
            }.padding(12)
        }
        .frame(width:300)
        .background(.regularMaterial)
    }
    private func presetTile(key: String,title: String) -> some View {
        let chosen = settings.preset == key
        return Button {
            settings.preset = key
            Task { await reloadLarge() }
        } label: {
            VStack(spacing:4) {
                ZStack {
                    RoundedRectangle(cornerRadius:4).fill(.quaternary)
                    if let image = thumbnails[key] { Image(nsImage:image).resizable().scaledToFit() }
                    else { ProgressView().controlSize(.small) }
                }
                .frame(height:110)
                .overlay { if chosen { RoundedRectangle(cornerRadius:4).strokeBorder(Color.accentColor,lineWidth:2) } }
                Text(title).font(.caption).lineLimit(1)
                    .foregroundStyle(chosen ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
                    .frame(maxWidth:.infinity,alignment:.leading)
            }
        }.buttonStyle(.plain).help(title)
    }
    private func row(_ title: String,_ value: String) -> some View {
        HStack(alignment:.firstTextBaseline,spacing:8) {
            Text(title).font(.caption).foregroundStyle(.secondary).frame(width:44,alignment:.leading)
            Text(value).font(.caption).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
            Spacer(minLength:0)
        }
    }
    /// The same fixed, opaque bar the main window ends with.
    private var statusBar: some View {
        HStack(spacing:12) {
            Text(destination?.path ?? "未选择导出目录").lineLimit(1).truncationMode(.middle)
            Spacer(minLength:8)
            if !status.isEmpty { Text(status).lineLimit(1) }
            Button("导出") { export() }
                .keyboardShortcut(.defaultAction)
                .disabled(busy || destination == nil || targets.isEmpty)
        }
        .font(.caption).foregroundStyle(.secondary).controlSize(.small)
        .padding(.horizontal,12).frame(height:34)
        .background(StatusCanvas.color)
    }
    private func close() {
        guard !busy else { return }
        withAnimation(.smooth(duration:0.25)) { model.exporting = false }
    }
    private func chooseDestination() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.message = "选择导出目录"
        guard panel.runModal() == .OK else { return }
        destination = panel.url
    }
    private func reload() async {
        guard let subject else { return }
        thumbnails = [:]
        await reloadLarge()
        for preset in [nil] + FilmSimulation.presets.map(Optional.init) {
            thumbnails[preset?.key ?? ""] = await model.exportService.preview(
                subject,settings:settings,preset:preset,configuration:configuration,pixels:420)
        }
    }
    /// The big preview is its own render: the thumbnails are too small to judge a
    /// grain or a watermark's placement by.
    private func reloadLarge() async {
        guard let subject else { return }
        let preset = settings.preset.isEmpty ? nil : try? FilmSimulation.named(settings.preset)
        large = await model.exportService.preview(subject,settings:settings,preset:preset,
                                                  configuration:configuration,pixels:1800)
    }
    private func export() {
        guard let destination else { return }
        busy = true; status = "正在导出…"
        Task {
            // The panel's grant is what lets a sandboxed app write here at all.
            let scoped = destination.startAccessingSecurityScopedResource()
            defer { if scoped { destination.stopAccessingSecurityScopedResource() } }
            let report = await model.exportService.export(targets,settings:settings,configuration:configuration,
                                                          to:destination) { done,total in
                await MainActor.run { status = "正在导出：\(done)/\(total)" }
            }
            busy = false
            status = "已导出 \(report.written) 张"
            if report.failures.isEmpty { withAnimation(.smooth(duration:0.25)) { model.exporting = false } }
            else { model.error = "部分照片未导出：\n" + report.failures.prefix(5).joined(separator:"\n") }
        }
    }
}
