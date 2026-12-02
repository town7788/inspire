import Foundation

/// TestKit —— CLT-only 环境下的独立断言库（本机无 XCTest / swift-testing 宏）。
/// 失败记入全局 TestFailureLog 并打印后继续执行，最终由 TestRunner 汇总为退出码。

public enum TestFailureLog {
    // 测试运行器单线程使用；加锁的引用类型既满足 Swift 6 全局状态检查也保证读写一致。
    private final class State: @unchecked Sendable {
        private let lock = NSLock()
        private var _failures: [String] = []
        private var _currentTest = ""

        var failures: [String] {
            lock.lock()
            defer { lock.unlock() }
            return _failures
        }

        var currentTest: String {
            get {
                lock.lock()
                defer { lock.unlock() }
                return _currentTest
            }
            set {
                lock.lock()
                defer { lock.unlock() }
                _currentTest = newValue
            }
        }

        func append(_ entry: String) {
            lock.lock()
            defer { lock.unlock() }
            _failures.append(entry)
        }
    }

    private static let state = State()

    public static var failures: [String] { state.failures }
    public static var currentTest: String {
        get { state.currentTest }
        set { state.currentTest = newValue }
    }

    public static func record(_ message: String, file: StaticString, line: UInt) {
        let entry = "[\(state.currentTest)] \(message) (\(file):\(line))"
        state.append(entry)
        print("    ✘ \(entry)")
    }
}

public func fail(
    _ message: String = "", file: StaticString = #filePath, line: UInt = #line
) {
    TestFailureLog.record(message.isEmpty ? "fail" : message, file: file, line: line)
}

public func expect(
    _ expression: @autoclosure () throws -> Bool, _ message: String = "",
    file: StaticString = #filePath, line: UInt = #line
) {
    do {
        if try !expression() {
            TestFailureLog.record(message.isEmpty ? "expect failed" : message, file: file, line: line)
        }
    } catch {
        TestFailureLog.record("threw \(error)", file: file, line: line)
    }
}

public func expectFalse(
    _ expression: @autoclosure () throws -> Bool, _ message: String = "",
    file: StaticString = #filePath, line: UInt = #line
) {
    do {
        if try expression() {
            TestFailureLog.record(message.isEmpty ? "expectFalse failed" : message, file: file, line: line)
        }
    } catch {
        TestFailureLog.record("threw \(error)", file: file, line: line)
    }
}

public func expectEqual<T: Equatable>(
    _ expression1: @autoclosure () throws -> T, _ expression2: @autoclosure () throws -> T,
    _ message: String = "", file: StaticString = #filePath, line: UInt = #line
) {
    do {
        let a = try expression1()
        let b = try expression2()
        if a != b {
            TestFailureLog.record(
                message.isEmpty ? "expectEqual failed: \(a) != \(b)" : message,
                file: file, line: line)
        }
    } catch {
        TestFailureLog.record("threw \(error)", file: file, line: line)
    }
}

public func expectNotEqual<T: Equatable>(
    _ expression1: @autoclosure () throws -> T, _ expression2: @autoclosure () throws -> T,
    _ message: String = "", file: StaticString = #filePath, line: UInt = #line
) {
    do {
        let a = try expression1()
        let b = try expression2()
        if a == b {
            TestFailureLog.record(
                message.isEmpty ? "expectNotEqual failed: both \(a)" : message,
                file: file, line: line)
        }
    } catch {
        TestFailureLog.record("threw \(error)", file: file, line: line)
    }
}

public func expectGreaterThan<T: Comparable>(
    _ expression1: @autoclosure () throws -> T, _ expression2: @autoclosure () throws -> T,
    _ message: String = "", file: StaticString = #filePath, line: UInt = #line
) {
    compare(expression1, expression2, message, file, line, ">") { $0 > $1 }
}

public func expectLessThan<T: Comparable>(
    _ expression1: @autoclosure () throws -> T, _ expression2: @autoclosure () throws -> T,
    _ message: String = "", file: StaticString = #filePath, line: UInt = #line
) {
    compare(expression1, expression2, message, file, line, "<") { $0 < $1 }
}

public func expectLessThanOrEqual<T: Comparable>(
    _ expression1: @autoclosure () throws -> T, _ expression2: @autoclosure () throws -> T,
    _ message: String = "", file: StaticString = #filePath, line: UInt = #line
) {
    compare(expression1, expression2, message, file, line, "<=") { $0 <= $1 }
}

public func expectNotNil(
    _ expression: @autoclosure () throws -> Any?, _ message: String = "",
    file: StaticString = #filePath, line: UInt = #line
) {
    do {
        if try expression() == nil {
            TestFailureLog.record(message.isEmpty ? "expectNotNil failed" : message, file: file, line: line)
        }
    } catch {
        TestFailureLog.record("threw \(error)", file: file, line: line)
    }
}

