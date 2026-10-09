import Foundation

/// Namespace-aware, limited ownership: preserves foreign properties semantically.
/// XML serialization may change whitespace and quoting; pixel/develop data is untouched.
public enum XMPMarkMerge {
    private static let rdf = "http://www.w3.org/1999/02/22-rdf-syntax-ns#"
    private static let xmp = "http://ns.adobe.com/xap/1.0/"
    private static let pixora = "https://xpix.local/ns/1.0/"

    private static func namespace(_ node: XMLNode) -> String? {
        if let uri = node.uri, !uri.isEmpty { return uri }
        let prefix = node.prefix ?? ""
        // Unprefixed XML attributes never inherit the default namespace.
        if node.kind == .attribute && prefix.isEmpty { return nil }
        var current: XMLNode? = node.kind == .element ? node : node.parent
        while let element = current {
            if let binding = (element as? XMLElement)?.namespace(forPrefix:prefix) { return binding.stringValue }
            current = element.parent
        }
        return nil
    }
    private static func matches(_ node: XMLNode,_ uri: String,_ local: String) -> Bool {
        namespace(node) == uri && node.localName == local
    }
    private static func owned(_ node: XMLNode) -> Bool {
        matches(node,xmp,"Rating") || matches(node,xmp,"Label") || matches(node,pixora,"Flag")
    }
    private static func parse(_ data: Data) throws -> XMLDocument {
        guard data.count <= 2 * 1024 * 1024, let text = String(data:data,encoding:.utf8),
              !text.contains("<!DOCTYPE"), !text.contains("<!ENTITY") else {
            throw LibraryError.image("XMP 超出限制、编码不支持或包含 DTD，原文件已保留")
        }
        let bounds = Bounds()
        let parser = XMLParser(data:data); parser.delegate = bounds
        parser.shouldResolveExternalEntities = false
        guard parser.parse(), !bounds.exceeded else { throw LibraryError.image("XMP 格式损坏或结构过于复杂，原文件已保留") }
        return try XMLDocument(data:data,options:[.nodePreserveAll,.nodeLoadExternalEntitiesNever])
    }
    private final class Bounds: NSObject, XMLParserDelegate {
        var depth = 0, count = 0
        var exceeded = false
        func parser(_ parser: XMLParser,didStartElement elementName: String,namespaceURI: String?,qualifiedName qName: String?,attributes attributeDict: [String:String]) {
            depth += 1; count += 1
            if depth > 64 || count > 100_000 { exceeded = true; parser.abortParsing() }
        }
        func parser(_ parser: XMLParser,didEndElement elementName: String,namespaceURI: String?,qualifiedName qName: String?) { depth -= 1 }
    }
    public static func merge(_ existing: Data, marks asset: Asset) throws -> Data {
        let document = try parse(existing)
        var pending: [XMLNode] = document.children ?? []
        var roots: [XMLElement] = []
        while let node = pending.popLast() {
            if let element = node as? XMLElement, matches(element,rdf,"RDF") { roots.append(element) }
            pending.append(contentsOf:node.children ?? [])
        }
        guard roots.count == 1, let root = roots.first else { throw LibraryError.image("XMP 缺少唯一 RDF 数据节点，原文件已保留") }
        for description in (root.children ?? []).compactMap({ $0 as? XMLElement }) where matches(description,rdf,"Description") {
            // Other RDF subjects are not properties of this photograph.
            let about = description.attributes?.first { matches($0,rdf,"about") }?.stringValue ?? ""
            guard about.isEmpty else { continue }
            for attribute in description.attributes ?? [] where owned(attribute) { attribute.detach() }
            for child in description.children ?? [] where owned(child) { child.detach() }
            let hasProperties = !(description.attributes ?? []).filter { !matches($0,rdf,"about") }.isEmpty
                || (description.children ?? []).contains { $0.kind != .text || !($0.stringValue ?? "").trimmingCharacters(in:.whitespacesAndNewlines).isEmpty }
            if !hasProperties { description.detach() }
        }
        // A separate description declares its own prefixes, including rdf: an
        // existing document may bind those names to entirely different namespaces.
        let fresh = try parse(Data(PhotoMarkExport.document(for:asset).utf8))
        guard let freshRoot = fresh.rootElement()?.elements(forName:"rdf:RDF").first,
              let description = freshRoot.elements(forName:"rdf:Description").first?.copy() as? XMLElement else {
            throw LibraryError.image("无法生成 XMP 标记")
        }
        description.addNamespace(XMLNode.namespace(withName:"rdf",stringValue:rdf) as! XMLNode)
        root.addChild(description)
        let output = document.xmlData(options:.nodePreserveAll)
        _ = try parse(output)
        return output
    }
}
