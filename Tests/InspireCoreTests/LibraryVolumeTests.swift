import Foundation
import TestKit

@testable import InspireCore

/// T5 macOS 坑位（S2.2）：NTFS 系卷检测（statfs）与离线卷判定（headless）。
/// UI 提示（启动警告/打开错误弹窗）为人工验收点，此处只测检测函数。
final class LibraryVolumeTests {
    func testWindowsFileSystemNamesDetected() {
        expect(LibraryVolume.isWindowsFileSystem("ntfs"))
        expect(LibraryVolume.isWindowsFileSystem("NTFS"), "case-insensitive")
        expect(LibraryVolume.isWindowsFileSystem("exfat"))
        expect(LibraryVolume.isWindowsFileSystem("msdos"))
        expectFalse(LibraryVolume.isWindowsFileSystem("apfs"))
        expectFalse(LibraryVolume.isWindowsFileSystem("hfs"))
    }

    func testFileSystemTypeReturnsMountedTypeName() throws {
        // 临时目录所在卷必须可 stat；返回非空小写文件系统名。
        let type = try unwrap(LibraryVolume.fileSystemType(at: NSTemporaryDirectory()))
        expectFalse(type.isEmpty)
        expectEqual(type, type.lowercased())
    }

    func testVolumeOfflineOnlyWhenMountUnderVolumesMissing() {
        // 挂载点缺失（移动硬盘未接）→ 离线。
        expect(
            LibraryVolume.isVolumeOffline(
                path: "/Volumes/Backup/lib.library", exists: { _ in false }))
        // 挂载点在 → 不算离线（子路径缺失是普通 notADirectory）。
        expectFalse(
            LibraryVolume.isVolumeOffline(
                path: "/Volumes/Backup/lib.library", exists: { _ in true }))
        // 非 /Volumes 前缀不判离线。
        expectFalse(
            LibraryVolume.isVolumeOffline(path: "/tmp/lib", exists: { _ in false }))
        expectFalse(
            LibraryVolume.isVolumeOffline(
                path: "/Users/x/Volumes-like/lib", exists: { _ in false }))
    }

    func testVolumeOfflineErrorMessageIsExplicit() {
        let error = LibraryError.volumeOffline("/Volumes/Disk/lib.library")
        expect(error.description.contains("离线"), "names the offline state")
        expect(error.description.contains("连接"), "tells user to reconnect disk")
        expectNotEqual(error.description, LibraryError.notADirectory("x").description)
    }
}
