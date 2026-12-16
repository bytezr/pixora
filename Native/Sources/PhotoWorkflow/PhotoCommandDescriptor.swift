import Foundation

/// Discoverable contracts for adapters; native-only commands remain visible.
public struct PhotoCommandDescriptor: Codable, Sendable {
    public let id: PhotoCommand.ID
    public let mutates: Bool
    public let jsonSupported: Bool
    public let parameters: [String]
    public let required: [String]
    public static let registry: [PhotoCommandDescriptor] = PhotoCommand.ID.allCases.map { id in
        switch id {
        case .mark: return .init(id:id,mutates:true,jsonSupported:true,parameters:["ids","rating","flag","label"],required:["ids"])
        case .query: return .init(id:id,mutates:false,jsonSupported:true,
            parameters:["rootID","directory","scope","tag","search","minimumRating","flag","label","sort","availability","exposure","camera","lens","format","captureDateFrom","captureDateThrough","offset","limit"],required:[])
        case .inspect: return .init(id:id,mutates:false,jsonSupported:true,parameters:["id"],required:["id"])
        case .commands, .performance: return .init(id:id,mutates:false,jsonSupported:true,parameters:[],required:[])
        case .exportMarks: return .init(id:id,mutates:true,jsonSupported:true,parameters:["ids","includeUnmarked"],required:["ids"])
        case .saveEdit: return .init(id:id,mutates:true,jsonSupported:false,parameters:["asset","grade","revision"],required:["asset","grade","revision"])
        case .saveCopy: return .init(id:id,mutates:true,jsonSupported:false,parameters:["asset","grade"],required:["asset","grade"])
        case .export: return .init(id:id,mutates:true,jsonSupported:false,parameters:["request"],required:["request"])
        }
    }
}
