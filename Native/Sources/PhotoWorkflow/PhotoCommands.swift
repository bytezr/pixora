import Foundation
import PhotoLibrary
import XpixCore

public enum PhotoCommandError: LocalizedError {
    case invalidParameters(String)
    public var errorDescription: String? { if case let .invalidParameters(message) = self { return message }; return nil }
}

/// Immutable inputs captured by the caller, independent of selection or view lifetime.
/// Add new operations here as UI entry points move onto the workflow boundary.
public enum PhotoCommand: Sendable {
    case mark(ids: Set<String>, rating: Int?, flag: Int?, label: Int?)
    case saveEdit(asset: Asset, grade: ColorGrade, revision: Int)
    case saveCopy(asset: Asset, grade: ColorGrade)
    case export(PhotoExportRequest)
    case exportMarks(assets: [Asset], includeUnmarked: Bool)
    case performance
    case commands
    case query(PhotoQuery, offset: Int, limit: Int)
    case inspect(id: String)

    public enum ID: String, CaseIterable, Codable, Sendable {
        case mark = "photo.mark"
        case saveEdit = "develop.save"
        case saveCopy = "photo.saveCopy"
        case export = "photo.export"
        case exportMarks = "photo.exportMarks"
        case performance = "render.performance"
        case commands = "engine.commands"
        case query = "catalog.query"
        case inspect = "photo.inspect"
    }
    public var id: ID {
        switch self {
        case .mark: return .mark
        case .saveEdit: return .saveEdit
        case .saveCopy: return .saveCopy
        case .export: return .export
        case .exportMarks: return .exportMarks
        case .performance: return .performance
        case .commands: return .commands
        case .query: return .query
        case .inspect: return .inspect
        }
    }
}

public enum PhotoCommandResult: Sendable {
    case completed
    case copy(URL)
    case exported(PhotoExportService.Report)
    case marksExported(PhotoMarkExport.Report)
    case performance([RenderPerformance.Summary])
    case commands([PhotoCommandDescriptor])
    case page(PhotoPage)
    case asset(Asset)
}

/// One validation and execution path for menus, shortcuts, inspector and scripts.
/// Service actors retain their own isolation and persistence contracts; this façade
/// does not claim to make file operations and SQLite one atomic transaction.
public actor PhotoCommandService {
    private let repository: PhotoRepository
    private let edits: EditSession
    private let copies: PhotoEditService
    private let exports: PhotoExportService
    private let marks: PhotoMarkExport
    private let performance: RenderPerformance
    public init(repository: PhotoRepository, edits: EditSession, copies: PhotoEditService = PhotoEditService(),
                exports: PhotoExportService? = nil, marks: PhotoMarkExport = PhotoMarkExport(),
                performance: RenderPerformance? = nil) {
        self.repository = repository; self.edits = edits; self.copies = copies
        let measurements = performance ?? exports?.performance ?? RenderPerformance()
        self.exports = exports ?? PhotoExportService(performance:measurements); self.marks = marks
        self.performance = measurements
    }
    @discardableResult public func execute(_ command: PhotoCommand,
        progress: (@Sendable (Int,Int) async -> Void)? = nil) async throws -> PhotoCommandResult {
        try Task.checkCancellation()
        switch command {
        case let .mark(ids, rating, flag, label):
            guard !ids.isEmpty, !ids.contains(where: { $0.isEmpty }),
                  rating != nil || flag != nil || label != nil else { throw PhotoCommandError.invalidParameters("请选择照片和要修改的标记") }
            if let rating, !(0...5).contains(rating) { throw PhotoCommandError.invalidParameters("评分必须为 0–5") }
            if let flag, !(-1...1).contains(flag) { throw PhotoCommandError.invalidParameters("旗标必须为 -1、0 或 1") }
            if let label, !(0...5).contains(label) { throw PhotoCommandError.invalidParameters("色标必须为 0–5") }
            try await repository.mark(ids:ids,rating:rating,flag:flag,label:label)
            return .completed
        case let .saveEdit(asset, grade, revision):
            guard revision >= 0 else { throw PhotoCommandError.invalidParameters("编辑修订号不能为负数") }
            try await edits.save(grade,asset:asset,revision:revision)
            return .completed
        case let .saveCopy(asset, grade):
            try grade.validate()
            return .copy(try await copies.saveCopy(of:asset,grade:grade))
        case let .export(request):
            return .exported(await exports.export(request,progress:progress))
        case let .exportMarks(assets, includeUnmarked):
            guard !assets.isEmpty else { throw PhotoCommandError.invalidParameters("请选择要写入标记的照片") }
            return .marksExported(await marks.export(assets,includeUnmarked:includeUnmarked,progress:progress))
        case .performance:
            return .performance(performance.summaries())
        case .commands:
            return .commands(PhotoCommandDescriptor.registry)
        case let .query(query, offset, limit):
            guard query.validDateRange else { throw PhotoCommandError.invalidParameters("拍摄日期必须为 YYYY-MM-DD，起始日期不能晚于结束日期") }
            guard offset >= 0, (1...1000).contains(limit), (0...5).contains(query.minimumRating),
                  query.flag.map({ (-1...1).contains($0) }) ?? true,
                  query.label.map({ (0...5).contains($0) }) ?? true else { throw PhotoCommandError.invalidParameters("查询参数超出允许范围") }
            return .page(try await repository.query(query,offset:offset,limit:limit))
        case let .inspect(id):
            guard !id.isEmpty else { throw PhotoCommandError.invalidParameters("照片 ID 不能为空") }
            return .asset(try await repository.asset(id:id))
        }
    }
}
