import Foundation
import TestKit

@testable import InspireCore

/// 打标后端可用性判定：本地优先，API 只补缺，两者皆无才算不可用。
final class TaggingReadinessTests {
    func testLocalReadyWithoutAPIKeyResolvesLocalReady() {
        let readiness = TaggingReadiness.resolve(localReady: true, hasAPIKey: false)
        expectEqual(readiness, .localReady)
        expect(readiness.canStart)
    }

    // 本地已装时不能被「有 key」改判成 API 模式（规则漂移的反向断言）。
    func testLocalReadyWithAPIKeyStaysLocalReady() {
        expectEqual(
            TaggingReadiness.resolve(localReady: true, hasAPIKey: true), .localReady)
    }

    func testNoLocalModelWithAPIKeyResolvesAPIReady() {
        let readiness = TaggingReadiness.resolve(localReady: false, hasAPIKey: true)
        expectEqual(readiness, .apiReady)
        expect(readiness.canStart)
    }

    func testNeitherBackendResolvesUnavailable() {
        let readiness = TaggingReadiness.resolve(localReady: false, hasAPIKey: false)
        expectEqual(readiness, .unavailable)
        expectFalse(readiness.canStart)
    }

    func testSummaryDistinctPerState() {
        let summaries = [
            TaggingReadiness.localReady.summary,
            TaggingReadiness.apiReady.summary,
            TaggingReadiness.unavailable.summary,
        ]
        expectEqual(Set(summaries).count, 3)
        expect(summaries.allSatisfy { !$0.isEmpty })
    }
}
