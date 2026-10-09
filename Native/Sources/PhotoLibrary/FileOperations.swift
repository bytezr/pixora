import Foundation

/// User-invoked mutations only. File coordination and I/O stay off the main actor.
public actor PhotoFileOperations {
    public struct BatchReport: Sendable {
        public struct Failure: Sendable { public let path: String; public let reason: String }
        public var succeededIDs: [String] = []
        public var failures: [Failure] = []
        public var cancelled = false
        public init() {}
    }
    private let repository: PhotoRepository
    private let trashItem: @Sendable (URL) throws -> URL
    public init(repository: PhotoRepository) {
        self.repository = repository
        trashItem = { url in
            var result: NSURL?
            try FileManager.default.trashItem(at:url,resultingItemURL:&result)
            guard let result else { throw LibraryError.inaccessible("无法取得废纸篓中的文件位置") }
            return result as URL
        }
    }
    /// Tests supply a temporary trash directory, leaving the user's Trash untouched.
    init(repository: PhotoRepository, trashItem: @escaping @Sendable (URL) throws -> URL) {
        self.repository = repository; self.trashItem = trashItem
    }
    private func stem(_ url: URL) -> String { url.deletingPathExtension().lastPathComponent.lowercased() }
    private func siblings(_ url: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at:url.deletingLastPathComponent(),includingPropertiesForKeys:nil)
            .filter { stem($0) == stem(url) }
    }
    private func sidecar(_ source: URL) throws -> URL? {
        let entries = try siblings(source)
        let sidecars = entries.filter { $0.pathExtension.lowercased() == "xmp" }
        guard !sidecars.isEmpty else { return nil }
        guard sidecars.count == 1 else { throw LibraryError.inaccessible("存在多个同名 XMP，无法确定照片的边车文件") }
        guard !entries.contains(where: {
            PhotoIndexer.extensions.contains($0.pathExtension.lowercased()) && $0.standardizedFileURL != source.standardizedFileURL
        }) else { throw LibraryError.inaccessible("同名照片共用 XMP，请先分离边车文件再操作") }
        let values = try sidecars[0].resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else {
            throw LibraryError.inaccessible("XMP 不是普通文件，无法随照片操作")
        }
        return sidecars[0]
    }
    private func coordinatedMove(_ source: URL, to destination: URL, validating asset: Asset? = nil) throws {
        var coordinationError: NSError?; var operationError: Error?
        NSFileCoordinator().coordinate(writingItemAt:source,options:.forMoving,writingItemAt:destination,options:[],error:&coordinationError) { from, to in
            do {
                if let asset { try PhotoIndexer.validate(asset,at:from) }
                try FileManager.default.moveItem(at:from,to:to)
            } catch { operationError = error }
        }
        if let error = coordinationError ?? operationError as NSError? { throw error }
    }
    private func rollback(_ moves: [(source: URL, destination: URL)]) throws {
        var failed = false
        for move in moves.reversed() {
            do { try coordinatedMove(move.destination,to:move.source) } catch { failed = true }
        }
        if failed { throw LibraryError.inaccessible("文件操作与回滚未完成，请检查原目录和目标位置后重新扫描") }
    }
    public func move(_ asset: Asset, to destination: URL, root: FolderRoot) async throws {
        let source = asset.url
        try PhotoIndexer.validate(asset)
        guard source.standardizedFileURL != destination.standardizedFileURL else { return }
        let companion = try sidecar(source)
        let targetCompanion = destination.deletingPathExtension().appendingPathExtension("xmp")
        let keepsCompanion = source.deletingLastPathComponent().standardizedFileURL == destination.deletingLastPathComponent().standardizedFileURL && stem(source) == stem(destination)
        if companion != nil, !keepsCompanion {
            guard try !siblings(destination).contains(where: {
                $0.pathExtension.lowercased() == "xmp" || PhotoIndexer.extensions.contains($0.pathExtension.lowercased())
            }) else {
                throw LibraryError.inaccessible("目标已有同名照片或 XMP，请更换名称；不会覆盖现有文件")
            }
        }
        var moved: [(source: URL, destination: URL)] = []
        do {
            try coordinatedMove(source,to:destination,validating:asset); moved.append((source,destination))
            if let companion, !keepsCompanion {
                try coordinatedMove(companion,to:targetCompanion); moved.append((companion,targetCompanion))
            }
            let relocated = try PhotoIndexer.read(destination,root:root)
            try await repository.relocate(id:asset.id,to:relocated)
        } catch {
            try rollback(moved)
            throw error
        }
    }
    public func trash(_ asset: Asset) async throws {
        try PhotoIndexer.validate(asset)
        let companion = try sidecar(asset.url)
        var trashed: [(source: URL, destination: URL)] = []
        do {
            // Keep resulting URLs so a later filesystem or database failure can be compensated.
            for source in [companion, asset.url].compactMap({ $0 }) {
                var coordinationError: NSError?; var operationError: Error?; var destination: URL?
                NSFileCoordinator().coordinate(writingItemAt:source,options:.forDeleting,error:&coordinationError) { url in
                    do {
                        if source == asset.url { try PhotoIndexer.validate(asset,at:url) }
                        destination = try trashItem(url)
                    } catch { operationError = error }
                }
                if let destination { trashed.append((source,destination)) }
                if let error = coordinationError ?? operationError as NSError? { throw error }
            }
            try await repository.archiveTrashedAsset(id:asset.id)
        } catch {
            try rollback(trashed)
            throw error
        }
    }
    /// Colliding destination names are rejected as a group before any file moves.
    /// Independent failures do not prevent the remaining photos from being processed.
    public func moveBatch(_ assets: [Asset], to folder: URL, root: FolderRoot,
                          progress: (@Sendable (Int,Int) async -> Void)? = nil) async -> BatchReport {
        var report = BatchReport()
        let names = Dictionary(grouping:assets,by:{ $0.name.lowercased() })
        for (index,asset) in assets.enumerated() {
            if Task.isCancelled { report.cancelled = true; break }
            do {
                guard names[asset.name.lowercased()]?.count == 1 else { throw LibraryError.inaccessible("所选照片存在同名目标，请分别移动或先重命名") }
                try await move(asset,to:folder.appendingPathComponent(asset.name),root:root)
                report.succeededIDs.append(asset.id)
            } catch { report.failures.append(.init(path:asset.path,reason:error.localizedDescription)) }
            await progress?(index + 1,assets.count)
        }
        return report
    }
    public func trashBatch(_ assets: [Asset], progress: (@Sendable (Int,Int) async -> Void)? = nil) async -> BatchReport {
        var report = BatchReport()
        for (index,asset) in assets.enumerated() {
            if Task.isCancelled { report.cancelled = true; break }
            do { try await trash(asset); report.succeededIDs.append(asset.id) }
            catch { report.failures.append(.init(path:asset.path,reason:error.localizedDescription)) }
            await progress?(index + 1,assets.count)
        }
        return report
    }
}
