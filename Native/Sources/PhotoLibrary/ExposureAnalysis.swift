import Foundation

/// Store measurements instead of a verdict so a new threshold needs no re-decode.
struct ExposureReading: Encodable, Sendable {
    let shadowClipping: Double
    let highlightClipping: Double
    let shadows: Double
    let midtones: Double
    let highlights: Double

    init(_ histogram: Histogram) {
        shadowClipping = histogram.shadowClipping
        highlightClipping = histogram.highlightClipping
        (shadows,midtones,highlights) = histogram.tonalShare
    }
}

/// An explicit pass over original previews. Snapshot IDs because every successful
/// write removes one row from the unanalysed query, shifting its page offsets.
public enum ExposureAnalysis {
    public static let clippingPercent = 2
    public struct Report: Sendable {
        public let total: Int
        public fileprivate(set) var processed = 0
        public fileprivate(set) var saved = 0
        public var failed: Int { processed - saved }
    }

    public static func run(matching query: PhotoQuery, repository: PhotoRepository, originals: ThumbnailService,
                           progress: @Sendable (Report) async -> Void = { _ in }) async throws -> Report {
        guard query.availability != .missing else { return Report(total:0) }
        var pending = query
        pending.availability = .available
        pending.exposure = .unanalyzed
        let ids = try await repository.matchingAssetIDs(pending).sorted()
        var report = Report(total:ids.count)
        let batchSize = 32
        for start in stride(from:0,to:ids.count,by:batchSize) {
            if Task.isCancelled { break }
            let batch = Set(ids[start..<min(start + batchSize,ids.count)])
            let assets = try await repository.selectionAssets(ids:batch,matching:pending)
            var readings: [(Asset,ExposureReading)] = []
            var processed = batch.count - assets.count
            for asset in assets {
                if Task.isCancelled { break }
                do {
                    try PhotoIndexer.validate(asset)
                    let image = try await originals.image(for:asset,pixels:512)
                    let histogram = try HistogramService.count(image,maxDimension:512)
                    readings.append((asset,ExposureReading(histogram)))
                } catch is CancellationError where Task.isCancelled { break }
                catch { /* Leave unreadable files unanalysed for the next pass. */ }
                processed += 1
            }
            report.saved += try await repository.saveExposure(readings)
            report.processed += processed
            await progress(report)
        }
        return report
    }
}
