import Foundation

/// Durable edit documents. The caller owns the directory and stable asset identity.
public actor EditArchive {
  private struct Document: Codable {
    var version = 1
    var modified: Double
    var size: Int64
    var grade: ColorGrade
  }
  private let directory: URL
  private var revisions: [String:Int] = [:]
  public init(directory: URL) { self.directory = directory }
  public func contains(id: String) throws -> Bool { FileManager.default.fileExists(atPath:try url(id).path) }
  public func resetRevisions() { revisions = [:] }
  private func url(_ id: String) throws -> URL {
    guard let uuid = UUID(uuidString:id) else { throw XpixError("无效的照片标识") }
    try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
    return directory.appendingPathComponent(uuid.uuidString).appendingPathExtension("json")
  }
  public func load(id: String, modified: Double, size: Int64) throws -> ColorGrade? {
    let file = try url(id)
    guard FileManager.default.fileExists(atPath:file.path) else { return nil }
    let document = try JSONDecoder().decode(Document.self,from:Data(contentsOf:file))
    guard document.version == 1 else { throw XpixError("编辑文件版本不兼容，已保留旧编辑") }
    guard document.modified == modified, document.size == size else {
      throw XpixError("照片文件已变化，已保留旧编辑但未恢复")
    }
    return document.grade
  }
  public func save(_ grade: ColorGrade,id: String, modified: Double,size: Int64,revision: Int) throws {
    guard revision >= (revisions[id] ?? 0) else { return }
    try grade.validate()
    let document = Document(modified:modified,size:size,grade:grade)
    try JSONEncoder().encode(document).write(to:try url(id),options:.atomic)
    revisions[id] = revision
  }
}
