import Foundation

/// User-invoked mutations only. File coordination and I/O stay off the main actor.
public actor PhotoFileOperations {
    private let repository: PhotoRepository
    public init(repository: PhotoRepository) { self.repository = repository }
    public func move(_ asset: Asset, to destination: URL, root: FolderRoot) async throws {
        let source = asset.url
        var coordinationError: NSError?
        var operationError: Error?
        NSFileCoordinator().coordinate(writingItemAt:source,options:.forMoving,writingItemAt:destination,options:[],error:&coordinationError) { from, to in
            do { try FileManager.default.moveItem(at:from,to:to) } catch { operationError = error }
        }
        if let error = coordinationError ?? operationError as NSError? { throw error }
        do {
            let relocated = try PhotoIndexer.read(destination,root:root)
            try await repository.relocate(id:asset.id,to:relocated)
        } catch {
            // Roll back the filesystem move if preserving the annotation association fails.
            do { try FileManager.default.moveItem(at:destination,to:source) }
            catch { throw LibraryError.inaccessible("文件已移动，但索引更新与回滚失败，请重新扫描并检查目标目录：\(destination.path)") }
            throw error
        }
    }
    public func trash(_ asset: Asset) async throws {
        var coordinationError: NSError?; var operationError: Error?
        NSFileCoordinator().coordinate(writingItemAt:asset.url,options:.forDeleting,error:&coordinationError) { url in
            do { try FileManager.default.trashItem(at:url,resultingItemURL:nil) } catch { operationError = error }
        }
        if let error = coordinationError ?? operationError as NSError? { throw error }
        // Only once the file is really gone; a failed trash leaves the row alone.
        try await repository.removeAssets(ids:[asset.id])
    }
}
