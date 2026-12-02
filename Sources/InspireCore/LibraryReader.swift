import Foundation

/// 通用素材库目录（`metadata.json` + `images/<id>.info/`）只读解析器。
/// 只读不写——迁移/打开场景先走只读浏览，写路径由 LibraryStore 承担。
public struct LibraryReader {
    public struct Entry: Equatable, Sendable {
        public var meta: ItemMetadata
        /// 原文件绝对路径（info 目录内非元数据文件）。
        public var originalPath: String
    }

    public let rootURL: URL

    public init(rootURL: URL) {
        self.rootURL = rootURL
    }

    public var isValid: Bool {
        FileManager.default.fileExists(
            atPath: rootURL.appendingPathComponent("metadata.json").path)
    }

    public func readLibraryMetadata() throws -> LibraryMetadata {
        let data = try Data(contentsOf: rootURL.appendingPathComponent("metadata.json"))
        return try JSONDecoder().decode(LibraryMetadata.self, from: data)
    }

    public func listItems() throws -> [Entry] {
        let fm = FileManager.default
        let images = rootURL.appendingPathComponent("images", isDirectory: true)
        guard fm.fileExists(atPath: images.path) else { return [] }
        let names = try fm.contentsOfDirectory(atPath: images.path)
        var items: [Entry] = []
        for name in names.sorted() where name.hasSuffix(".info") {
            let dir = images.appendingPathComponent(name, isDirectory: true)
            let metaURL = dir.appendingPathComponent("metadata.json")
            guard let data = try? Data(contentsOf: metaURL),
                let meta = try? JSONDecoder().decode(ItemMetadata.self, from: data)
            else { continue }
            let inner = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
            let originalName = inner.first { !LibraryStore.isAuxiliaryFile($0) }
            let originalPath = originalName.map { dir.appendingPathComponent($0).path } ?? ""
            items.append(Entry(meta: meta, originalPath: originalPath))
        }
        return items
    }
}
