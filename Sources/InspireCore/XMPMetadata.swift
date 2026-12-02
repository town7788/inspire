import Foundation

public enum XMPError: Error, Equatable, CustomStringConvertible {
    case invalidXML(String)
    case missingFile(String)
    case hierarchyCycle(String)

    public var description: String {
        switch self {
        case .invalidXML(let what): "XMP 不是合法 XML: \(what)"
        case .missingFile(let path): "XMP 文件不存在: \(path)"
        case .hierarchyCycle(let tag): "标签层级存在环，无法生成层级路径: \(tag)"
        }
    }
}

/// XMP sidecar 生成与解析（`<原名>.xmp`）。
/// 只读写 dc:subject / lr:hierarchicalSubject / xmp:Rating / dc:description 四个字段，
/// 其余字段一律忽略——sidecar 可能被 Lightroom 等其他工具改写，越权读写会破坏互操作。
public enum XMPMetadata {
    public struct Parsed: Equatable, Sendable {
        public var tags: [String]
        public var hierarchicalTags: [String]
        public var rating: Int?
        public var annotation: String?

        public init(
            tags: [String] = [], hierarchicalTags: [String] = [], rating: Int? = nil,
            annotation: String? = nil
        ) {
            self.tags = tags
            self.hierarchicalTags = hierarchicalTags
            self.rating = rating
            self.annotation = annotation
        }
    }

    static let dcNamespace = "http://purl.org/dc/elements/1.1/"
    static let xmpNamespace = "http://ns.adobe.com/xap/1.0/"
    static let lrNamespace = "http://ns.adobe.com/lightroom/1.0/"
    static let rdfNamespace = "http://www.w3.org/1999/02/22-rdf-syntax-ns#"

    // MARK: - 导出

    /// 原子写 sidecar；空字段整段省略（Lightroom 对空 Bag 会显示为一条空标签）。
    /// `hierarchy` 为 `{ 子标签: 父标签 }`，只有出现在 `meta.tags` 里的标签才生成层级路径。
    public static func export(
        meta: ItemMetadata, hierarchy: [String: String], to url: URL
    ) throws {
        let xml = try buildXML(meta: meta, hierarchy: hierarchy)
        try Data(xml.utf8).write(to: url, options: .atomic)
    }

    static func buildXML(meta: ItemMetadata, hierarchy: [String: String]) throws -> String {
        let tags = Array(Set(meta.tags.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }))
            .sorted()
        let paths = try hierarchicalPaths(tags: tags, hierarchy: hierarchy)
        let annotation = meta.annotation.trimmingCharacters(in: .whitespacesAndNewlines)

