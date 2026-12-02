import Foundation

/// 库卷探测（S2.2 macOS 坑位）：NTFS 等 Windows 系卷启动提示、离线卷打开明确报错。
public enum LibraryVolume {
    /// `statfs` 文件系统名（小写，如 "apfs"/"exfat"/"ntfs"/"msdos"）；不可 stat 返回 nil。
    public static func fileSystemType(at path: String) -> String? {
        var info = statfs()
        guard statfs(path, &info) == 0 else { return nil }
        return withUnsafeBytes(of: info.f_fstypename) { raw in
            guard let base = raw.bindMemory(to: CChar.self).baseAddress else { return nil }
            let name = String(cString: base).lowercased()
            return name.isEmpty ? nil : name
        }
    }

    /// Windows 系文件系统（NTFS/exFAT/MS-DOS）：库放这些卷上只提示不阻止（S2.2）。
    public static func isWindowsFileSystem(_ type: String) -> Bool {
        ["ntfs", "exfat", "msdos"].contains(type.lowercased())
    }

    /// 卷离线判定：路径在 `/Volumes/<卷>/…` 下且挂载点不存在（= 移动硬盘未接）。
    /// `exists` 可注入供 headless 测试。
    public static func isVolumeOffline(
        path: String, exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) -> Bool {
        let parts = URL(fileURLWithPath: path).pathComponents
        guard parts.count >= 3, parts[0] == "/", parts[1] == "Volumes" else { return false }
        return !exists("/Volumes/\(parts[2])")
    }
}
