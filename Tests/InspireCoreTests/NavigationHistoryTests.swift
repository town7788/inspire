import Foundation
import TestKit

@testable import InspireCore

/// UI-P0 T3：面包屑前进/后退的栈语义。
final class NavigationHistoryTests {
    func testFreshHistoryHasNoCurrentOrMoves() {
        var history = NavigationHistory<String>()
        expectEqual(history.current, nil)
        expectFalse(history.canGoBack)
        expectFalse(history.canGoForward)
        expectEqual(history.goBack(), nil)
        expectEqual(history.goForward(), nil)
    }

    func testPushSkipsConsecutiveDuplicate() {
        var history = NavigationHistory<String>()
        history.push("全部")
        history.push("全部")
        expectEqual(history.entries, ["全部"])
        history.push("文件夹A")
        expectEqual(history.entries, ["全部", "文件夹A"])
        expect(history.canGoBack)
        expectFalse(history.canGoForward)
    }

    func testBackForwardWalksEntriesWithoutLosingThem() {
        var history = NavigationHistory<String>()
        for value in ["全部", "文件夹A", "未标签"] { history.push(value) }

        expectEqual(history.goBack(), "文件夹A")
        expectEqual(history.goBack(), "全部")
        expectFalse(history.canGoBack)
        expectEqual(history.goBack(), nil)
        expectEqual(history.current, "全部")

        expectEqual(history.goForward(), "文件夹A")
        expectEqual(history.goForward(), "未标签")
        expectFalse(history.canGoForward)
        expectEqual(history.current, "未标签")
    }

    func testPushAfterBackTruncatesForwardBranch() {
        var history = NavigationHistory<String>()
        for value in ["全部", "文件夹A", "未标签"] { history.push(value) }
        _ = history.goBack()
        _ = history.goBack()

        history.push("回收站")
        expectEqual(history.entries, ["全部", "回收站"])
        expectEqual(history.current, "回收站")
        expectFalse(history.canGoForward)
    }
}
