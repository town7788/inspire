import Foundation

@testable import InspireCore

/// 合成素材库生成器：N × (metadata.json + inspire.json + 小原件文件) + 文件夹/标签分布，
/// 供性能基准与人工验收（S2.6）。
enum FixtureGenerator {
    /// 生成 `count` 个素材与 `folders` 个文件夹；返回全部素材 ID（顺序稳定）。
    @discardableResult
    static func generate(
        count: Int, in store: LibraryStore, folders: Int = 10
    ) throws -> [String] {
        let fm = FileManager.default
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]

        var folderIDs: [String] = []
        if folders > 0 {
            var entries: [JSONValue] = []
            for i in 0..<folders {
                let fid = String(format: "FIXFOLDER%04d", i)
                folderIDs.append(fid)
                entries.append(
                    FolderRecord(id: fid, name: "文件夹\(i)", children: []).toJSONValue())
            }
            var lib = try store.readLibraryMetadata()
            lib.folders = .array(entries)
            try store.writeLibraryMetadata(lib)
        }

        var ids: [String] = []
        ids.reserveCapacity(count)
        for i in 0..<count {
            let id = String(format: "FIX%010d", i)
            ids.append(id)
            let dir = store.itemDirURL(id: id)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)

            let ext = ["png", "jpg", "pdf"][i % 3]
            let folderRefs: [String] =
                folders > 0 && i % 7 == 0 ? [folderIDs[i % folders]] : []
            let meta = ItemMetadata(
                id: id,
                name: "元素\(i)",
                size: Int64(1000 + (i % 9000)),
                btime: 1_700_000_000_000 + Int64(i) * 1000,
                mtime: 1_700_000_000_000 + Int64(i) * 2000,
                ext: ext,
                tags: i % 5 == 0 ? ["tag\(i % 10)"] : [],
                folders: folderRefs,
                height: 100 + i % 400,
                width: 800 + i % 1200,
                star: i % 4 == 0 ? Int(i % 6) : nil)
            let inspire = InspireMeta(
                sha256: String(format: "%064x", i),
                palette10: [NamedColor(hex: "#FF0000", pct: 100, name: "红")])

            try encoder.encode(meta).write(
                to: dir.appendingPathComponent("metadata.json"), options: .atomic)
            try encoder.encode(inspire).write(
                to: dir.appendingPathComponent("inspire.json"), options: .atomic)
            try Data("fixture".utf8).write(
                to: dir.appendingPathComponent("asset_\(i).\(ext)"))
        }
        return ids
    }
}
