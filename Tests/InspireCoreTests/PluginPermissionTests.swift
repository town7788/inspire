import Foundation
import TestKit

import InspireCore

/// 插件权限门禁（spec v012 S2.1）：只认显式声明，大小写不敏感，未知串忽略。
final class PluginPermissionTests {
    func testDeclaredCapabilityIsGranted() {
        let permissions = ["library.read", "library.write", "clipboard", "notification"]
        expect(PluginPermission.isGranted(permissions, capability: .libraryRead))
        expect(PluginPermission.isGranted(permissions, capability: .libraryWrite))
        expect(PluginPermission.isGranted(permissions, capability: .clipboard))
        expect(PluginPermission.isGranted(permissions, capability: .notification))
    }

    func testUndeclaredCapabilityIsDenied() {
        let permissions = ["library.read"]
        expectFalse(PluginPermission.isGranted(permissions, capability: .libraryWrite))
        expectFalse(PluginPermission.isGranted(permissions, capability: .clipboard))
        expectFalse(PluginPermission.isGranted(permissions, capability: .notification))
    }

    // library.read 不隐含 library.write：写能力必须单独声明。
    func testLibraryWriteNotImpliedByRead() {
        expectFalse(PluginPermission.isGranted(["library.read"], capability: .libraryWrite))
        expectFalse(PluginPermission.isGranted(["library.write"], capability: .libraryRead))
    }

    func testComparisonIsCaseInsensitiveAndIgnoresUnknown() {
        let permissions = [" Library.Write ", "CLIPBOARD", "shell", "network", ""]
        expect(PluginPermission.isGranted(permissions, capability: .libraryWrite))
        expect(PluginPermission.isGranted(permissions, capability: .clipboard))
        expectFalse(PluginPermission.isGranted(permissions, capability: .libraryRead))
        expectFalse(PluginPermission.isGranted(permissions, capability: .notification))
    }

    func testEmptyPermissionListDeniesEveryCapability() {
        let capabilities: [PluginCapability] = [
            .libraryRead, .libraryWrite, .clipboard, .notification,
        ]
        for capability in capabilities {
            expectFalse(
                PluginPermission.isGranted([], capability: capability),
                "空权限表不应授予 \(capability.rawValue)")
        }
    }

    // notification 不与其他能力绑定：只声明读写库也必须被拒。
    func testNotificationRequiresOwnDeclaration() {
        expectFalse(
            PluginPermission.isGranted(
                ["library.read", "library.write", "clipboard"], capability: .notification))
        expect(PluginPermission.isGranted(["notification"], capability: .notification))
    }

    // rawValue 是 manifest 契约：改了就会让既有插件失权，故逐个锁定。
    func testRawValuesMatchManifestContract() {
        expectEqual(PluginCapability.libraryRead.rawValue, "library.read")
        expectEqual(PluginCapability.libraryWrite.rawValue, "library.write")
        expectEqual(PluginCapability.clipboard.rawValue, "clipboard")
        expectEqual(PluginCapability.notification.rawValue, "notification")
    }
}