        var lines: [String] = []
        lines.append("<?xpacket begin=\"\u{FEFF}\" id=\"W5M0MpCehiHzreSzNTczkc9d\"?>")
        let toolkit = "Inspire \(InspireCoreInfo.version)"
        lines.append("<x:xmpmeta xmlns:x=\"adobe:ns:meta/\" x:xmptk=\"\(toolkit)\">")
        lines.append("  <rdf:RDF xmlns:rdf=\"\(rdfNamespace)\">")
        lines.append("    <rdf:Description rdf:about=\"\"")
        lines.append("      xmlns:dc=\"\(dcNamespace)\"")
        lines.append("      xmlns:xmp=\"\(xmpNamespace)\"")
        lines.append("      xmlns:lr=\"\(lrNamespace)\">")
        if !tags.isEmpty {
            lines.append(contentsOf: bag(localName: "dc:subject", values: tags, indent: "      "))
        }
        if !paths.isEmpty {
            lines.append(
                contentsOf: bag(
                    localName: "lr:hierarchicalSubject", values: paths, indent: "      "))
        }
        if let star = meta.star {
            // XMP 规范只允许 0–5；元数据里的 star 来自外部目录格式，可能越界。
            let clamped = min(max(star, 0), 5)
            lines.append("      <xmp:Rating>\(clamped)</xmp:Rating>")
        }
        if !annotation.isEmpty {
            lines.append("      <dc:description>")
            lines.append("        <rdf:Alt>")
            lines.append(
                "          <rdf:li xml:lang=\"x-default\">\(escape(annotation))"
                    + "</rdf:li>")
            lines.append("        </rdf:Alt>")
            lines.append("      </dc:description>")
        }
        lines.append("    </rdf:Description>")
        lines.append("  </rdf:RDF>")
        lines.append("</x:xmpmeta>")
        lines.append("<?xpacket end=\"w\"?>")
        return lines.joined(separator: "\n") + "\n"
    }

    private static func bag(localName: String, values: [String], indent: String) -> [String] {
        var lines = ["\(indent)<\(localName)>", "\(indent)  <rdf:Bag>"]
        for value in values {
            lines.append("\(indent)    <rdf:li>\(escape(value))</rdf:li>")
        }
        lines.append("\(indent)  </rdf:Bag>")
        lines.append("\(indent)</\(localName)>")
        return lines
    }

    /// 层级路径按 Lightroom 约定「父|子|孙」自上而下拼接，无父标签的标签不进层级字段。
    static func hierarchicalPaths(
        tags: [String], hierarchy: [String: String]
    ) throws -> [String] {
        var paths: [String] = []
        for tag in tags {
            guard hierarchy[tag] != nil else { continue }
            var chain = [tag]
            var visited: Set<String> = [tag]
            var current = tag
            while let parent = hierarchy[current], !parent.isEmpty {
                guard visited.insert(parent).inserted else {
                    throw XMPError.hierarchyCycle(tag)
                }
                chain.append(parent)
                current = parent
            }
            paths.append(chain.reversed().joined(separator: "|"))
        }
        return paths.sorted()
    }

    static func escape(_ text: String) -> String {
        var escaped = text.replacingOccurrences(of: "&", with: "&amp;")
        escaped = escaped.replacingOccurrences(of: "<", with: "&lt;")
        escaped = escaped.replacingOccurrences(of: ">", with: "&gt;")
        return escaped
    }

    // MARK: - 解析

    public static func parse(at url: URL) throws -> Parsed {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw XMPError.missingFile(url.path)
        }
        return try parse(data: try Data(contentsOf: url))
    }

    static func parse(data: Data) throws -> Parsed {
        let document: XMLDocument
        do {
            document = try XMLDocument(data: data, options: [.nodeLoadExternalEntitiesNever])
        } catch {
            throw XMPError.invalidXML(String(describing: error))
        }
        guard let root = document.rootElement() else {
            throw XMPError.invalidXML("缺少根元素")
        }

        var parsed = Parsed()
        parsed.tags = valueList(in: root, localName: "subject", namespace: dcNamespace)
        parsed.hierarchicalTags = valueList(
            in: root, localName: "hierarchicalSubject", namespace: lrNamespace)
        parsed.rating = rating(in: root)
        parsed.annotation = altText(in: root, localName: "description", namespace: dcNamespace)
        return parsed
    }

    private static func matches(_ element: XMLElement, _ localName: String, _ namespace: String)
        -> Bool
    {
        element.localName == localName && element.uri == namespace
    }

    private static func collectElements(
        in node: XMLNode, localName: String, namespace: String, into result: inout [XMLElement]
    ) {
        if let element = node as? XMLElement, matches(element, localName, namespace) {
            result.append(element)
        }
        for child in node.children ?? [] {
            collectElements(
                in: child, localName: localName, namespace: namespace, into: &result)
        }
    }

    private static func firstElement(
        in root: XMLNode, localName: String, namespace: String
    ) -> XMLElement? {
        var found: [XMLElement] = []
        collectElements(in: root, localName: localName, namespace: namespace, into: &found)
        return found.first
    }

    private static func listItems(in root: XMLNode) -> [XMLElement] {
        var found: [XMLElement] = []
        collectElements(in: root, localName: "li", namespace: rdfNamespace, into: &found)
        return found
    }

    private static func valueList(
        in root: XMLNode, localName: String, namespace: String
    ) -> [String] {
        guard let element = firstElement(in: root, localName: localName, namespace: namespace)
        else { return [] }
        var values: [String] = []
        for item in listItems(in: element) {
            let text = normalized(item.stringValue)
            if !text.isEmpty && !values.contains(text) {
                values.append(text)
            }
        }
        return values
    }

    private static func altText(
        in root: XMLNode, localName: String, namespace: String
    ) -> String? {
        guard let element = firstElement(in: root, localName: localName, namespace: namespace)
        else { return nil }
        let items = listItems(in: element)
        // x-default 是 XMP 的权威语言项；退到首项，再退到纯文本写法。
        let preferred =
            items.first(where: { language(of: $0) == "x-default" }) ?? items.first
        if let preferred {
            let text = normalized(preferred.stringValue)
            return text.isEmpty ? nil : text
        }
        let text = normalized(element.stringValue)
        return text.isEmpty ? nil : text
    }

    private static func language(of element: XMLElement) -> String? {
        let attribute = element.attribute(forName: "xml:lang")
            ?? element.attributes?.first(where: { $0.localName == "lang" })
        return attribute?.stringValue
    }

    private static func rating(in root: XMLNode) -> Int? {
        if let element = firstElement(in: root, localName: "Rating", namespace: xmpNamespace),
            let value = clampedRating(normalized(element.stringValue))
        {
            return value
        }
        // 简写形式 `xmp:Rating="5"` 写成属性，Bridge/XMP SDK 都会产出这种包。
        if let root = root as? XMLElement,
            let attribute = collectAttributes(
                in: root, localName: "Rating", namespace: xmpNamespace
            ).first,
            let value = clampedRating(normalized(attribute.stringValue))
        {
            return value
        }
        return nil
    }

    private static func collectAttributes(
        in node: XMLNode, localName: String, namespace: String
    ) -> [XMLNode] {
        var found: [XMLNode] = []
        if let element = node as? XMLElement {
            for attribute in element.attributes ?? []
            where attribute.localName == localName && attribute.uri == namespace {
                found.append(attribute)
            }
        }
        for child in node.children ?? [] {
            found.append(
                contentsOf: collectAttributes(
                    in: child, localName: localName, namespace: namespace))
        }
        return found
    }

    private static func clampedRating(_ text: String) -> Int? {
        guard let value = Int(text) else { return nil }
        return min(max(value, 0), 5)
    }

    private static func normalized(_ text: String?) -> String {
        (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

public struct MergeConflict: Equatable, Sendable {
    public enum Field: String, Sendable {
        case rating
        case annotation
    }

    public var field: Field
    public var existing: String
    public var incoming: String

    public init(field: Field, existing: String, incoming: String) {
        self.field = field
        self.existing = existing
        self.incoming = incoming
    }
}

public struct MergeResult: Equatable, Sendable {
    public var metadata: ItemMetadata
    public var addedTags: [String]
    public var conflicts: [MergeConflict]
    public var isChanged: Bool

    public init(
        metadata: ItemMetadata, addedTags: [String], conflicts: [MergeConflict],
        isChanged: Bool
    ) {
        self.metadata = metadata
        self.addedTags = addedTags
        self.conflicts = conflicts
        self.isChanged = isChanged
    }
}

/// sidecar → 素材的合并：标签取并集，星级/备注只在目标为空时填入，冲突只计数不覆盖。
public enum XMPMerge {
    public static func merge(parsed: XMPMetadata.Parsed, into meta: ItemMetadata) -> MergeResult {
        var merged = meta
        var addedTags: [String] = []
        for tag in parsed.tags where !tag.isEmpty {
            guard !merged.tags.contains(tag) else { continue }
            merged.tags.append(tag)
            addedTags.append(tag)
        }

        var conflicts: [MergeConflict] = []
        if let incoming = parsed.rating {
            if let existing = merged.star {
                if existing != incoming {
                    conflicts.append(
                        MergeConflict(
                            field: .rating, existing: "\(existing)", incoming: "\(incoming)"))
                }
            } else {
                merged.star = incoming
            }
        }

        let incomingAnnotation = (parsed.annotation ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !incomingAnnotation.isEmpty {
            let existing = merged.annotation.trimmingCharacters(in: .whitespacesAndNewlines)
            if existing.isEmpty {
                merged.annotation = incomingAnnotation
            } else if existing != incomingAnnotation {
                conflicts.append(
                    MergeConflict(
                        field: .annotation, existing: existing, incoming: incomingAnnotation))
            }
        }

        return MergeResult(
            metadata: merged, addedTags: addedTags, conflicts: conflicts,
            isChanged: merged.tags != meta.tags || merged.star != meta.star
                || merged.annotation != meta.annotation)
    }
}
