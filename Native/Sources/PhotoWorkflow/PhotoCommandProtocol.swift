import Foundation
import CoreFoundation
import PhotoLibrary

/// Versioned JSON-lines adapter over an existing session. No socket, process,
/// selection state or independent catalog is created by this adapter.
public actor PhotoCommandProtocol {
    private let service: PhotoCommandService
    private let allowsMutations: Bool
    public init(service: PhotoCommandService,allowsMutations: Bool = false) {
        self.service = service; self.allowsMutations = allowsMutations
    }
    private struct Failure: Error { let code: String; let message: String }
    public func handle(_ line: Data) async -> Data {
        var correlation: Any = NSNull()
        do {
            guard line.count <= 1024 * 1024 else { throw Failure(code:"invalid_request",message:"请求超过 1 MiB") }
            guard let object = (try? JSONSerialization.jsonObject(with:line)) as? [String:Any] else {
                throw Failure(code:"invalid_request",message:"请求必须为 JSON 对象，且不能包含未知字段")
            }
            if let id = object["id"] {
                guard id is String || id is NSNull else { throw Failure(code:"invalid_request",message:"请求 id 必须为字符串或 null") }
                correlation = id
            }
            guard Set(object.keys).isSubset(of:["version","id","command","params"]) else {
                throw Failure(code:"invalid_request",message:"请求包含未知字段")
            }
            guard let version = try? integer(object["version"],default:nil), version == 1,
                  let name = object["command"] as? String else { throw Failure(code:"invalid_request",message:"需要 version:1 和 command") }
            guard let id = PhotoCommand.ID(rawValue:name), let descriptor = PhotoCommandDescriptor.registry.first(where:{ $0.id == id }) else {
                throw Failure(code:"unknown_command",message:"未知命令")
            }
            guard descriptor.jsonSupported else { throw Failure(code:"unsupported_command",message:"此命令目前仅支持强类型工作流入口") }
            guard !descriptor.mutates || allowsMutations else { throw Failure(code:"read_only",message:"此会话仅允许查询") }
            let parameters: [String:Any]
            if let raw = object["params"] { guard let parsed = raw as? [String:Any] else { throw Failure(code:"invalid_params",message:"params 必须为对象") }; parameters = parsed }
            else { parameters = [:] }
            guard Set(parameters.keys).isSubset(of:Set(descriptor.parameters)),
                  descriptor.required.allSatisfy({ parameters[$0] != nil }) else {
                throw Failure(code:"invalid_params",message:"缺少必填参数或包含未知参数")
            }
            let result = try await execute(id,parameters)
            return response(["version":1,"id":correlation,"ok":true,"result":result])
        } catch let failure as Failure {
            return response(["version":1,"id":correlation,"ok":false,"error":["code":failure.code,"message":failure.message]])
        } catch let failure as PhotoCommandError {
            return response(["version":1,"id":correlation,"ok":false,"error":["code":"invalid_params","message":failure.localizedDescription]])
        } catch is CancellationError {
            return response(["version":1,"id":correlation,"ok":false,"error":["code":"cancelled","message":"操作已取消"]])
        } catch {
            return response(["version":1,"id":correlation,"ok":false,"error":["code":"execution_failed","message":error.localizedDescription]])
        }
    }
    private func execute(_ id: PhotoCommand.ID,_ p: [String:Any]) async throws -> Any {
        let command: PhotoCommand
        switch id {
        case .commands: command = .commands
        case .performance: command = .performance
        case .inspect: command = .inspect(id:try string(p["id"],default:nil))
        case .mark: command = .mark(ids:try ids(p["ids"]),rating:try optionalInteger(p["rating"]),
            flag:try optionalInteger(p["flag"]),label:try optionalInteger(p["label"]))
        case .query:
            var query = PhotoQuery()
            query.rootID = try optionalString(p["rootID"]); query.directory = try optionalString(p["directory"])
            query.tag = try optionalString(p["tag"]); query.search = try string(p["search"],default:"")
            query.camera = try string(p["camera"],default:""); query.lens = try string(p["lens"],default:"")
            query.captureDateFrom = try optionalString(p["captureDateFrom"]); query.captureDateThrough = try optionalString(p["captureDateThrough"])
            if let format = try optionalString(p["format"]) {
                guard let value = PhotoFormat(rawValue:format) else { throw Failure(code:"invalid_params",message:"未知图片 format") }
                query.format = value
            }
            query.minimumRating = try integer(p["minimumRating"],default:0)
            query.flag = try optionalInteger(p["flag"]); query.label = try optionalInteger(p["label"])
            guard let exposure = ExposureFilter(rawValue:try string(p["exposure"],default:"all")) else {
                throw Failure(code:"invalid_params",message:"未知曝光筛选条件")
            }
            query.exposure = exposure
            guard let scope = PhotoScope(rawValue:try string(p["scope"],default:"library")),
                  let sort = PhotoSort(rawValue:try string(p["sort"],default:"filename")),
                  let availability = PhotoAvailability(rawValue:try string(p["availability"],default:"all")) else {
                throw Failure(code:"invalid_params",message:"未知 scope、sort 或 availability")
            }
            query.scope = scope; query.sort = sort; query.availability = availability
            command = .query(query,offset:try integer(p["offset"],default:0),limit:try integer(p["limit"],default:300))
        case .exportMarks:
            let selected = try ids(p["ids"])
            var assets: [Asset] = []
            for id in selected.sorted() {
                guard case let .asset(asset) = try await service.execute(.inspect(id:id)) else { throw Failure(code:"execution_failed",message:"无法解析照片") }
                assets.append(asset)
            }
            command = .exportMarks(assets:assets,includeUnmarked:try boolean(p["includeUnmarked"],default:false))
        default: throw Failure(code:"unsupported_command",message:"此命令尚未提供 JSON 适配")
        }
        switch try await service.execute(command) {
        case .completed: return ["completed":true]
        case let .asset(asset): return try json(asset)
        case let .page(page): return try json(page)
        case let .commands(commands): return try json(commands)
        case let .performance(measurements): return try json(measurements)
        case let .marksExported(report): return ["written":report.written,"failures":report.failures,"cancelled":report.cancelled]
        default: throw Failure(code:"execution_failed",message:"命令返回不支持的结果")
        }
    }
    private func json<T: Encodable>(_ value: T) throws -> Any { try JSONSerialization.jsonObject(with:JSONEncoder().encode(value)) }
    private func response(_ value: [String:Any]) -> Data {
        // All response values come from validated JSON or Encodable models.
        (try? JSONSerialization.data(withJSONObject:value,options:.sortedKeys))
            ?? Data("{\"version\":1,\"ok\":false,\"error\":{\"code\":\"encoding_failed\"}}".utf8)
    }
    private func string(_ value: Any?,default fallback: String?) throws -> String {
        if value == nil, let fallback { return fallback }
        guard let value = value as? String else { throw Failure(code:"invalid_params",message:"参数必须为字符串") }
        return value
    }
    private func optionalString(_ value: Any?) throws -> String? { value == nil ? nil : try string(value,default:nil) }
    private func integer(_ value: Any?,default fallback: Int?) throws -> Int {
        if value == nil, let fallback { return fallback }
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              abs(number.doubleValue) <= 9_007_199_254_740_991, let result = Int(exactly:number.doubleValue) else {
            throw Failure(code:"invalid_params",message:"参数必须为可精确表示的整数")
        }
        return result
    }
    private func optionalInteger(_ value: Any?) throws -> Int? { value == nil ? nil : try integer(value,default:nil) }
    private func boolean(_ value: Any?,default fallback: Bool) throws -> Bool {
        guard let value else { return fallback }
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else {
            throw Failure(code:"invalid_params",message:"参数必须为布尔值")
        }
        return number.boolValue
    }
    private func ids(_ value: Any?) throws -> Set<String> {
        guard let values = value as? [String], (1...1000).contains(values.count),
              values.allSatisfy({ !$0.isEmpty }), Set(values).count == values.count else {
            throw Failure(code:"invalid_params",message:"ids 需要 1–1000 个不重复的照片 ID")
        }
        return Set(values)
    }
}
