import Foundation
import CryptoKit
import PhotoLibrary
import XpixCore
import XpixConfig

/// A portable, checksummed directory. Originals and disposable caches are excluded.
/// Callers must stop mutations and flush edits before invoking this service.
public actor LibraryBackup {
    public struct Summary: Sendable {
        public let created: Date
        public let fileCount: Int
        public let bytes: Int64
    }
    private struct Manifest: Codable {
        var version = 1
        var created = Date()
        var files: [String:String]
    }
    private let base: URL
    private let repository: PhotoRepository
    private let fm = FileManager.default
    private let settings = ["export.toml","watermarks.json"]
    public init(directory: URL,repository: PhotoRepository) { base = directory; self.repository = repository }
    private func digest(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom:url); defer { try? handle.close() }
        var hash = SHA256()
        while let data = try handle.read(upToCount:1024 * 1024), !data.isEmpty { hash.update(data:data) }
        return hash.finalize().map { String(format:"%02x",$0) }.joined()
    }
    private func allowed(_ name: String) -> Bool {
        if name == "library.sqlite" || settings.contains(name) { return true }
        let components = name.split(separator:"/",omittingEmptySubsequences:false)
        return components.count == 2 && components[0] == "Edits" && components[1].hasSuffix(".json")
            && UUID(uuidString:String(components[1].dropLast(5))) != nil
    }
    private func regular(_ url: URL) throws {
        let values = try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else { throw XpixError("备份包含不支持的文件或符号链接") }
    }
    public func create(at destination: URL) async throws {
        guard !fm.fileExists(atPath:destination.path) else { throw XpixError("备份目标已存在，请选择新名称") }
        let stage = destination.deletingLastPathComponent().appendingPathComponent(".pixora-backup-\(UUID())")
        try fm.createDirectory(at:stage,withIntermediateDirectories:true)
        defer { try? fm.removeItem(at:stage) }
        try await repository.backup(to:stage.appendingPathComponent("library.sqlite"))
        var names = ["library.sqlite"]
        for name in settings where fm.fileExists(atPath:base.appendingPathComponent(name).path) {
            try regular(base.appendingPathComponent(name))
            try fm.copyItem(at:base.appendingPathComponent(name),to:stage.appendingPathComponent(name)); names.append(name)
        }
        let edits = base.appendingPathComponent("Edits")
        if fm.fileExists(atPath:edits.path) {
            try fm.createDirectory(at:stage.appendingPathComponent("Edits"),withIntermediateDirectories:true)
            for file in try fm.contentsOfDirectory(at:edits,includingPropertiesForKeys:nil) {
                let name = "Edits/" + file.lastPathComponent
                guard allowed(name) else { throw XpixError("编辑目录包含无法备份的文件：\(file.lastPathComponent)") }
                try regular(file); try fm.copyItem(at:file,to:stage.appendingPathComponent(name)); names.append(name)
            }
        }
        var hashes: [String:String] = [:]
        for name in names { hashes[name] = try digest(stage.appendingPathComponent(name)) }
        try JSONEncoder().encode(Manifest(files:hashes)).write(to:stage.appendingPathComponent("manifest.json"),options:.atomic)
        try fm.moveItem(at:stage,to:destination)
    }
    public func inspect(_ input: URL) throws -> Summary {
        let root = try input.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
        guard root.isDirectory == true, root.isSymbolicLink != true else { throw XpixError("请选择完整的 Pixora 备份目录") }
        // Foundation may enumerate /private/var URLs for an input under /var.
        // Use one canonical base before deriving manifest-relative paths.
        let directory = input.resolvingSymlinksInPath().standardizedFileURL
        let manifestURL = directory.appendingPathComponent("manifest.json"); try regular(manifestURL)
        let manifest = try JSONDecoder().decode(Manifest.self,from:Data(contentsOf:manifestURL))
        guard manifest.version == 1, manifest.files["library.sqlite"] != nil else { throw XpixError("备份格式不兼容或缺少索引") }
        guard let entries = fm.enumerator(at:directory,includingPropertiesForKeys:[.isDirectoryKey,.isSymbolicLinkKey]) else { throw XpixError("无法读取备份目录") }
        for case let entry as URL in entries {
            let values = try entry.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
            guard values.isSymbolicLink != true else { throw XpixError("备份不能包含符号链接") }
            let normalized = entry.resolvingSymlinksInPath().standardizedFileURL
            guard normalized.path.hasPrefix(directory.path + "/") else { throw XpixError("备份包含非法路径") }
            let name = String(normalized.path.dropFirst(directory.path.count + 1))
            if values.isDirectory == true {
                guard name == "Edits" else { throw XpixError("备份包含未登记目录") }
            } else {
                guard name == "manifest.json" || manifest.files[name] != nil else { throw XpixError("备份包含未登记文件：\(name)（\(input.path)）") }
            }
        }
        let edits = directory.appendingPathComponent("Edits")
        if fm.fileExists(atPath:edits.path), try edits.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink == true {
            throw XpixError("备份编辑目录不能为符号链接")
        }
        var bytes: Int64 = 0
        for (name,hash) in manifest.files {
            guard allowed(name) else { throw XpixError("备份包含非法路径") }
            let file = directory.appendingPathComponent(name); try regular(file)
            guard try digest(file) == hash else { throw XpixError("备份校验失败：\(name)") }
            bytes += Int64(try file.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0)
        }
        try PhotoRepository.validateBackup(directory.appendingPathComponent("library.sqlite"))
        return Summary(created:manifest.created,fileCount:manifest.files.count,bytes:bytes)
    }
    /// Restore validates a private staged copy before touching the live library.
    /// A persistent recovery record makes an interrupted restore roll back at startup.
    public func restore(from source: URL) async throws -> URL {
        let work = base.appendingPathComponent("RestoreWork")
        guard !fm.fileExists(atPath:work.path) else { throw XpixError("存在未完成的恢复，请重新打开资料库完成回滚") }
        try fm.createDirectory(at:work,withIntermediateDirectories:true)
        let incoming = work.appendingPathComponent("incoming")
        var installed = false
        defer { if !installed { try? fm.removeItem(at:work) } }
        _ = try inspect(source)
        try fm.copyItem(at:source,to:incoming)
        _ = try inspect(incoming)
        let rollback = base.appendingPathComponent("Backups",isDirectory:true).appendingPathComponent("before-restore-\(UUID()).pixorabackup")
        try fm.createDirectory(at:rollback.deletingLastPathComponent(),withIntermediateDirectories:true)
        try await create(at:rollback)
        try Data(rollback.lastPathComponent.utf8).write(to:work.appendingPathComponent("rollback.txt"),options:.atomic)
        installed = true
        do {
            try await install(incoming)
            try fm.removeItem(at:work)
        } catch {
            do { try await install(rollback); try fm.removeItem(at:work) }
            catch { throw XpixError("恢复与回滚未完成；已保留恢复副本，请重新启动后重试") }
            throw error
        }
        return rollback
    }
    /// Must run before loading roots or starting any editing/indexing workflow.
    public func recoverInterruptedRestore() async throws {
        let work = base.appendingPathComponent("RestoreWork")
        guard fm.fileExists(atPath:work.path) else { return }
        let record = work.appendingPathComponent("rollback.txt")
        if fm.fileExists(atPath:record.path) {
            let name = try String(contentsOf:record,encoding:.utf8)
            guard name.hasPrefix("before-restore-"), name.hasSuffix(".pixorabackup"), !name.contains("/"), !name.contains("\\") else { throw XpixError("恢复记录无效") }
            let rollback = base.appendingPathComponent("Backups").appendingPathComponent(name)
            _ = try inspect(rollback)
            try await install(rollback)
        }
        try fm.removeItem(at:work)
    }
    private func install(_ directory: URL) async throws {
        _ = try inspect(directory)
        // A failure at any point is compensated from the complete pre-restore backup.
        for name in ["Edits"] + settings {
            let target = base.appendingPathComponent(name), source = directory.appendingPathComponent(name)
            if fm.fileExists(atPath:target.path) { try fm.removeItem(at:target) }
            if fm.fileExists(atPath:source.path) { try fm.copyItem(at:source,to:target) }
        }
        try await repository.restore(from:directory.appendingPathComponent("library.sqlite"))
    }
}
