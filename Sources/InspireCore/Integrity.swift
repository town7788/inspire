import CryptoKit
import Foundation

public enum Integrity {
    /// 流式 SHA-256（大文件不整读进内存）。
    public static func sha256(ofFile url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 1024 * 1024) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    public static func sha256(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

public struct IntegrityReport: Equatable, Sendable {
    public struct Problem: Equatable, Sendable {
        public enum Kind: String, Sendable {
            case mismatch  // 哈希不符（文件被改坏）
            case missing   // 原件丢失
            case unreadable
        }

        public var id: String
        public var kind: Kind
        public var detail: String
    }

    public var checkedCount: Int
    public var problems: [Problem]

    public var isClean: Bool { problems.isEmpty }
}

/// 库级最近巡检记录（消 M2 残余 M15）：检查器「完整性」区展示的真实结果。
public struct IntegrityCheckRecord: Codable, Equatable, Sendable {
    public var checkedAt: Int64
    public var checkedCount: Int
    public var mismatchCount: Int
    public var missingCount: Int
    public var unreadableCount: Int
    public var isClean: Bool

    public var okCount: Int {
        max(0, checkedCount - mismatchCount - missingCount - unreadableCount)
    }

    public init(
        checkedAt: Int64 = 0, checkedCount: Int = 0, mismatchCount: Int = 0,
        missingCount: Int = 0, unreadableCount: Int = 0, isClean: Bool = true
    ) {
        self.checkedAt = checkedAt
        self.checkedCount = checkedCount
        self.mismatchCount = mismatchCount
        self.missingCount = missingCount
        self.unreadableCount = unreadableCount
        self.isClean = isClean
    }

    public init(report: IntegrityReport, checkedAt: Int64) {
        self.init(
            checkedAt: checkedAt,
            checkedCount: report.checkedCount,
            mismatchCount: report.problems.filter { $0.kind == .mismatch }.count,
            missingCount: report.problems.filter { $0.kind == .missing }.count,
            unreadableCount: report.problems.filter { $0.kind == .unreadable }.count,
            isClean: report.isClean)
    }
}

/// 巡检记录读写：落 `<library>/inspire/integrity_last.json`（派生数据，inspire 命名空间）。
public enum IntegrityCheckStore {
    public static func fileURL(in store: LibraryStore) -> URL {
        store.rootURL.appendingPathComponent("inspire/integrity_last.json")
    }

    public static func save(_ record: IntegrityCheckRecord, in store: LibraryStore) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let url = fileURL(in: store)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(record).write(to: url, options: .atomic)
    }

    /// 无记录/记录损坏返回 nil（损坏落日志，不把坏记录当「未巡检」以外的状态）。
    public static func load(from store: LibraryStore) -> IntegrityCheckRecord? {
        let url = fileURL(in: store)
        guard let data = try? Data(contentsOf: url) else { return nil }
        do {
            return try JSONDecoder().decode(IntegrityCheckRecord.self, from: data)
        } catch {
            NSLog("integrity: last-check record unreadable: \(error)")
            return nil
        }
    }
}

public enum IntegrityChecker {
    /// 全库巡检：重算原件哈希与 inspire.json 比对。
    /// 完成后把本次结果落到库内 `inspire/integrity_last.json`（消 M2 残余 M15：
    /// 检查器展示真实巡检结果，而非单素材 lastCheck 时间）。
    public static func check(store: LibraryStore) throws -> IntegrityReport {
        var problems: [IntegrityReport.Problem] = []
        var checked = 0
        for id in try store.listItemIDs() {
            checked += 1
            let meta = (try? store.readInspireMeta(id: id)).map { $0.sha256 }
            guard let expected = meta else {
                problems.append(
                    .init(id: id, kind: .unreadable, detail: "inspire.json missing/unreadable"))
                continue
            }
            let original: URL
            do {
                original = try store.originalFileURL(id: id)
            } catch {
                problems.append(.init(id: id, kind: .missing, detail: "\(error)"))
                continue
            }
            guard let actual = try? Integrity.sha256(ofFile: original) else {
                problems.append(.init(id: id, kind: .unreadable, detail: original.lastPathComponent))
                continue
            }
            if actual != expected {
                problems.append(
                    .init(id: id, kind: .mismatch, detail: "expected \(expected), got \(actual)"))
            } else {
                var ext = try store.readInspireMeta(id: id)
                ext.integrity.lastCheck = Date.nowMs
                try store.writeInspireMeta(ext, id: id)
            }
        }
        let report = IntegrityReport(checkedCount: checked, problems: problems)
        do {
            try IntegrityCheckStore.save(
                IntegrityCheckRecord(report: report, checkedAt: Date.nowMs), in: store)
        } catch {
            // 巡检结果本身有效：落盘失败只记日志，不吞报告。
            NSLog("integrity: save last-check record failed: \(error)")
        }
        return report
    }

    /// BagIt 风格哈希清单：`<sha256>␠␠<相对路径>`。
    public static func writeManifest(store: LibraryStore, to url: URL) throws -> Int {
        var lines: [String] = []
        for id in try store.listItemIDs() {
            guard let ext = try? store.readInspireMeta(id: id),
                let original = try? store.originalFileURL(id: id)
            else { continue }
            let rel = original.path.replacingOccurrences(of: store.rootURL.path + "/", with: "")
            lines.append("\(ext.sha256)  \(rel)")
        }
        let body = lines.joined(separator: "\n") + "\n"
        try body.write(to: url, atomically: true, encoding: .utf8)
        return lines.count
    }
}
