import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import PhotoLibrary
import PhotoWorkflow
import XpixCore
import XpixConfig

/// Generated-fixture smoke benchmark. No user library or private photos are opened.
@main struct WorkflowBenchmark {
    struct Report: Encodable {
        let version = 1
        let fixture = "generated-sRGB-PNG"
        let os = ProcessInfo.processInfo.operatingSystemVersionString
        let processors = ProcessInfo.processInfo.activeProcessorCount
        let width: Int
        let height: Int
        let iterations: Int
        let proxyLimit = 2560
        let measurements: [RenderPerformance.Summary]
        let scheduler: QueueReport
    }
    struct QueueReport: Encodable { let submitted: Int; let replaced: Int; let rendered: Int }
    static func main() async {
        do {
            var width = 3000, height = 2000, iterations = 12
            var arguments = Array(CommandLine.arguments.dropFirst())
            if arguments == ["--help"] {
                print("pixora-benchmark [--width 64...8000] [--height 64...8000] [--iterations 1...100]\nOutputs JSON; timings are observations, not pass/fail thresholds.")
                return
            }
            while !arguments.isEmpty {
                let option = arguments.removeFirst()
                guard !arguments.isEmpty, let value = Int(arguments.removeFirst()) else { throw XpixError("需要整数参数") }
                switch option {
                case "--width": width = value
                case "--height": height = value
                case "--iterations": iterations = value
                default: throw XpixError("未知参数：\(option)")
                }
            }
            guard (64...8000).contains(width), (64...8000).contains(height), width * height <= 32_000_000,
                  (1...100).contains(iterations) else { throw XpixError("尺寸或迭代次数超出范围（最多 32 MP）") }
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("pixora-benchmark-\(UUID())")
            try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
            defer { try? FileManager.default.removeItem(at:directory) }
            let url = directory.appendingPathComponent("fixture.png")
            try fixture(at:url,width:width,height:height)
            let repository = try PhotoRepository(url:directory.appendingPathComponent("library.sqlite"))
            let root = try await repository.addRoot(directory)
            let asset = try PhotoIndexer.read(url,root:root)
            let performance = RenderPerformance(sampleLimit:iterations + 5)
            let renderer = EditRenderer(performance:performance)
            _ = try await renderer.loadAsset(asset)
            // Includes the first frame; no claim of a warm GPU or cold disk cache.
            for index in 0..<iterations {
                var grade = ColorGrade()
                grade.exposure = Float(index % 7 - 3) * 0.15
                grade.clarity = 15; grade.saturation = 10
                guard await renderer.render(.init(asset:asset.id,grade:grade,cropped:true,warning:false)) != nil else {
                    throw XpixError("编辑预览渲染失败")
                }
            }
            guard await renderer.renderDetail(.init(asset:asset.id,grade:ColorGrade(),
                rect:CGRect(x:0.25,y:0.25,width:0.25,height:0.25),pixels:CGSize(width:512,height:512))) != nil else {
                throw XpixError("原像素区域渲染失败")
            }
            let exporter = PhotoExportService(performance:performance)
            var settings = ExportSettings(); settings.watermarkEnabled = false; settings.filename = "result"
            let exported = await exporter.export([asset],settings:settings,configuration:Configuration(),to:directory)
            guard exported.written == 1, exported.failures.isEmpty else { throw XpixError("导出失败") }
            let measurements = performance.summaries()
            let scheduler = LatestRenderScheduler<EditRenderer.Request,EditRenderer.Result> { await renderer.render($0) }
            let timeout = Task {
                try? await Task.sleep(for:.seconds(30))
                if !Task.isCancelled { scheduler.stop() }
            }
            defer { timeout.cancel(); scheduler.stop() }
            for index in 0..<100 {
                var grade = ColorGrade(); grade.exposure = Float(index) / 100
                scheduler.submit(.init(asset:asset.id,grade:grade,cropped:true,warning:false))
            }
            var reachedLatest = false
            for await frame in scheduler.frames {
                if abs(frame.grade.exposure - 0.99) < 0.0001 { reachedLatest = true; break }
            }
            scheduler.stop()
            guard reachedLatest else { throw XpixError("渲染调度未完成最新请求") }
            let statistics = scheduler.statistics
            let report = Report(width:width,height:height,iterations:iterations,measurements:measurements,
                scheduler:QueueReport(submitted:statistics.submitted,replaced:statistics.replaced,rendered:statistics.rendered))
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted,.sortedKeys]
            FileHandle.standardOutput.write(try encoder.encode(report)); FileHandle.standardOutput.write(Data("\n".utf8))
        } catch {
            FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8)); exit(1)
        }
    }
    private static func fixture(at url: URL,width: Int,height: Int) throws {
        guard let context = CGContext(data:nil,width:width,height:height,bitsPerComponent:8,bytesPerRow:0,
            space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue) else { throw XpixError("无法生成样张") }
        for y in 0..<16 {
            for x in 0..<24 {
                context.setFillColor(CGColor(red:CGFloat(x + 1) / 25,green:CGFloat(y + 1) / 17,
                                             blue:CGFloat((x * 7 + y * 3) % 24) / 24,alpha:1))
                context.fill(CGRect(x:x * width / 24,y:y * height / 16,width:width / 24 + 1,height:height / 16 + 1))
            }
        }
        guard let image = context.makeImage(), let destination = CGImageDestinationCreateWithURL(url as CFURL,UTType.png.identifier as CFString,1,nil) else { throw XpixError("无法编码样张") }
        CGImageDestinationAddImage(destination,image,nil)
        guard CGImageDestinationFinalize(destination) else { throw XpixError("无法写入样张") }
    }
}
