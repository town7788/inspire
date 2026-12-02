import Foundation
import TestKit

@testable import InspireCore

/// T4 缩略图管线（S2.3）：取消语义、预取、解码并发上限 2、滚动路径零同步 IO。
/// 载荷用合成类（App 层用 NSImage，管线泛型与 UI 无关，可 headless 验收）。
final class ThumbnailSchedulerTests {
    private final class Payload: Sendable {
        let id: String
        init(_ id: String) {
            self.id = id
        }
    }

    private typealias Scheduler = ThumbnailScheduler<Payload>

    private func makeScheduler() -> Scheduler {
        Scheduler(cost: { _ in 1 })
    }

    /// 主线程测试里排空 main queue（管线回调经 DispatchQueue.main.async 交付）。
    private func waitUntil(
        _ condition: () -> Bool, timeout: TimeInterval = 3,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline {
                fail("waitUntil timed out", file: file, line: line)
                return
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
    }

    private let immediateLoad: @Sendable (String) -> Payload? = { Payload($0) }

    // MARK: 滚动路径零同步 IO

    func testCachedLookupNeverTouchesDisk() throws {
        let scheduler = makeScheduler()
        let exp = expectationBox()
        scheduler.request(id: "A", load: immediateLoad) { _ in exp.fulfill() }
        waitUntil { exp.isFulfilled }

        let ioAfterDecode = scheduler.probe.ioCount
        expect(ioAfterDecode > 0, "decode did IO")
        // 滚动路径：命中与未命中都只查内存，探针不增长。
        expectEqual(scheduler.cached(id: "A")?.id, "A")
        expect(scheduler.cached(id: "missing-id") == nil, "miss stays nil")
        expectEqual(scheduler.probe.ioCount, ioAfterDecode, "cached() does zero IO")
    }

    // MARK: 取消语义

    func testCancelDropsPendingCallback() throws {
        let scheduler = makeScheduler()
        let exp = expectationBox()
        scheduler.request(id: "B", load: immediateLoad) { _ in exp.fulfill() }
        scheduler.cancel(id: "B")
        // 两条路径都给足窗口：解码已开跑 → 回调被 registry 丢弃；
        // 未开跑 → beginWork 跳过。任一路径被取消的回调都不得交付。
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        expectFalse(exp.isFulfilled, "cancelled completion must not fire")
    }

    func testCancelBeforeStartSkipsIOEntirely() throws {
        let scheduler = makeScheduler()
        let gate = DispatchSemaphore(value: 0)
        let slowLoad: @Sendable (String) -> Payload? = { id in
            if id == "slow1" || id == "slow2" {
                // 超时兜底：主流程若提前失败，不得把解码线程永久挂住。
                _ = gate.wait(timeout: .now() + 10)
            }
            return Payload(id)
        }
        // 占满 2 个解码位。
        let exp1 = expectationBox()
        let exp2 = expectationBox()
        scheduler.request(id: "slow1", load: slowLoad) { _ in exp1.fulfill() }
        scheduler.request(id: "slow2", load: slowLoad) { _ in exp2.fulfill() }
        waitUntil { scheduler.probe.decodeCount == 2 }

        // 第三个请求入队后立刻离屏取消：worker 腾出后开跑前必须跳过 IO。
        let exp3 = expectationBox()
        scheduler.request(id: "offscreen", load: slowLoad) { _ in exp3.fulfill() }
        scheduler.cancel(id: "offscreen")
        gate.signal()
        gate.signal()
        waitUntil { exp1.isFulfilled && exp2.isFulfilled }
        // 给被取消的 op 机会执行（应直接 return，不 noteStart/noteIO）。
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))

        expectEqual(scheduler.probe.ioCount, 2, "cancelled decode did zero IO")
        expectEqual(scheduler.probe.decodeCount, 2, "cancelled decode never started")
        expectFalse(exp3.isFulfilled, "cancelled completion must not fire")
    }

    // MARK: 解码并发上限 2

    func testDecodeConcurrencyNeverExceedsTwo() throws {
        let scheduler = makeScheduler()
        let slow: @Sendable (String) -> Payload? = { id in
            Thread.sleep(forTimeInterval: 0.03)
            return Payload(id)
        }
        let box = CountBox()
        let ids = (0..<8).map { String(format: "C%02d", $0) }
        for id in ids {
            scheduler.request(id: id, load: slow) { _ in box.fulfill() }
        }
        waitUntil { box.value >= ids.count }

        expectEqual(box.value, ids.count, "all eight delivered")
        expectEqual(scheduler.probe.decodeCount, ids.count)
        expectLessThanOrEqual(
            scheduler.probe.maxActiveDecodes, Scheduler.decodeConcurrencyLimit)
        expectLessThanOrEqual(Scheduler.decodeConcurrencyLimit, 2)
    }

    // MARK: 预取

    func testPrefetchFillsCacheWithoutCallbacks() throws {
        let scheduler = makeScheduler()
        scheduler.prefetch(ids: ["P1", "P2"], load: immediateLoad)
        waitUntil { scheduler.cached(id: "P1") != nil && scheduler.cached(id: "P2") != nil }
        expectEqual(scheduler.cached(id: "P1")?.id, "P1")
        expectEqual(scheduler.cached(id: "P2")?.id, "P2")
    }

    // MARK: 缓存失效

    func testInvalidateDropsEntryAndReloadsOnNextRequest() throws {
        let scheduler = makeScheduler()
        let first = expectationBox()
        scheduler.request(id: "V", load: immediateLoad) { _ in first.fulfill() }
        waitUntil { first.isFulfilled }
        expect(scheduler.cached(id: "V") != nil)

        scheduler.invalidate(id: "V")
        expect(scheduler.cached(id: "V") == nil, "invalidate drops cached entry")

        let second = expectationBox()
        scheduler.request(id: "V", load: immediateLoad) { _ in second.fulfill() }
        waitUntil { second.isFulfilled }
        expect(scheduler.cached(id: "V") != nil, "reload after invalidate")
        expectEqual(scheduler.probe.decodeCount, 2, "second request decoded again")
    }

    // MARK: 测试小工具

    private final class ExpectationBox: @unchecked Sendable {
        private let lock = NSLock()
        private var _fulfilled = false
        var isFulfilled: Bool {
            lock.lock()
            defer { lock.unlock() }
            return _fulfilled
        }
        func fulfill() {
            lock.lock()
            _fulfilled = true
            lock.unlock()
        }
    }

    private func expectationBox() -> ExpectationBox {
        ExpectationBox()
    }

    private final class CountBox: @unchecked Sendable {
        private let lock = NSLock()
        private var _value = 0
        var value: Int {
            lock.lock()
            defer { lock.unlock() }
            return _value
        }
        func fulfill() {
            lock.lock()
            _value += 1
            lock.unlock()
        }
    }
}
