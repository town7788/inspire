import Foundation

/// 导入分类目标：本批新导入素材要挂到的文件夹与标签（均可空）。
public struct ImportCategory: Equatable, Sendable {
    public var folderIDs: [String]
    public var tags: [String]?

    public init(folderIDs: [String] = [], tags: [String]? = nil) {
        self.folderIDs = folderIDs
        self.tags = tags
    }

    public var isEmpty: Bool {
        folderIDs.isEmpty && (tags?.isEmpty ?? true)
    }
}

/// 一批导入的结果汇总：分类只作用于 `imported`，重复/失败不分类。
public struct ImportBatchReport: Equatable, Sendable {
    public var imported: [String]
    public var duplicates: [String]
    public var failed: [(path: String, reason: String)]
    public var warnings: [String]
    /// 本批实际应用的分类（S2.1）；未分类/无可导入项时为 nil。
    public var appliedCategory: ImportCategory?

    public init(
        imported: [String] = [],
        duplicates: [String] = [],
        failed: [(path: String, reason: String)] = [],
        warnings: [String] = [],
        appliedCategory: ImportCategory? = nil
    ) {
        self.imported = imported
        self.duplicates = duplicates
        self.failed = failed
        self.warnings = warnings
        self.appliedCategory = appliedCategory
    }

    public var totalCount: Int {
        imported.count + duplicates.count + failed.count
    }

    public var hasFailures: Bool { !failed.isEmpty }
}

extension ImportBatchReport {
    public static func == (lhs: ImportBatchReport, rhs: ImportBatchReport) -> Bool {
        lhs.imported == rhs.imported
            && lhs.duplicates == rhs.duplicates
            && lhs.failed.map { "\($0.path)|\($0.reason)" }
                == rhs.failed.map { "\($0.path)|\($0.reason)" }
            && lhs.warnings == rhs.warnings
            && lhs.appliedCategory == rhs.appliedCategory
    }
}

/// 导入编排：目录展开 / 单文件直导 → 汇总报告 → 对本批 `.imported`
/// 应用分类（undoable: false）。分类失败记入 warnings，不吞导入结果。
/// `@unchecked Sendable`：与 TaggingService 并发时写库段经 `writeGate` 互斥。
public struct ImportCoordinator: @unchecked Sendable {
    private let importer: Importer
    private let organize: OrganizeService
    private let writeGate: StoreWriteGate
    /// 库关闭令牌（M3 残余 m4）：源边界检查，取消后停止后续源、跳过分类。
    private let cancelToken: OperationCancelToken?

    public init(
        importer: Importer,
        organize: OrganizeService,
        writeGate: StoreWriteGate = .shared,
        cancelToken: OperationCancelToken? = nil
    ) {
        self.importer = importer
        self.organize = organize
        self.writeGate = writeGate
        self.cancelToken = cancelToken
    }

    /// 逐源导入并（可选）分类。目录走 `importFolder`，单文件走 `importFile`。
    /// `onProgress` 按 **item** 计数（M3.5 残余③，与迁移/导入管线统一）：
    /// total = 预扫描素材数（目录递归常规文件、单文件/缺失源计 1），
    /// 每处理完一个素材回调一次（已处理数, 总数）。
    public func run(
        sources: [URL], category: ImportCategory?,
        onProgress: ((Int, Int) -> Void)? = nil
    ) -> ImportBatchReport {
        var report = ImportBatchReport()
        guard !sources.isEmpty else { return report }
        let totalItems = Self.countItems(in: sources)
        var processed = 0
        onProgress?(0, totalItems)

        writeGate.withLock {
            for source in sources {
                if cancelToken?.isCancelled == true {
                    report.warnings.append(
                        "导入已取消（库关闭），剩余 \(max(0, totalItems - processed)) 个素材未处理")
                    break
                }
                var isDir: ObjCBool = false
                let exists = FileManager.default.fileExists(
                    atPath: source.path, isDirectory: &isDir)
                if exists, isDir.boolValue {
                    do {
                        let results = try importer.importFolder(
                            source, recursive: true,
                            onFileProcessed: {
                                processed += 1
                                onProgress?(processed, totalItems)
                            })
                        Self.accumulate(results, into: &report)
                    } catch {
                        report.failed.append((path: source.path, reason: "\(error)"))
                        processed += 1
                        onProgress?(processed, totalItems)
                    }
                } else if !exists {
                    report.failed.append((path: source.path, reason: "path not found"))
                    processed += 1
                    onProgress?(processed, totalItems)
                } else {
                    let result = importer.importFile(source)
                    Self.accumulate([result], into: &report)
                    processed += 1
                    onProgress?(processed, totalItems)
                }
            }

            if cancelToken?.isCancelled == true {
                if !report.imported.isEmpty, let category, !category.isEmpty {
                    report.warnings.append("导入已取消，分类未应用")
                }
            } else if let category, !category.isEmpty, !report.imported.isEmpty {
                // apply 内部写库前会再复查取消（TOCTOU：检查与写入之间库可能被关闭）。
                if apply(category, to: report.imported, into: &report) {
                    report.appliedCategory = category
                }
            }
        }
        return report
    }

    /// 进度 total 预扫描：与 `importFolder` 同枚举口径（常规文件 + skipsHiddenFiles）。
    static func countItems(in sources: [URL]) -> Int {
        let fm = FileManager.default
        var total = 0
        for source in sources {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: source.path, isDirectory: &isDir) else {
                total += 1  // 缺失源按 1 个素材位计（失败占位，n/total 对齐）
                continue
            }
            if isDir.boolValue {
                guard
                    let enumerator = fm.enumerator(
                        at: source, includingPropertiesForKeys: [.isRegularFileKey],
                        options: [.skipsHiddenFiles])
                else { continue }
                for case let url as URL in enumerator {
                    if (try? url.resourceValues(forKeys: [.isRegularFileKey]))?
                        .isRegularFile == true
                    {
                        total += 1
                    }
                }
            } else {
                total += 1
            }
        }
        return total
    }

    private static func accumulate(
        _ results: [ImportResult], into report: inout ImportBatchReport
    ) {
        for r in results {
            switch r.outcome {
            case .imported(let id):
                report.imported.append(id)
            case .skippedDuplicate(let id):
                report.duplicates.append(id)
            case .failed(let reason):
                report.failed.append((path: r.sourcePath, reason: reason))
            }
            report.warnings.append(contentsOf: r.warnings)
        }
    }

    /// 应用分类；返回是否完整应用。写库前最后一刻复查取消——
    /// 检查通过后、写入前取消的窗口（TOCTOU）在此收口，取消则不落库。
    private func apply(
        _ category: ImportCategory, to ids: [String], into report: inout ImportBatchReport
    ) -> Bool {
        if cancelToken?.isCancelled == true {
            report.warnings.append("导入已取消，分类未应用")
            return false
        }
        if !category.folderIDs.isEmpty {
            do {
                try organize.addToFolders(
                    ids: ids, folderIDs: category.folderIDs, undoable: false)
            } catch {
                report.warnings.append("分类文件夹失败: \(error)")
            }
        }
        if let tags = category.tags, !tags.isEmpty {
            do {
                try organize.addTags(tags, to: ids, undoable: false)
            } catch {
                report.warnings.append("分类标签失败: \(error)")
            }
        }
        return true
    }
}
