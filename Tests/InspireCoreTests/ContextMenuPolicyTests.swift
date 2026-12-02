import Foundation
import TestKit

@testable import InspireCore

/// T1 右键菜单的可判定语义：空选不弹、视图决定动作集、回收站只有恢复/彻底删除。
final class ContextMenuPolicyTests {
    func testEmptySelectionYieldsNoActions() {
        expectEqual(ContextMenuPolicy.actions(for: .library, selectionCount: 0), [])
        expectEqual(ContextMenuPolicy.actions(for: .trash, selectionCount: 0), [])
        expectEqual(ContextMenuPolicy.starValues(selectionCount: 0), [])
    }

    func testLibrarySelectionExposesFullActionSet() {
        let actions = ContextMenuPolicy.actions(for: .library, selectionCount: 3)
        expectEqual(
            actions,
            [
                .open, .openInWindow, .revealInFinder,
                .rename, .duplicate,
                .editTags, .addToFolder,
                .copyImage, .copyFileName, .copyFilePath,
                .findSimilar, .tagWithAI, .batchExport, .exportOriginal,
                .moveToTrash,
            ])
    }

    func testTrashSelectionOnlyRestoresOrPurges() {
        let actions = ContextMenuPolicy.actions(for: .trash, selectionCount: 2)
        expectEqual(actions, [.restoreFromTrash, .purgeFromTrash])
    }

    func testStarValuesCoverOneToFivePlusClear() {
        expectEqual(ContextMenuPolicy.starValues(selectionCount: 1), [1, 2, 3, 4, 5, 0])
    }

    func testSeparatorBeforeOnlyMarksGroupStarts() {
        expectEqual(
            ContextMenuPolicy.separatorBefore,
            [.rename, .editTags, .findSimilar, .moveToTrash, .purgeFromTrash])
        expectFalse(ContextMenuPolicy.separatorBefore.contains(.open))
    }

    func testFolderActionsOnlyForFolderRows() {
        expectEqual(ContextMenuPolicy.folderActions(isFolderRow: true), [.rename, .delete])
        expectEqual(ContextMenuPolicy.folderActions(isFolderRow: false), [])
    }
}
