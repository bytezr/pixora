import Foundation
import PhotoLibrary
import XpixCore

/// Explicit, user-selected reconnection; never guesses from a matching filename.
/// The host quiesces editing and file mutations while reconnecting.
public actor LibraryRelinkService {
    private let repository: PhotoRepository
    private let edits: EditSession
    public init(repository: PhotoRepository, edits: EditSession) {
        self.repository = repository; self.edits = edits
    }
    public func reconnect(id: String, to destination: URL, root: FolderRoot) async throws -> Asset {
        let old = try await repository.asset(id:id)
        guard old.missing, !FileManager.default.fileExists(atPath:old.path) else {
            throw XpixError("原文件仍然存在或尚未标记为丢失，请重新扫描后再定位")
        }
        let target = destination.resolvingSymlinksInPath().standardizedFileURL
        let rootURL = URL(fileURLWithPath:root.path).resolvingSymlinksInPath().standardizedFileURL
        guard target.path.hasPrefix(rootURL.path + "/"), PhotoIndexer.extensions.contains(target.pathExtension.lowercased()) else {
            throw XpixError("请选择已管理目录中的图片文件")
        }
        let relative = String(target.path.dropFirst(rootURL.path.count + 1))
        let indexedTarget = URL(fileURLWithPath:root.path,isDirectory:true).appendingPathComponent(relative)
        let relocated = try PhotoIndexer.read(indexedTarget,root:root)
        let candidate = try await repository.asset(identity:relocated.identity)
        if let candidate, candidate.id != id, try await edits.containsEdits(id:candidate.id) {
            throw XpixError("目标照片已有编辑记录，无法合并；原关联已保留")
        }
        try SourceRevision(relocated).validate(relocated)
        try await repository.reconnectMissing(id:id,to:relocated,
            replacingUnmarkedID:candidate.flatMap { $0.id == id ? nil : $0.id })
        await edits.invalidate(id:id)
        return try await repository.asset(id:id)
    }
}
