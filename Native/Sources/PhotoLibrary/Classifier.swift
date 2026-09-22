import Foundation
import Vision
import CoreGraphics

/// Content categories from the system's own vision model. Everything runs on the
/// device, which is what lets a sandboxed photo browser classify a library at
/// all, and it runs on the 512 px preview the grid already caches — the same
/// bargain the histogram makes, so classifying costs no extra decoding.
public actor PhotoClassifier {
    /// A fixed, small set of categories rather than Vision's ~1300 identifiers:
    /// the identifiers are an English vocabulary that changes between OS releases
    /// and reads like debug output. Keywords are matched against whole tokens of
    /// an identifier, so a vocabulary change moves a photo between categories
    /// instead of losing it entirely.
    public struct Category: Sendable {
        public let name: String
        public let keywords: [String]
    }
    public static let categories: [Category] = [
        Category(name:"人像",keywords:["person","people","portrait","face","selfie","crowd","baby","child","man","woman"]),
        // No bare "sky": `skyscraper` and `skyline` are cities, and a 3-letter
        // keyword only ever matches a whole token, never a prefix.
        Category(name:"风光",keywords:["landscape","mountain","beach","coast","sea","ocean","lake","river","forest","field",
                                     "meadow","desert","cloud","sunset","sunrise","valley","waterfall","snow","nature","scenery"]),
        Category(name:"城市",keywords:["city","street","urban","skyline","skyscraper","building","architecture","bridge","road","traffic","downtown"]),
        Category(name:"动物",keywords:["animal","dog","cat","bird","horse","fish","insect","butterfly","pet","wildlife"]),
        Category(name:"植物",keywords:["flower","plant","leaf","garden","blossom","petal","tree","bouquet"]),
        Category(name:"食物",keywords:["food","meal","fruit","vegetable","dessert","cake","drink","beverage","coffee","cuisine"]),
        Category(name:"室内",keywords:["indoor","room","interior","furniture","kitchen","bedroom","office"]),
        Category(name:"夜景",keywords:["night","fireworks","moon","neon"]),
        Category(name:"文档",keywords:["document","screenshot","paper","book","newspaper","whiteboard","receipt","handwriting"]),
    ]

    public init() {}

    /// The mapping itself, kept free of Vision so it can be tested on identifiers
    /// alone. A detected face means 人像 whatever the classifier said: a portrait
    /// shot against a hillside classifies as landscape far more often than not.
    public static func categories(identifiers: [String],hasFace: Bool) -> Set<String> {
        var matched: Set<String> = hasFace ? ["人像"] : []
        // Whole tokens, not raw substrings: `skyscraper` contains "sky" and
        // `street` contains "tree", which filed every high-rise under 风光 and
        // every street under 植物. A keyword also matches a token it begins, so
        // `cityscape` still reaches 城市 — but only from four letters up, or
        // "man" would claim `germany`.
        let tokens = Set(identifiers.flatMap { identifier in
            identifier.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init)
        })
        for category in categories {
            let hit = category.keywords.contains { keyword in
                tokens.contains(keyword) || (keyword.count >= 4 && tokens.contains { $0.hasPrefix(keyword) })
            }
            if hit { matched.insert(category.name) }
        }
        return matched
    }

    /// An unclassifiable photo gets no category rather than a junk one: an "other"
    /// bucket that fills up with everything the model was unsure about tells the
    /// user nothing and makes the counts a lie.
    public func categories(for image: CGImage) throws -> Set<String> {
        let handler = VNImageRequestHandler(cgImage: image,options: [:])
        let classify = VNClassifyImageRequest()
        let faces = VNDetectFaceRectanglesRequest()
        try handler.perform([classify,faces])
        // Vision's own precision/recall filter, not a raw confidence threshold:
        // confidences are not comparable between identifiers.
        let identifiers = (classify.results ?? [])
            .filter { $0.hasMinimumPrecision(0.6,forRecall: 0.1) }
            .map(\.identifier)
        return Self.categories(identifiers: identifiers,hasFace: !(faces.results ?? []).isEmpty)
    }
}
