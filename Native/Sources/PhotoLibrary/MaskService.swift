import CoreImage
import Foundation
import ImageIO
import Vision
import UniformTypeIdentifiers

/// Segmentation stays off the UI actor; masks are captured once, not regenerated on export.
public actor PhotoMaskService {
    public enum Kind: Sendable, CaseIterable {
        case subject, background, people, animals, birds, buildings, cars
        public var title: String {
            switch self {
            case .subject: "主体"
            case .background: "背景"
            case .people: "人物"
            case .animals: "动物"
            case .birds: "鸟"
            case .buildings: "建筑"
            case .cars: "汽车"
            }
        }
        var isCategory: Bool { self == .animals || self == .birds || self == .buildings || self == .cars }
        public var hasCombinedLayer: Bool { self == .people || isCategory }
    }
    public struct Selection: Sendable {
        public let name: String
        public let png: Data
    }
    private let context = CIContext(options:[.workingColorSpace:NSNull(),.outputColorSpace:NSNull(),.cacheIntermediates:false])
    public init() {}

    public func selections(for image: CGImage, kind: Kind) throws -> [Selection] {
        try Task.checkCancellation()
        let handler = VNImageRequestHandler(cgImage:image,options:[:])
        let observation: VNInstanceMaskObservation?
        if kind == .people {
            let request = VNGeneratePersonInstanceMaskRequest()
            try handler.perform([request]); observation = request.results?.first
        } else {
            let request = VNGenerateForegroundInstanceMaskRequest()
            try handler.perform([request]); observation = request.results?.first
        }
        try Task.checkCancellation()
        guard let observation, !observation.allInstances.isEmpty else {
            throw NSError(domain:"Pixora.Mask",code:1,userInfo:[NSLocalizedDescriptionKey:"没有识别到\(kind.title)，请使用智能画笔或手动选区。"])
        }
        var instances = observation.allInstances
        if kind.isCategory {
            instances = []
            for instance in observation.allInstances {
                try Task.checkCancellation()
                // Classify only this isolated, tightly cropped instance, not the whole scene.
                let buffer = try observation.generateMaskedImage(ofInstances:IndexSet(integer:instance),from:handler,croppedToInstancesExtent:true)
                let isolated = CIImage(cvPixelBuffer:buffer)
                let background = CIImage(color:CIColor(red:0.5,green:0.5,blue:0.5)).cropped(to:isolated.extent)
                guard let crop = context.createCGImage(isolated.composited(over:background),from:isolated.extent) else { continue }
                let classifier = VNClassifyImageRequest()
                try VNImageRequestHandler(cgImage:crop,options:[:]).perform([classifier])
                if Self.matches(kind,classifications:(classifier.results ?? []).map { ($0.identifier,$0.confidence) }) {
                    instances.insert(instance)
                }
            }
            guard !instances.isEmpty else {
                throw NSError(domain:"Pixora.Mask",code:4,userInfo:[NSLocalizedDescriptionKey:"没有识别到\(kind.title)，请使用智能画笔或手动选区补选。"])
            }
        }
        let groups = Self.instanceGroups(for:kind,instances:instances)
        return try groups.map { group in
            try Task.checkCancellation()
            let buffer = try observation.generateScaledMaskForImage(forInstances:group.instances,from:handler)
            let mask = CIImage(cvPixelBuffer:buffer,options:[.colorSpace:NSNull()])
            let data = try encodeMask(mask)
            return Selection(name:group.name,png:data)
        }
    }
    struct InstanceGroup {
        let name: String
        let instances: IndexSet
    }
    /// One combined layer and one layer per detected person, from the same observation.
    static func instanceGroups(for kind: Kind,instances: IndexSet) -> [InstanceGroup] {
        guard !instances.isEmpty else { return [] }
        guard kind.hasCombinedLayer else {
            return [InstanceGroup(name:kind.title,instances:instances)]
        }
        return [InstanceGroup(name:"全体\(kind.title)",instances:instances)] + instances.enumerated().map { index,instance in
            InstanceGroup(name:"\(kind.title) \(index + 1)",instances:IndexSet(integer:instance))
        }
    }
    /// Exact taxonomy labels avoid false substring matches such as birdhouse or car_seat.
    static func matches(_ kind: Kind,classifications: [(String,Float)]) -> Bool {
        let labels: Set<String>
        let exclusions: Set<String>
        switch kind {
        case .animals:
            labels = ["animal","bird","cat","adult_cat","dog","bobcat","bulldog","sheepdog","prairie_dog","hummingbird","caterpillar","scarab"]
            exclusions = ["stuffed_animals","vehicle_toy"]
        case .birds:
            labels = ["bird","hummingbird"]
            exclusions = ["birdhouse","stuffed_animals"]
        case .buildings:
            labels = ["building"]
            exclusions = []
        case .cars:
            labels = ["car","sportscar","police_car","formula_one_car","nascar"]
            exclusions = ["vehicle_toy","car_seat","streetcar","shopping_cart"]
        default: return false
        }
        let score = classifications.filter { labels.contains($0.0) }.map(\.1).max() ?? 0
        let excluded = classifications.filter { exclusions.contains($0.0) }.map(\.1).max() ?? 0
        return score >= 0.25 && score > excluded
    }
    /// Mask coverage is scalar data: never apply a display colour-space transfer.
    func encodeMask(_ mask: CIImage) throws -> Data {
        guard let cg = context.createCGImage(mask,from:mask.extent,format:.L8,colorSpace:CGColorSpaceCreateDeviceGray()) else {
            throw NSError(domain:"Pixora.Mask",code:2,userInfo:[NSLocalizedDescriptionKey:"无法生成蒙版。"])
        }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data,UTType.png.identifier as CFString,1,nil) else {
            throw NSError(domain:"Pixora.Mask",code:3,userInfo:[NSLocalizedDescriptionKey:"无法保存蒙版。"])
        }
        CGImageDestinationAddImage(destination,cg,nil)
        guard CGImageDestinationFinalize(destination) else {
            throw NSError(domain:"Pixora.Mask",code:3,userInfo:[NSLocalizedDescriptionKey:"无法保存蒙版。"])
        }
        return data as Data
    }

}
