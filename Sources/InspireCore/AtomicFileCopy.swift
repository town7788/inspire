import Foundation

/// 覆盖式复制（导出原件用）：先把源拷到目标同目录的临时名，再原子替换目标。
/// 「先删目标再拷」在拷贝失败时会把用户已有文件一起搭进去（UI-P0 M2）。
public enum AtomicFileCopy {
    /// 用 `source` 覆盖 `dest`；目标已存在时走原子替换，不存在时直接移动临时件。
    /// 失败时目标保持原样（临时件就地清理），错误向上抛给调用方。
    @discardableResult
    public static func replacing(_ dest: URL, with source: URL) throws -> URL {
        let fm = FileManager.default
        // 临时件必须与目标同目录：跨卷时 replaceItemAt 会退化成拷+删，失去原子性。
        let staged = dest.deletingLastPathComponent().appendingPathComponent(
            ".inspire-copy-\(UUID().uuidString)-\(dest.lastPathComponent)")
        try fm.copyItem(at: source, to: staged)
        do {
            if fm.fileExists(atPath: dest.path) {
                return try fm.replaceItemAt(dest, withItemAt: staged) ?? dest
            }
            try fm.moveItem(at: staged, to: dest)
            return dest
        } catch {
            removeStaged(staged)
            throw error
        }
    }

    /// 清理失败只留下一个隐藏临时件，不影响用户可见结果：记日志，不覆盖原错误。
    private static func removeStaged(_ url: URL) {
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            NSLog("atomic copy staged file cleanup failed: \(error)")
        }
    }
}
