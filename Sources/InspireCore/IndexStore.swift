import Foundation
import SQLite3

/// 素材索引行的筛选投影（字段来自 items 表）。
public struct IndexedItem: Equatable, Sendable {
    public var id: String
    public var ext: String
    public var width: Int
    public var height: Int
    public var size: Int64
    public var btime: Int64
    public var mtime: Int64
    public var isDeleted: Bool
    public var star: Int?
}

/// 库索引缓存（`<library>/inspire/index.sqlite`）：可删可重建，不是事实源。
/// 全部 SQL 走 prepared statement 参数绑定（AGENTS.md 红线 2）。
/// `@unchecked Sendable`：写路径由 StoreWriteGate 串行化，读路径的 SQLite 句柄只在
/// 单一调用域内顺序使用（索引任务单线程逐张处理）。跨线程并发读写仍由调用方负责。
public final class IndexStore: @unchecked Sendable {
    private var db: OpaquePointer?

    public init(path: URL) throws {
        try FileManager.default.createDirectory(
            at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        if sqlite3_open(path.path, &db) != SQLITE_OK {
            throw LibraryError.corrupt("cannot open index at \(path.path)")
        }
        try exec("""
            CREATE TABLE IF NOT EXISTS items (
                id TEXT PRIMARY KEY,
                name TEXT NOT NULL,
                ext TEXT DEFAULT '',
                width INTEGER DEFAULT 0,
                height INTEGER DEFAULT 0,
                size INTEGER DEFAULT 0,
                btime INTEGER DEFAULT 0,
                mtime INTEGER DEFAULT 0,
                is_deleted INTEGER DEFAULT 0,
                sha256 TEXT DEFAULT '',
                name_pinyin TEXT DEFAULT '',
                palette TEXT DEFAULT '',
                star INTEGER
            );
            """)
        // M1 期建的库缺 star 列；索引可重建，但 schema 迁移比逼用户 rebuild 稳。
        if try !columnExists("star") {
            try exec("ALTER TABLE items ADD COLUMN star INTEGER")
        }
        try exec("""
            CREATE VIRTUAL TABLE IF NOT EXISTS items_fts USING fts5(
                id UNINDEXED, name, annotation, url, tokenize='unicode61'
            );
            """)
        try exec("""
            CREATE TABLE IF NOT EXISTS item_tags (
                item_id TEXT NOT NULL,
                tag TEXT NOT NULL,
                PRIMARY KEY (item_id, tag)
            );
            """)
        try exec(
            "CREATE INDEX IF NOT EXISTS idx_item_tags_tag ON item_tags(tag);")
        try exec("""
            CREATE TABLE IF NOT EXISTS item_folders (
                item_id TEXT NOT NULL,
                folder_id TEXT NOT NULL,
                PRIMARY KEY (item_id, folder_id)
            );
            """)
        try exec(
            "CREATE INDEX IF NOT EXISTS idx_item_folders_folder ON item_folders(folder_id);")
        // 视觉 embedding（S4.1）：派生缓存，vector 为 Float32 小端 BLOB。
        // exec 只执行单条语句，两条表必须分开建。
        try exec("""
            CREATE TABLE IF NOT EXISTS index_meta (
                key TEXT PRIMARY KEY,
                value TEXT NOT NULL
            );
            """)
        try exec("""
            CREATE TABLE IF NOT EXISTS embeddings (
                item_id TEXT PRIMARY KEY,
                dim INTEGER NOT NULL,
                vector BLOB NOT NULL
            );
            """)
    }

    deinit {
        close()
    }

    public func close() {
        if let db {
            sqlite3_close(db)
            self.db = nil
        }
    }

    // MARK: - 写

    public func upsert(meta: ItemMetadata, inspire: InspireMeta) throws {
        try exec("DELETE FROM items WHERE id = ?", [.text(meta.id)])
        try exec("DELETE FROM items_fts WHERE id = ?", [.text(meta.id)])
        try exec("DELETE FROM item_tags WHERE item_id = ?", [.text(meta.id)])
        try exec("DELETE FROM item_folders WHERE item_id = ?", [.text(meta.id)])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let paletteData = try encoder.encode(inspire.palette10)
        try exec(
            """
            INSERT INTO items (id, name, ext, width, height, size, btime, mtime,
                               is_deleted, sha256, name_pinyin, palette, star)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """,
            [
                .text(meta.id), .text(meta.name), .text(meta.ext),
                .int(Int64(meta.width)), .int(Int64(meta.height)), .int(meta.size),
                .int(meta.btime), .int(meta.mtime), .int(meta.isDeleted ? 1 : 0),
                .text(inspire.sha256), .text(Pinyin.indexText(meta.name)),
                .text(String(decoding: paletteData, as: UTF8.self)),
                meta.star.map { .int(Int64($0)) } ?? .null,
            ])
        try exec(
            "INSERT INTO items_fts (id, name, annotation, url) VALUES (?, ?, ?, ?)",
            [.text(meta.id), .text(meta.name), .text(meta.annotation), .text(meta.url)])
        for tag in meta.tags {
            try exec(
                "INSERT OR IGNORE INTO item_tags (item_id, tag) VALUES (?, ?)",
                [.text(meta.id), .text(tag)])
        }
        for folder in meta.folders {
            try exec(
                "INSERT OR IGNORE INTO item_folders (item_id, folder_id) VALUES (?, ?)",
                [.text(meta.id), .text(folder)])
        }
    }

    public func remove(id: String) throws {
        try exec("DELETE FROM items WHERE id = ?", [.text(id)])
        try exec("DELETE FROM items_fts WHERE id = ?", [.text(id)])
        try exec("DELETE FROM item_tags WHERE item_id = ?", [.text(id)])
        try exec("DELETE FROM item_folders WHERE item_id = ?", [.text(id)])
        // 向量无外键：素材删了行还留着会被相似查询当候选，故随删；rebuild 不清它，
        // 因为重算 embedding 是数百毫秒级的模型推理。
        try exec("DELETE FROM embeddings WHERE item_id = ?", [.text(id)])
    }

    /// 全量重建：扫库内 JSON 重写索引。
    public func rebuild(store: LibraryStore) throws {
        try exec("DELETE FROM items")
        try exec("DELETE FROM items_fts")
        try exec("DELETE FROM item_tags")
        try exec("DELETE FROM item_folders")
        for id in try store.listItemIDs() {
            guard let meta = try? store.readItemMetadata(id: id),
                let inspire = try? store.readInspireMeta(id: id)
            else { continue }
            try upsert(meta: meta, inspire: inspire)
        }
    }

    // MARK: - 标签 / 文件夹规范化表查询

    public enum TagMatchMode: Sendable {
        case all
        case any
    }

    /// 按标签筛素材 ID：`.all` = AND（同时含全部标签），`.any` = OR（含任一标签）。
    /// 空入参返回空集（调用方把空列表当作无标签条件处理）。
    public func idsByTags(_ tags: [String], mode: TagMatchMode = .all) throws -> Set<String> {
        guard let first = tags.first else { return [] }
        var result = try idsHavingTag(first)
        for tag in tags.dropFirst() {
            let next = try idsHavingTag(tag)
            switch mode {
            case .all: result.formIntersection(next)
            case .any: result.formUnion(next)
            }
        }
        return result
    }

    /// 按文件夹筛素材 ID（直接归属，多文件夹为并集；子树展开由整理层负责）。
    public func idsInFolders(_ folderIDs: [String]) throws -> Set<String> {
        var result: Set<String> = []
        for folderID in folderIDs {
            result.formUnion(try queryIDs(
                "SELECT item_id FROM item_folders WHERE folder_id = ?", [.text(folderID)]))
        }
        return result
    }

    private func idsHavingTag(_ tag: String) throws -> Set<String> {
        Set(
            try queryIDs(
                "SELECT item_id FROM item_tags WHERE tag = ?", [.text(tag)]))
    }

    // MARK: - 查

    /// 名称 FTS 查询（词/前缀，如 `莱州*`）。返回素材 ID。
    /// MATCH 表达式由调用方提供，语法错误按 badQuery 上报而非库损坏。
    public func searchFTS(_ query: String) throws -> [String] {
        try queryIDs(
            "SELECT id FROM items_fts WHERE items_fts MATCH ?",
            [.text(query)],
            onError: { LibraryError.badQuery("fts5: \($0)") })
    }

    /// 拼音（全拼或首字母）模糊命中。如 `cpsj` → 「产品设计」。
    public func searchPinyin(_ query: String) throws -> [String] {
        let normalized = Pinyin.normalize(query).full
        return try queryIDs(
            """
            SELECT id FROM items WHERE name_pinyin LIKE '%' || ? || '%' ESCAPE '\\'
                OR name_pinyin LIKE '%' || ? || '%' ESCAPE '\\'
            """,
            [.text(Self.escapeLike(normalized)), .text(Self.escapeLike(query.lowercased()))])
    }

    /// 名称子串模糊命中（CJK 短查询兜底）。
    public func searchNameLike(_ query: String) throws -> [String] {
        try queryIDs(
            "SELECT id FROM items WHERE name LIKE '%' || ? || '%' ESCAPE '\\'",
            [.text(Self.escapeLike(query))])
    }

    /// 注释子串命中（大小写不敏感：SQLite LIKE 默认对 ASCII 折叠，CJK 无大小写）。
    /// 走 items_fts 的注释缓存列做整列 LIKE 扫描：5 万行是 5 万次内存字符串比较，
    /// 不读盘、不碰 metadata.json；代价随行数线性增长但常数很小。
    public func idsWithAnnotation(containing needle: String) throws -> Set<String> {
        Set(
            try queryIDs(
                "SELECT id FROM items_fts WHERE annotation LIKE '%' || ? || '%' ESCAPE '\\'",
                [.text(Self.escapeLike(needle))]))
    }

    /// 链接子串命中；复杂度同 `idsWithAnnotation`。
    public func idsWithURL(containing needle: String) throws -> Set<String> {
        Set(
            try queryIDs(
                "SELECT id FROM items_fts WHERE url LIKE '%' || ? || '%' ESCAPE '\\'",
                [.text(Self.escapeLike(needle))]))
    }

    /// 素材的 palette JSON 列（`[NamedColor]` 编码）；无此行返回 nil。
    public func paletteJSON(id: String) throws -> String? {
        try queryIDs("SELECT palette FROM items WHERE id = ?", [.text(id)]).first
    }

    public func count() throws -> Int {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM items", -1, &stmt, nil) == SQLITE_OK
        else { return 0 }
        defer { sqlite3_finalize(stmt) }
        return sqlite3_step(stmt) == SQLITE_ROW ? Int(sqlite3_column_int(stmt, 0)) : 0
    }

    /// 全部索引行的筛选投影（供 SearchService 内存过滤，避免动态拼 SQL）。
    public func allItems() throws -> [IndexedItem] {
        var stmt: OpaquePointer?
        let sql = """
            SELECT id, ext, width, height, size, btime, mtime, is_deleted, star \
            FROM items
            """
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw LibraryError.corrupt("prepare failed: \(lastError())")
        }
        defer { sqlite3_finalize(stmt) }
        var out: [IndexedItem] = []
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW {
                let id = String(cString: sqlite3_column_text(stmt, 0))
                let ext = String(cString: sqlite3_column_text(stmt, 1))
                let star: Int? =
                    sqlite3_column_type(stmt, 8) == SQLITE_NULL
                    ? nil : Int(sqlite3_column_int64(stmt, 8))
                out.append(
                    IndexedItem(
                        id: id, ext: ext,
                        width: Int(sqlite3_column_int64(stmt, 2)),
                        height: Int(sqlite3_column_int64(stmt, 3)),
                        size: sqlite3_column_int64(stmt, 4),
                        btime: sqlite3_column_int64(stmt, 5),
                        mtime: sqlite3_column_int64(stmt, 6),
                        isDeleted: sqlite3_column_int(stmt, 7) != 0,
                        star: star))
            } else if rc == SQLITE_DONE {
                break
            } else {
                throw LibraryError.corrupt("step failed: \(lastError())")
            }
        }
        return out
    }

    /// 去重标签全集（排序，⌘K/筛选候选用）。
    public func allTags() throws -> [String] {
        try queryIDs("SELECT DISTINCT tag FROM item_tags ORDER BY tag")
    }

    /// 未软删素材 ID（查询层过滤回收站的统一口径）。
    public func activeIDs() throws -> Set<String> {
        Set(try queryIDs("SELECT id FROM items WHERE is_deleted = 0"))
    }

    /// 全部素材的 palette JSON 列（颜色筛选用，避免读盘）。
    public func palettes() throws -> [(id: String, json: String)] {
        var stmt: OpaquePointer?
        guard
            sqlite3_prepare_v2(db, "SELECT id, palette FROM items", -1, &stmt, nil) == SQLITE_OK,
            let stmt
        else {
            throw LibraryError.corrupt("prepare failed: \(lastError())")
        }
        defer { sqlite3_finalize(stmt) }
        var out: [(id: String, json: String)] = []
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW {
                let id = String(cString: sqlite3_column_text(stmt, 0))
                let json =
                    sqlite3_column_type(stmt, 1) == SQLITE_NULL
                    ? "" : String(cString: sqlite3_column_text(stmt, 1))
                out.append((id: id, json: json))
            } else if rc == SQLITE_DONE {
                break
            } else {
                throw LibraryError.corrupt("step failed: \(lastError())")
            }
        }
        return out
    }

    // MARK: - 视觉 embedding（S4.1，索引缓存；可 rebuild 但重算代价高）

    /// 写入/覆盖单条向量。空向量拒绝写入（相似度对它无意义，且会被当已索引）。
    public func upsertEmbedding(id: String, vector: [Float]) throws {
        guard !vector.isEmpty else {
            throw LibraryError.corrupt("empty embedding for \(id)")
        }
        try exec(
            """
            INSERT INTO embeddings (item_id, dim, vector) VALUES (?, ?, ?)
            ON CONFLICT(item_id) DO UPDATE SET dim = excluded.dim, vector = excluded.vector
            """,
            [.text(id), .int(Int64(vector.count)), .blob(Self.encodeVector(vector))])
    }

    /// 单条向量；无此行返回 nil（与「维度不符的旧模型向量」都算待补算）。
    public func embedding(id: String) throws -> [Float]? {
        let stmt = try prepare(
            "SELECT dim, vector FROM embeddings WHERE item_id = ?", [.text(id)])
        defer { sqlite3_finalize(stmt) }
        switch sqlite3_step(stmt) {
        case SQLITE_ROW:
            return try Self.decodeVector(statement: stmt, dimColumn: 0, blobColumn: 1)
        case SQLITE_DONE:
            return nil
        default:
            throw LibraryError.corrupt("step failed: \(lastError())")
        }
    }

    /// 全部向量（相似度打分在内存里做：5 万条 × 768 维约 150MB，够用且免拼 SQL）。
    public func allEmbeddings() throws -> [(id: String, dim: Int, vector: [Float])] {
        let stmt = try prepare("SELECT item_id, dim, vector FROM embeddings", [])
        defer { sqlite3_finalize(stmt) }
        var out: [(id: String, dim: Int, vector: [Float])] = []
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW {
                guard let c = sqlite3_column_text(stmt, 0) else {
                    throw LibraryError.corrupt("embeddings row without item_id")
                }
                let vector = try Self.decodeVector(
                    statement: stmt, dimColumn: 1, blobColumn: 2)
                out.append((id: String(cString: c), dim: vector.count, vector: vector))
            } else if rc == SQLITE_DONE {
                break
            } else {
                throw LibraryError.corrupt("step failed: \(lastError())")
            }
        }
        return out
    }

    /// 索引级元信息（键值）。目前只存「向量由哪个模型产出」的指纹，
    /// 用来在模型换代后判断旧向量是否需要重算。
    public func metaValue(forKey key: String) throws -> String? {
        let stmt = try prepare("SELECT value FROM index_meta WHERE key = ?", [.text(key)])
        defer { sqlite3_finalize(stmt) }
        switch sqlite3_step(stmt) {
        case SQLITE_ROW:
            guard let c = sqlite3_column_text(stmt, 0) else { return nil }
            return String(cString: c)
        case SQLITE_DONE:
            return nil
        default:
            throw LibraryError.corrupt("step failed: \(lastError())")
        }
    }

    public func setMetaValue(_ value: String, forKey key: String) throws {
        try exec(
            """
            INSERT INTO index_meta (key, value) VALUES (?, ?)
            ON CONFLICT(key) DO UPDATE SET value = excluded.value
            """, [.text(key), .text(value)])
    }

    public func deleteEmbedding(id: String) throws {
        try exec("DELETE FROM embeddings WHERE item_id = ?", [.text(id)])
    }

    /// 标签名包含子串的素材（大小写不敏感）。搜索要能按标签找图——
    /// FTS 只索引了名称/注释/链接，标签不在其中，这是「搜标签永远 0 结果」的根因。
    public func idsWithTag(containing needle: String) throws -> [String] {
        let trimmed = needle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let stmt = try prepare(
            "SELECT DISTINCT item_id FROM item_tags WHERE tag LIKE '%' || ? || '%'",
            [.text(trimmed)])
        defer { sqlite3_finalize(stmt) }
        var ids: [String] = []
        while true {
            switch sqlite3_step(stmt) {
            case SQLITE_ROW:
                if let c = sqlite3_column_text(stmt, 0) { ids.append(String(cString: c)) }
            case SQLITE_DONE:
                return ids
            default:
                throw LibraryError.corrupt("step failed: \(lastError())")
            }
        }
    }

    /// 已装向量的 id 集合与维度（id → dim）。
    public func embeddingDimensions() throws -> [String: Int] {
        let stmt = try prepare("SELECT item_id, dim FROM embeddings", [])
        defer { sqlite3_finalize(stmt) }
        var result: [String: Int] = [:]
        while true {
            switch sqlite3_step(stmt) {
            case SQLITE_ROW:
                guard let c = sqlite3_column_text(stmt, 0) else {
                    throw LibraryError.corrupt("embeddings row without item_id")
                }
                result[String(cString: c)] = Int(sqlite3_column_int(stmt, 1))
            case SQLITE_DONE:
                return result
            default:
                throw LibraryError.corrupt("step failed: \(lastError())")
            }
        }
    }

    /// 缺向量的候选 ID（保持入参顺序并去重）。存在性按行判断，
    /// 维度校验留给 `SemanticIndex`（模型换代后旧向量要重算而非当已索引）。
    public func missingEmbeddingIDs(candidateIDs: [String]) throws -> [String] {
        guard !candidateIDs.isEmpty else { return [] }
        let present = Set(try queryIDs("SELECT item_id FROM embeddings"))
        var seen = Set<String>()
        return candidateIDs.filter { !present.contains($0) && seen.insert($0).inserted }
    }

    /// Float32 小端 BLOB：按位拼装，避开内存对齐与端序假设。
    private static func encodeVector(_ vector: [Float]) -> Data {
        var data = Data(capacity: vector.count * MemoryLayout<Float>.size)
        for value in vector {
            var bits = value.bitPattern.littleEndian
            withUnsafeBytes(of: &bits) { raw in
                data.append(contentsOf: raw.bindMemory(to: UInt8.self))
            }
        }
        return data
    }

    /// BLOB → [Float]：dim 与字节数不自洽即视为索引损坏（rebuild 可重建）。
    private static func decodeVector(
        statement: OpaquePointer, dimColumn: Int32, blobColumn: Int32
    ) throws -> [Float] {
        let dim = Int(sqlite3_column_int64(statement, dimColumn))
        let byteCount = Int(sqlite3_column_bytes(statement, blobColumn))
        guard dim > 0, byteCount == dim * MemoryLayout<Float>.size,
            let base = sqlite3_column_blob(statement, blobColumn)
        else {
            throw LibraryError.corrupt("embedding blob \(byteCount)B vs dim \(dim)")
        }
        let raw = UnsafeRawBufferPointer(start: base, count: byteCount)
        var out = [Float](repeating: 0, count: dim)
        for i in 0..<dim {
            let bits =
                UInt32(raw[i * 4]) | UInt32(raw[i * 4 + 1]) << 8
                | UInt32(raw[i * 4 + 2]) << 16 | UInt32(raw[i * 4 + 3]) << 24
            out[i] = Float(bitPattern: bits)
        }
        return out
    }

    // MARK: - SQLite helpers

    private enum Bind {
        case text(String)
        case int(Int64)
        case blob(Data)
        case null
    }

    /// items 表是否已有某列（配合 ALTER 迁移，DDL 语句保持字面量）。
    private func columnExists(_ name: String) throws -> Bool {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "PRAGMA table_info(items)", -1, &stmt, nil) == SQLITE_OK,
            let stmt
        else {
            throw LibraryError.corrupt("pragma prepare failed: \(lastError())")
        }
        defer { sqlite3_finalize(stmt) }
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW {
                if let c = sqlite3_column_text(stmt, 1), String(cString: c) == name {
                    return true
                }
            } else if rc == SQLITE_DONE {
                return false
            } else {
                throw LibraryError.corrupt("pragma step failed: \(lastError())")
            }
        }
    }

    /// SQLITE_TRANSIENT：SQLite 复制绑定数据，语句执行后调用方的缓冲无需保活。
    private static let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    /// LIKE 模式转义（配合 SQL 中 `ESCAPE '\'`）：输入里的 %/_/\ 按字面匹配。
    private static func escapeLike(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
    }

    /// 执行无结果 SQL（可带绑定参数）。
    private func exec(_ sql: String, _ binds: [Bind] = []) throws {
        let stmt = try prepare(sql, binds)
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw LibraryError.corrupt("sqlite step failed: \(lastError())")
        }
    }

    /// 查询首列字符串集合。
    private func queryIDs(
        _ sql: String, _ binds: [Bind] = [],
        onError: (String) -> LibraryError = { .corrupt($0) }
    ) throws -> [String] {
        let stmt = try prepare(sql, binds, onError: onError)
        defer { sqlite3_finalize(stmt) }
        var ids: [String] = []
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW {
                if let c = sqlite3_column_text(stmt, 0) {
                    ids.append(String(cString: c))
                }
            } else if rc == SQLITE_DONE {
                break
            } else {
                throw onError(lastError())
            }
        }
        return ids
    }

    private func prepare(
        _ sql: String, _ binds: [Bind],
        onError: (String) -> LibraryError = { .corrupt($0) }
    ) throws -> OpaquePointer {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw onError("sqlite prepare failed: \(lastError())")
        }
        for (i, bind) in binds.enumerated() {
            let idx = Int32(i + 1)
            switch bind {
            case .text(let s):
                sqlite3_bind_text(stmt, idx, s, -1, Self.sqliteTransient)
            case .int(let v):
                sqlite3_bind_int64(stmt, idx, v)
            case .blob(let data):
                data.withUnsafeBytes { raw in
                    guard let base = raw.baseAddress else { return }
                    sqlite3_bind_blob(
                        stmt, idx, base, Int32(raw.count), Self.sqliteTransient)
                }
            case .null:
                sqlite3_bind_null(stmt, idx)
            }
        }
        return stmt
    }

    private func lastError() -> String {
        db.map { String(cString: sqlite3_errmsg($0)) } ?? "no db"
    }
}
