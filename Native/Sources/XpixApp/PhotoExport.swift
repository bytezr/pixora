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

/// Live previews of every preset over the photo about to be exported, because a
/// film preset is not something anyone can pick from a name.
struct ExportView: View {
    var model: LibraryModel
    @Environment(\.dismiss) private var dismiss
    @State private var settings = ExportSettings()
    @State private var configuration = Configuration()
    @State private var previews: [String:NSImage] = [:]
    @State private var destination: URL?
    @State private var status = ""
    @State private var busy = false
    private var subject: Asset? { model.selected.first ?? model.assets.first }
    private var targets: [Asset] { model.selected.isEmpty ? [] : model.selected }
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            header
            presets
            Divider()
            settingsRows
            footer
        }
        .padding(16)
        .frame(width:720)
        .task {
            (settings,configuration) = model.exportConfiguration()
            await reloadPreviews()
        }
    }
    private var header: some View {
        HStack {
            Text("导出 \(targets.count) 张").font(.headline)
            Spacer()
            Text(subject?.name ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
    }
    /// The chosen preset is the one with the accent ring — the same way the
    /// inspector marks its focused photo.
    private var presets: some View {
        ScrollView(.horizontal) {
            HStack(spacing:10) {
                presetTile(key:"",title:"原图")
                ForEach(FilmSimulation.presets,id:\.key) { preset in
                    presetTile(key:preset.key,title:preset.name)
                }
            }.padding(.vertical,2)
        }.frame(height:150)
    }
    private func presetTile(key: String,title: String) -> some View {
        let chosen = settings.preset == key
        return Button {
            settings.preset = key
        } label: {
            VStack(spacing:4) {
                ZStack {
                    RoundedRectangle(cornerRadius:4).fill(.quaternary)
                    if let image = previews[key] {
                        Image(nsImage:image).resizable().scaledToFit()
                    } else { ProgressView().controlSize(.small) }
                }
                .frame(width:160,height:100)
                .overlay { if chosen { RoundedRectangle(cornerRadius:4).strokeBorder(Color.accentColor,lineWidth:2) } }
                Text(title).font(.caption).lineLimit(1)
                    .foregroundStyle(chosen ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
            }
        }.buttonStyle(.plain).help(title)
    }
    private var settingsRows: some View {
        VStack(alignment:.leading,spacing:6) {
            row("水印",settings.watermark.isEmpty ? "无" : settings.watermark)
            row("文件名",settings.filename)
            row("输出",  "\(configuration.output.format == "png" ? "PNG" : "JPEG") · 质量 \(configuration.output.quality)")
            HStack(spacing:8) {
                Text("目标").font(.caption).foregroundStyle(.secondary).frame(width:44,alignment:.leading)
                Text(destination?.path ?? "未选择").font(.caption).lineLimit(1).truncationMode(.middle)
                Spacer(minLength:8)
                Button("选择…") { chooseDestination() }
            }
            Text("水印、文件名与输出格式暂由配置文件管理。")
                .font(.caption2).foregroundStyle(.tertiary)
        }
    }
    private func row(_ title: String,_ value: String) -> some View {
        HStack(spacing:8) {
            Text(title).font(.caption).foregroundStyle(.secondary).frame(width:44,alignment:.leading)
            Text(value).font(.caption).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
            Spacer(minLength:0)
        }
    }
    private var footer: some View {
        HStack(spacing:10) {
            Button("显示配置文件") { model.revealExportConfiguration() }
            Button("重新载入配置") {
                Task { (settings,configuration) = model.exportConfiguration(); await reloadPreviews() }
            }
            Spacer()
            if !status.isEmpty { Text(status).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
            Button("导出") { export() }
                .keyboardShortcut(.defaultAction)
                .disabled(busy || destination == nil || targets.isEmpty)
        }
    }
    private func chooseDestination() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.message = "选择导出目录"
        guard panel.runModal() == .OK else { return }
        destination = panel.url
    }
    private func reloadPreviews() async {
        guard let subject else { return }
        previews = [:]
        for preset in [nil] + FilmSimulation.presets.map(Optional.init) {
            let image = await model.exportService.preview(subject,settings:settings,preset:preset,
                                                          configuration:configuration,pixels:480)
            previews[preset?.key ?? ""] = image
        }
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
            if report.failures.isEmpty { dismiss() }
            else { model.error = "部分照片未导出：\n" + report.failures.prefix(5).joined(separator:"\n") }
        }
    }
}
