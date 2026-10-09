import Foundation

/// Writes the marks out as XMP sidecars beside the originals. Pixora keeps its
/// marks in its own index and never modifies a photo, so a sidecar is the only
/// way a rating can reach Lightroom, Camera Raw, Bridge or Capture One. The
/// export is one-way: existing packets are read only to preserve foreign fields;
/// their marks are not imported into the index.
public actor PhotoMarkExport {
    public struct Report: Sendable {
        public var written = 0
        /// One line per failure, already phrased for the user.
        public var failures: [String] = []
        public var cancelled = false
    }
    public init() {}

    /// Adobe's convention for a raw file's sidecar replaces the extension rather
    /// than appending to it, so `IMG_0001.CR3` is described by `IMG_0001.xmp`.
    /// Lightroom only reads sidecars for raw files; beside a JPEG the file is
    /// still written, but only tools that look for it will see it.
    public static func sidecar(for asset: Asset) -> URL {
        asset.url.deletingPathExtension().appendingPathExtension("xmp")
    }

    /// `xmp:Label` carries Bridge's English colour names, which is what Bridge and
    /// Lightroom match their own label sets against; a translated name would not
    /// be recognised.
    public static let labelNames = ["", "Red", "Yellow", "Green", "Blue", "Purple"]

    /// A rejected photo is `xmp:Rating` −1, the value Lightroom itself writes, so
    /// a reject survives the trip. The pick flag has no standard field at all, so
    /// it goes in Pixora's own namespace where no other tool can mistake it for
    /// something else.
    public static func document(for asset: Asset) -> String {
        let rating = asset.flag == -1 ? -1 : asset.rating
        var properties = ["   <xmp:Rating>\(rating)</xmp:Rating>"]
        if asset.label > 0, asset.label < labelNames.count {
            properties.append("   <xmp:Label>\(labelNames[asset.label])</xmp:Label>")
        }
        if asset.flag != 0 {
            properties.append("   <pixora:Flag>\(asset.flag == 1 ? "pick" : "reject")</pixora:Flag>")
        }
        return """
        <?xpacket begin="\u{FEFF}" id="W5M0MpCehiHzreSzNTczkc9d"?>
        <x:xmpmeta xmlns:x="adobe:ns:meta/" x:xmptk="Pixora">
         <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <rdf:Description rdf:about=""
            xmlns:xmp="http://ns.adobe.com/xap/1.0/"
            xmlns:pixora="https://xpix.local/ns/1.0/">
        \(properties.joined(separator: "\n"))
          </rdf:Description>
         </rdf:RDF>
        </x:xmpmeta>
        <?xpacket end="w"?>

        """
    }

    /// Unmarked photos are skipped: writing a file that says "no rating" beside
    /// every photo in a folder is litter, not information.
    public static func carriesMarks(_ asset: Asset) -> Bool {
        asset.rating != 0 || asset.flag != 0 || asset.label != 0
    }

    public func export(_ assets: [Asset], includeUnmarked: Bool = false,
                       progress: (@Sendable (Int, Int) async -> Void)? = nil) async -> Report {
        var report = Report()
        let targets = assets.filter { includeUnmarked || Self.carriesMarks($0) }
        let destinations = Dictionary(grouping:targets) { Self.sidecar(for:$0).standardizedFileURL.path.lowercased() }
        for (index, asset) in targets.enumerated() {
            if Task.isCancelled { report.cancelled = true; break }
            guard (0...5).contains(asset.rating), (-1...1).contains(asset.flag), (0...5).contains(asset.label) else {
                report.failures.append("\(asset.name)：评分、旗标或色标无效，未写入")
                await progress?(index + 1,targets.count)
                continue
            }
            let destination = Self.sidecar(for: asset)
            guard destinations[destination.standardizedFileURL.path.lowercased()]?.count == 1 else {
                report.failures.append("\(asset.name)：多个照片共用同名 XMP，未写入")
                await progress?(index + 1,targets.count)
                continue
            }
            var coordinationError: NSError?
            var writeError: Error?
            var wrote = false
            NSFileCoordinator().coordinate(writingItemAt: destination, options: [], error: &coordinationError) { url in
                do {
                    let exists = FileManager.default.fileExists(atPath:url.path)
                    // Explicitly clearing marks updates existing files; it does not
                    // create empty sidecars for otherwise unmarked photographs.
                    guard exists || Self.carriesMarks(asset) else { return }
                    if exists {
                        let size = try url.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? Int.max
                        guard size <= 2 * 1024 * 1024 else { throw LibraryError.image("XMP 文件过大，原文件已保留") }
                    }
                    let data = exists ? try XMPMarkMerge.merge(Data(contentsOf:url),marks:asset)
                        : Data(Self.document(for:asset).utf8)
                    try data.write(to:url,options:.atomic)
                    wrote = true
                }
                catch { writeError = error }
            }
            if let error = coordinationError ?? writeError as NSError? {
                report.failures.append("\(asset.name)：\(error.localizedDescription)")
            } else if wrote {
                report.written += 1
            }
            await progress?(index + 1, targets.count)
        }
        return report
    }
}