public func expectThrows<T>(
    _ expression: @autoclosure () throws -> T, _ message: String = "",
    file: StaticString = #filePath, line: UInt = #line,
    _ errorHandler: (Error) -> Void = { _ in }
) {
    do {
        _ = try expression()
        TestFailureLog.record(
            message.isEmpty ? "expectThrows failed: no error" : message, file: file, line: line)
    } catch {
        errorHandler(error)
    }
}

public enum TestKitError: Error, CustomStringConvertible {
    case unwrapFailed
    /// 异步测试桥接超时：测试体在 N 秒内未完成，按失败收口。
    case asyncTimeout(TimeInterval)

    public var description: String {
        switch self {
        case .unwrapFailed: "unwrap failed: nil value"
        case .asyncTimeout(let s):
            "async test timed out after \(Int(s))s (raise INSPIRE_TEST_TIMEOUT if legitimate)"
        }
    }
}

public func unwrap<T>(
    _ expression: @autoclosure () throws -> T?, _ message: String = "",
    file: StaticString = #filePath, line: UInt = #line
) throws -> T {
    let value = try expression()
    guard let value else {
        TestFailureLog.record(message.isEmpty ? "unwrap failed: nil" : message, file: file, line: line)
        throw TestKitError.unwrapFailed
    }
    return value
}

private func compare<T: Comparable>(
    _ expression1: () throws -> T, _ expression2: () throws -> T,
    _ message: String, _ file: StaticString, _ line: UInt, _ symbol: String,
    _ predicate: (T, T) -> Bool
) {
    do {
        let a = try expression1()
        let b = try expression2()
        if !predicate(a, b) {
            TestFailureLog.record(
                message.isEmpty ? "expect\(symbol) failed: \(a) \(symbol) \(b)" : message,
                file: file, line: line)
        }
    } catch {
        TestFailureLog.record("threw \(error)", file: file, line: line)
    }
}

/// 单条测试注册项。
public struct RegisteredTest: @unchecked Sendable {
    public let name: String
    public let run: () throws -> Void

    public init(_ name: String, _ run: @escaping () throws -> Void) {
        self.name = name
        self.run = run
    }

    /// 异步测试桥接：阻塞等待 async 体完成（测试 runner 单线程语义不变）。
    /// `@unchecked Sendable`：runner 单线程注册/执行，桥接仅跨 Task 边界传结果。
    public init(_ name: String, _ run: @escaping @Sendable () async throws -> Void) {
        self.name = name
        self.run = {
            let box = ResultBox()
            let semaphore = DispatchSemaphore(value: 0)
            Task {
                do {
                    try await run()
                    box.set(.success(()))
                } catch {
                    box.set(.failure(error))
                }
                semaphore.signal()
            }
            // 单条异步测试不得无限挂死整轮：超时即判失败（一次卡死会拖死全量）。
            // 默认 600s；`INSPIRE_TEST_TIMEOUT`（秒）可放宽（如 INSPIRE_SMOKE 长下载）。
            let seconds =
                ProcessInfo.processInfo.environment["INSPIRE_TEST_TIMEOUT"]
                .flatMap(Double.init) ?? 600
            switch semaphore.wait(timeout: .now() + seconds) {
            case .success:
                try box.get()
            case .timedOut:
                throw TestKitError.asyncTimeout(seconds)
            }
        }
    }
}

/// 跨 Task 边界的安全结果盒（仅测试桥接使用）。
private final class ResultBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Result<Void, Error>?

    func set(_ result: Result<Void, Error>) {
        lock.lock()
        defer { lock.unlock() }
        value = result
    }

    func get() throws {
        lock.lock()
        defer { lock.unlock() }
        guard let value else {
            throw TestKitError.unwrapFailed
        }
        try value.get()
    }
}

/// 极简运行器：逐条执行、记录失败、输出汇总并返回退出码。
public enum TestRunner {
    @discardableResult
    public static func run(_ tests: [RegisteredTest]) -> Int32 {
        var passed = 0
        var failed = 0
        for test in tests {
            TestFailureLog.currentTest = test.name
            let before = TestFailureLog.failures.count
            do {
                try test.run()
            } catch {
                TestFailureLog.record("threw \(error)", file: #filePath, line: #line)
            }
            if TestFailureLog.failures.count == before {
                passed += 1
                print("  ✔ \(test.name)")
            } else {
                failed += 1
            }
        }
        print("\n\(passed) passed, \(failed) failed, \(tests.count) total")
        return failed == 0 ? 0 : 1
    }
}
