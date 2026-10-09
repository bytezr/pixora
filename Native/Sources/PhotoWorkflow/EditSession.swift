import Foundation
import CoreGraphics
import PhotoLibrary
import XpixCore

/// A source version follows a file through renames, but not content changes.
public struct SourceRevision: Equatable, Sendable {
    public let id: String
    public let identity: String
    public let modified: Double
    public let size: Int64
    public init(_ asset: Asset) {
        id = asset.id; identity = asset.identity; modified = asset.modified; size = asset.size
    }
    public func validate(_ asset: Asset) throws {
        let values = try asset.url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey,
                                                           .fileResourceIdentifierKey, .volumeUUIDStringKey])
        let currentIdentity: String?
        if let file = values.fileResourceIdentifier, let volume = values.volumeUUIDString {
            currentIdentity = volume + ":" + (try NSKeyedArchiver.archivedData(withRootObject:file, requiringSecureCoding:false)).base64EncodedString()
        } else { currentIdentity = nil }
        guard self == SourceRevision(asset), currentIdentity == identity,
              Int64(values.fileSize ?? -1) == size,
              values.contentModificationDate?.timeIntervalSince1970 == modified else {
            throw XpixError("照片文件已变化，请重新扫描；旧编辑已保留")
        }
    }
}

/// An immutable recipe is the contract between editing, preview and export.
public struct EditSnapshot: Sendable {
    public let source: SourceRevision
    public let grade: ColorGrade
    public init(asset: Asset, grade: ColorGrade) { source = SourceRevision(asset); self.grade = grade }
}

/// Cached pixels may only seed a view when they describe its exact recipe.
public struct EditPreview {
    public let snapshot: EditSnapshot
    public let image: CGImage
    public init(asset: Asset, grade: ColorGrade, image: CGImage) {
        snapshot = EditSnapshot(asset:asset,grade:grade); self.image = image
    }
    public func image(for asset: Asset, grade: ColorGrade) -> CGImage? {
        snapshot.source == SourceRevision(asset) && snapshot.grade == grade ? image : nil
    }
}

/// Owns session caching and durable edits independently of view lifetimes.
public actor EditSession {
    private let archive: EditArchive
    private var cached: [String:EditSnapshot] = [:]
    private var blocked: Set<String> = []
    private var revisions: [String:Int] = [:]
    public init(directory: URL) { archive = EditArchive(directory:directory) }
    public func reset() async {
        cached = [:]; blocked = []; revisions = [:]
        await archive.resetRevisions()
    }
    public func containsEdits(id: String) async throws -> Bool {
        if cached[id] != nil { return true }
        return try await archive.contains(id:id)
    }
    /// Explicit reconnection discards session fingerprints, then the durable archive
    /// validates the selected file's modification time and size on its next load.
    public func invalidate(id: String) {
        cached[id] = nil; blocked.remove(id)
    }
    public func restore(_ asset: Asset) async throws -> ColorGrade? {
        do {
            if cached[asset.id] == nil, try await !archive.contains(id:asset.id), cached[asset.id] == nil { return nil }
            try SourceRevision(asset).validate(asset)
            if let entry = cached[asset.id] {
                guard entry.source == SourceRevision(asset) else {
                    throw XpixError("照片文件已变化，已保留旧编辑但未恢复")
                }
                return entry.grade
            }
            let grade = try await archive.load(id:asset.id,modified:asset.modified,size:asset.size)
            try SourceRevision(asset).validate(asset)
            // A save may have arrived while the archive actor was being read.
            if let latest = cached[asset.id], latest.source == SourceRevision(asset) { return latest.grade }
            if let grade { cached[asset.id] = EditSnapshot(asset:asset,grade:grade) }
            return grade
        } catch {
            blocked.insert(asset.id)
            throw error
        }
    }
    public func save(_ grade: ColorGrade, asset: Asset, revision: Int) async throws {
        guard revision >= (revisions[asset.id] ?? 0) else { return }
        try SourceRevision(asset).validate(asset)
        try grade.validate()
        if blocked.contains(asset.id) {
            revisions[asset.id] = revision
            cached[asset.id] = EditSnapshot(asset:asset,grade:grade)
            throw XpixError("旧编辑受保护，本次修改仅保留在会话内，可导出副本")
        }
        if let previous = cached[asset.id], previous.source != SourceRevision(asset) {
            blocked.insert(asset.id)
            throw XpixError("照片文件已变化，旧编辑未被覆盖")
        }
        revisions[asset.id] = revision
        cached[asset.id] = EditSnapshot(asset:asset,grade:grade)
        try await archive.save(grade,id:asset.id,modified:asset.modified,size:asset.size,revision:revision)
    }
}
