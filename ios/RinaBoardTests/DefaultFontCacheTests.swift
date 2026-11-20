import XCTest
import RinaCore
@testable import RinaBoard

/// V2: the group path's 2.5 MB font is parsed once, off the main thread.
@MainActor
final class DefaultFontCacheTests: XCTestCase {
    /// Which thread each load ran on, in order.
    private final class LoadLog: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [Bool] = []
        var onMain: [Bool] { lock.withLock { entries } }
        func record() {
            let main = Thread.isMainThread
            lock.withLock { entries.append(main) }
        }
    }

    private struct LoadFailed: Error {}

    func testTwoPlaysParseTheFontOnceOffTheMainThread() async throws {
        let log = LoadLog()
        let cache = DefaultFontCache(load: {
            log.record()
            return try BoardGroupCoordinator.loadDefaultFont()
        })
        async let first = cache.font()
        async let second = cache.font()
        let (a, b) = try await (first, second)
        let third = try await cache.font()
        XCTAssertTrue(a === b && b === third, "every play gets the one parsed font")
        XCTAssertEqual(log.onMain, [false], "one parse, not on the main thread")
    }

    func testAFailedLoadIsTriedAgainOnTheNextPlay() async throws {
        let log = LoadLog()
        let cache = DefaultFontCache(load: {
            log.record()
            if log.onMain.count == 1 { throw LoadFailed() }
            return try BoardGroupCoordinator.loadDefaultFont()
        })
        do {
            _ = try await cache.font()
            XCTFail("the first load fails")
        } catch {}
        _ = try await cache.font()
        XCTAssertEqual(log.onMain.count, 2)
    }
}
